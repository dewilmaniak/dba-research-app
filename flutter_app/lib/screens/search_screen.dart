import 'package:flutter/material.dart';

import 'demo_banner.dart';
import '../services/demo.dart';
import '../api/mendeley_errors.dart';
import '../api/open_access.dart';
import '../api/openalex.dart';
import '../api/scopus.dart';
import '../app_state.dart';
import 'article_tile.dart';
import '../data/rankings.dart';

enum ResultSort { cited, quality, citescore, year }

const _sortLabels = {
  ResultSort.cited: 'Citations (highest first)',
  ResultSort.quality: 'Journal rating (best first)',
  ResultSort.citescore: 'CiteScore',
  ResultSort.year: 'Newest',
};

const _subjects = {
  'BUSI,ECON,SOCI,DECI,PSYC': 'Business, Econ, Social sci., Decision, Psych',
  'BUSI': 'Business, Management & Accounting',
  '': 'All subject areas',
};

/// Scopus search with journal-quality filter (AJG / VHB) that changes instantly, without searching again.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, required this.app, required this.openSettings});

  final AppState app;
  final VoidCallback openSettings;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  // the demo starts with an example to search for
  final _q = TextEditingController(text: Demo.on ? 'dynamic capabilities' : null);
  final _yearFrom = TextEditingController();
  final _yearTo = TextEditingController();
  final _minCites = TextEditingController();
  var _raw = false;
  var _subject = _subjects.keys.first;
  var _fetch = 100;
  var _showFilters = false;

  SearchResult? _result;

  /// How many abstracts OpenAlex filled in for the last search; null while they load.
  int? _openAlexAbstracts;
  var _searching = false;
  final _adding = <String>{};
  final _added = <String>{};

  AppState get app => widget.app;

  int get _quality => app.prefs.getInt('quality') ?? 0;
  QualitySource get _source => QualitySource.values.asNameMap()[app.prefs.getString('quality_source')] ?? QualitySource.either;
  ResultSort get _sort => ResultSort.values.asNameMap()[app.prefs.getString('result_sort')] ?? ResultSort.cited;

  @override
  void dispose() {
    for (final c in [_q, _yearFrom, _yearTo, _minCites]) {
      c.dispose();
    }
    super.dispose();
  }

  void _snack(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _search() async {
    if (_q.text.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() => _searching = true);
    try {
      final scopus = await app.scopus();
      final query = buildQuery(
        _q.text,
        raw: _raw,
        yearFrom: int.tryParse(_yearFrom.text),
        yearTo: int.tryParse(_yearTo.text),
        subjectAreas: _subject.isEmpty ? const [] : _subject.split(','),
        docTypes: const ['ar', 're'],
      );
      final result = await scopus.search(query, maxResults: _fetch);
      final minCites = int.tryParse(_minCites.text) ?? 0;
      final before = result.articles.length;
      result.articles.removeWhere((a) => a.citedBy < minCites);
      final removed = before - result.articles.length;
      for (final a in result.articles) {
        final r = app.rankings.rate(issn: a.issn, eissn: a.eissn, journal: a.journal);
        a
          ..ajg = r.ajg
          ..vhb = r.vhb;
      }
      setState(() {
        _result = result;
        _openAlexAbstracts = null;
      });
      app.research.logSearch(
        keywords: _q.text.trim(),
        raw: _raw,
        query: query,
        filters: {
          'year_from': ?int.tryParse(_yearFrom.text),
          'year_to': ?int.tryParse(_yearTo.text),
          'min_citations': minCites,
          'min_quality': _quality,
          'quality_source': _source.name,
          'subject_areas': _subject.isEmpty ? const <String>[] : _subject.split(','),
        },
        total: result.total,
        fetched: result.articles.length + removed,
        kept: _visible.length,
      );
      app.savedChanged();
      _loadCiteScores(scopus, result);
      if (!result.withAbstracts) _loadAbstracts(result);
    } on ScopusException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  /// Off campus Scopus gives no abstracts: OpenAlex fills in the ones it has, after the results.
  Future<void> _loadAbstracts(SearchResult result) async {
    final byDoi = {for (final a in result.articles) if (a.doi != null && a.abstract == null) a.doi!: a};
    if (byDoi.isEmpty) return;
    try {
      final found = await (await app.openAlex()).abstracts(byDoi.keys);
      if (!mounted || _result != result) return;
      setState(() {
        found.forEach((doi, text) => byDoi[doi]?.abstract = text);
        _openAlexAbstracts = found.length;
      });
    } on OpenAlexException {
      // abstracts are a bonus: the results stand without them
    }
  }

  /// CiteScores arrive after the results, three journals at a time, cached for 30 days.
  Future<void> _loadCiteScores(ScopusClient scopus, SearchResult result) async {
    final byIssn = <String, List<Article>>{};
    for (final a in result.articles) {
      final issn = a.issn ?? a.eissn;
      if (issn != null) byIssn.putIfAbsent(issn, () => []).add(a);
    }
    final todo = <String>[];
    for (final issn in byIssn.keys) {
      final (found, value) = app.library.cachedCiteScore(issn);
      if (found) {
        for (final a in byIssn[issn]!) {
          a.citescore = value;
        }
      } else {
        todo.add(issn);
      }
    }
    if (mounted) setState(() {});
    for (var i = 0; i < todo.length; i += 3) {
      if (!mounted || _result != result) return;
      final batch = todo.skip(i).take(3).toList();
      final values = await Future.wait(batch.map(scopus.citeScore));
      for (var j = 0; j < batch.length; j++) {
        app.library.cacheCiteScore(batch[j], values[j]);
        for (final a in byIssn[batch[j]]!) {
          a.citescore = values[j];
        }
      }
      if (mounted) setState(() {});
    }
  }

  List<Article> get _visible {
    final list = (_result?.articles ?? const <Article>[])
        .where((a) => _quality == 0 || qualityLevel(a.ajg, a.vhb, _source) >= _quality)
        .toList();
    int cmp(num a, num b) => b.compareTo(a);
    list.sort((x, y) => switch (_sort) {
          ResultSort.cited => cmp(x.citedBy, y.citedBy),
          ResultSort.quality => cmp(qualityLevel(x.ajg, x.vhb), qualityLevel(y.ajg, y.vhb)) != 0
              ? cmp(qualityLevel(x.ajg, x.vhb), qualityLevel(y.ajg, y.vhb))
              : cmp(x.citedBy, y.citedBy),
          ResultSort.citescore => cmp(x.citescore ?? -1, y.citescore ?? -1),
          ResultSort.year => cmp(x.year ?? 0, y.year ?? 0),
        });
    return list;
  }

  Future<void> _add(Article a) async {
    if (!app.signedIn) {
      _snack('Sign in to Mendeley first (Library or Settings).');
      return;
    }
    setState(() => _adding.add(a.eid));
    try {
      final r = await app.addToMendeley(a);
      _added.add(a.eid);
      _snack(r.withPdf
          ? 'Added to Mendeley (${app.mendeleyFolder}) with a free PDF.'
          : 'Added to Mendeley (${app.mendeleyFolder}). No free PDF: use “Library” to get it.');
    } on MendeleyException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _adding.remove(a.eid));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final ids = app.signedIn ? app.libraryIds() : (dois: <String>{}, eids: <String>{});
        final saved = app.research.savedIds();
        final shown = _visible;
        final t = Theme.of(context).textTheme;
        return Scaffold(
          appBar: AppBar(title: const Text('Search'), toolbarHeight: 64),
          body: !app.hasScopusKey
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.key, size: 48),
                      const SizedBox(height: 16),
                      const Text('Enter your Scopus API key in Settings to search.', textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      FilledButton(onPressed: widget.openSettings, child: const Text('Open Settings')),
                      const SizedBox(height: 8),
                      OutlinedButton(onPressed: () => startDemo(context), child: const Text('Try the demo')),
                    ]),
                  ),
                )
              : CustomScrollView(slivers: [
                  SliverToBoxAdapter(child: _form(context)),
                  if (_result == null)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.manage_search_rounded, size: 44, color: Theme.of(context).colorScheme.outlineVariant),
                            const SizedBox(height: 12),
                            Text('Search Scopus for journal articles',
                                style: t.titleMedium, textAlign: TextAlign.center),
                            const SizedBox(height: 6),
                            Text('Results are filtered by AJG and VHB journal quality. Save the good ones or add them to Mendeley.',
                                style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                                textAlign: TextAlign.center),
                          ]),
                        ),
                      ),
                    ),
                  if (_result != null)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(22, 14, 20, 8),
                        child: Text(
                          '${_result!.total} results in Scopus, ${_result!.articles.length} fetched, ${shown.length} shown'
                          '${_quality > 0 ? ' with journal quality ${levelLabel[_quality]}' : ''}.'
                          '${_quality > 0 && !app.rankings.available ? ' No ranking lists loaded yet: import them in Settings.' : ''}'
                          '${_abstractsNote()}',
                          style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverList.separated(
                    itemCount: shown.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final a = shown[i];
                      final inLibrary = _added.contains(a.eid) || ids.eids.contains(a.eid) || (a.doi != null && ids.dois.contains(a.doi));
                      return ArticleTile(
                        article: a,
                        libraryUrl: libraryLink(app.libraryLinkTemplate, a.doi, title: a.title),
                        inLibrary: inLibrary,
                        adding: _adding.contains(a.eid),
                        onAdd: () => _add(a),
                        saved: saved.contains(a.eid),
                        onSave: () => app.saveArticle(a),
                      );
                    },
                  )),
                  const SliverToBoxAdapter(child: SizedBox(height: 40)),
                ]),
        );
      },
    );
  }

  String _abstractsNote() {
    if (_result!.withAbstracts) return ' Abstracts from Scopus (campus access).';
    final n = _openAlexAbstracts;
    if (n == null) return ' Looking for abstracts in OpenAlex…';
    return ' $n abstracts from OpenAlex; Scopus gives all of them with campus access.';
  }

  Widget _form(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final sc = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _q,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _search(),
                  style: t.bodyLarge,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    fillColor: sc.surfaceContainerLow,
                    hintText: _raw
                        ? 'TITLE-ABS-KEY("absorptive capacity") AND AUTH(zahra)'
                        : 'e.g. dynamic capabilities AND digital transformation',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 48,
                child: FilledButton(
                  onPressed: _searching ? null : _search,
                  child: _searching
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Search'),
                ),
              ),
            ]),
            const SizedBox(height: 14),
            Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('Journal quality', style: t.labelLarge?.copyWith(color: sc.onSurfaceVariant)),
              SegmentedButton<int>(
                showSelectedIcon: false,
                segments: [
                  for (final l in levelLabel.keys)
                    ButtonSegment(
                        value: l,
                        label: Text(levelLabel[l]!),
                        tooltip: l == 0 ? 'All journals, also unranked' : '${levelMeaning[l]} or better'),
                ],
                selected: {_quality},
                onSelectionChanged: (s) => app.prefs.setInt('quality', s.first).then((_) => setState(() {})),
              ),
              _pill(context, DropdownButton<QualitySource>(
                value: _source,
                onChanged: (v) => app.prefs.setString('quality_source', v!.name).then((_) => setState(() {})),
                items: const [
                  DropdownMenuItem(value: QualitySource.either, child: Text('AJG or VHB')),
                  DropdownMenuItem(value: QualitySource.ajg, child: Text('AJG only')),
                  DropdownMenuItem(value: QualitySource.vhb, child: Text('VHB only')),
                ],
              )),
              _pill(context, DropdownButton<ResultSort>(
                value: _sort,
                onChanged: (v) => app.prefs.setString('result_sort', v!.name).then((_) => setState(() {})),
                items: [for (final s in ResultSort.values) DropdownMenuItem(value: s, child: Text(_sortLabels[s]!))],
              )),
              TextButton.icon(
                onPressed: () => setState(() => _showFilters = !_showFilters),
                icon: Icon(_showFilters ? Icons.expand_less_rounded : Icons.tune_rounded, size: 18),
                label: Text(_showFilters ? 'Fewer filters' : 'More filters'),
              ),
            ]),
            if (_showFilters) ...[
              const SizedBox(height: 12),
              const Divider(),
              const SizedBox(height: 12),
              Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                FilterChip(
                  label: const Text('Advanced Scopus query'),
                  selected: _raw,
                  onSelected: (v) => setState(() => _raw = v),
                ),
                _numberField(_yearFrom, 'Year from'),
                _numberField(_yearTo, 'Year to'),
                _numberField(_minCites, 'Min. citations'),
                _pill(context, DropdownButton<String>(
                  value: _subject,
                  onChanged: (v) => setState(() => _subject = v!),
                  items: [for (final e in _subjects.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                )),
                _pill(context, DropdownButton<int>(
                  value: _fetch,
                  onChanged: (v) => setState(() => _fetch = v!),
                  items: [for (final n in [50, 100, 200, 500]) DropdownMenuItem(value: n, child: Text('Fetch $n'))],
                )),
              ]),
            ],
          ]),
        ),
      ),
    );
  }

  /// A drop-down in a quiet rounded box, the same height as the other controls.
  Widget _pill(BuildContext context, Widget dropdown) {
    final sc = Theme.of(context).colorScheme;
    return Container(
      height: 40,
      padding: const EdgeInsets.only(left: 12, right: 6),
      decoration: BoxDecoration(
        color: sc.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: sc.outlineVariant),
      ),
      child: DropdownButtonHideUnderline(
        child: DefaultTextStyle.merge(style: Theme.of(context).textTheme.labelLarge, child: dropdown),
      ),
    );
  }

  Widget _numberField(TextEditingController c, String label) => SizedBox(
        width: 120,
        child: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: label, isDense: true),
        ),
      );
}
