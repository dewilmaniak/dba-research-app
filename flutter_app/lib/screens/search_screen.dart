import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/mendeley_errors.dart';
import '../api/open_access.dart';
import '../api/scopus.dart';
import '../app_state.dart';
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
  final _q = TextEditingController();
  final _yearFrom = TextEditingController();
  final _yearTo = TextEditingController();
  final _minCites = TextEditingController();
  var _raw = false;
  var _subject = _subjects.keys.first;
  var _fetch = 100;
  var _showFilters = false;

  SearchResult? _result;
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
      setState(() => _result = result);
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
    } on ScopusException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _searching = false);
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
          appBar: AppBar(title: const Text('Search Scopus')),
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
                    ]),
                  ),
                )
              : CustomScrollView(slivers: [
                  SliverToBoxAdapter(child: _form(context)),
                  if (_result != null)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        child: Text(
                          '${_result!.total} results in Scopus, ${_result!.articles.length} fetched, ${shown.length} shown'
                          '${_quality > 0 ? ' with journal quality ${levelLabel[_quality]}' : ''}.'
                          '${_quality > 0 && !app.rankings.loaded ? ' No ranking lists loaded yet: import them in Settings.' : ''}',
                          style: t.bodySmall,
                        ),
                      ),
                    ),
                  SliverList.separated(
                    itemCount: shown.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final a = shown[i];
                      final inLibrary = _added.contains(a.eid) || ids.eids.contains(a.eid) || (a.doi != null && ids.dois.contains(a.doi));
                      return _ResultTile(
                        article: a,
                        libraryUrl: libraryLink(app.libraryLinkTemplate, a.doi),
                        inLibrary: inLibrary,
                        adding: _adding.contains(a.eid),
                        onAdd: () => _add(a),
                        saved: saved.contains(a.eid),
                        onSave: () => app.saveArticle(a),
                      );
                    },
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 40)),
                ]),
        );
      },
    );
  }

  Widget _form(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: TextField(
              controller: _q,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                prefixIcon: const Icon(Icons.search),
                hintText: _raw ? 'TITLE-ABS-KEY("absorptive capacity") AND AUTH(zahra)' : 'e.g. dynamic capabilities AND digital transformation',
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _searching ? null : _search,
            child: _searching
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Search'),
          ),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('Journal quality', style: t.labelLarge),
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
          DropdownButton<QualitySource>(
            value: _source,
            onChanged: (v) => app.prefs.setString('quality_source', v!.name).then((_) => setState(() {})),
            items: const [
              DropdownMenuItem(value: QualitySource.either, child: Text('AJG or VHB')),
              DropdownMenuItem(value: QualitySource.ajg, child: Text('AJG only')),
              DropdownMenuItem(value: QualitySource.vhb, child: Text('VHB only')),
            ],
          ),
          DropdownButton<ResultSort>(
            value: _sort,
            onChanged: (v) => app.prefs.setString('result_sort', v!.name).then((_) => setState(() {})),
            items: [for (final s in ResultSort.values) DropdownMenuItem(value: s, child: Text(_sortLabels[s]!))],
          ),
          TextButton.icon(
            onPressed: () => setState(() => _showFilters = !_showFilters),
            icon: Icon(_showFilters ? Icons.expand_less : Icons.tune),
            label: const Text('More filters'),
          ),
        ]),
        if (_showFilters)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              FilterChip(
                label: const Text('Advanced Scopus query'),
                selected: _raw,
                onSelected: (v) => setState(() => _raw = v),
              ),
              _numberField(_yearFrom, 'Year from'),
              _numberField(_yearTo, 'Year to'),
              _numberField(_minCites, 'Min. citations'),
              DropdownButton<String>(
                value: _subject,
                onChanged: (v) => setState(() => _subject = v!),
                items: [for (final e in _subjects.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              ),
              DropdownButton<int>(
                value: _fetch,
                onChanged: (v) => setState(() => _fetch = v!),
                items: [for (final n in [50, 100, 200, 500]) DropdownMenuItem(value: n, child: Text('Fetch $n'))],
              ),
            ]),
          ),
      ]),
    );
  }

  Widget _numberField(TextEditingController c, String label) => SizedBox(
        width: 120,
        child: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
        ),
      );
}

class _ResultTile extends StatelessWidget {
  const _ResultTile({
    required this.article,
    required this.libraryUrl,
    required this.inLibrary,
    required this.adding,
    required this.onAdd,
    required this.saved,
    required this.onSave,
  });

  final Article article;
  final String? libraryUrl;
  final bool inLibrary;
  final bool adding;
  final VoidCallback onAdd;
  final bool saved;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final a = article;
    final t = Theme.of(context).textTheme;
    void open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    Widget link(String label, String url) => TextButton(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
          onPressed: () => open(url),
          child: Text(label),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(a.title, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
          const SizedBox(width: 8),
          IconButton(
            tooltip: saved ? 'Saved' : 'Save to the shortlist',
            onPressed: saved ? null : onSave,
            icon: Icon(saved ? Icons.bookmark : Icons.bookmark_add_outlined),
          ),
          inLibrary
              ? const Chip(avatar: Icon(Icons.check, size: 16), label: Text('In Mendeley'))
              : OutlinedButton.icon(
                  onPressed: adding ? null : onAdd,
                  icon: adding
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.add, size: 18),
                  label: const Text('Mendeley'),
                ),
        ]),
        const SizedBox(height: 2),
        Text(
          [
            if (a.authors.isNotEmpty) '${a.authors.first} et al.',
            if (a.year != null) '${a.year}',
            if (a.journal != null) a.journal!,
          ].join(' · '),
          style: t.bodySmall,
        ),
        const SizedBox(height: 4),
        Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (a.ajg != null) Chip(label: Text('AJG ${a.ajg}'), visualDensity: VisualDensity.compact),
          if (a.vhb != null) Chip(label: Text('VHB ${a.vhb}'), visualDensity: VisualDensity.compact),
          if (a.citescore != null) Text('CiteScore ${a.citescore}', style: t.bodySmall),
          Tooltip(
            message: 'Show the citing articles in Scopus',
            child: InkWell(onTap: () => open(a.citedByUrl), child: Text('Cited ${a.citedBy}', style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600))),
          ),
          if (a.openAccess) const Chip(label: Text('Open access'), visualDensity: VisualDensity.compact),
          if (a.doi != null) link('DOI', 'https://doi.org/${a.doi}'),
          link('Scopus', a.scopusUrl),
          link('Google Scholar', a.scholarUrl),
          if (libraryUrl != null) link('Library', libraryUrl!),
        ]),
      ]),
    );
  }
}
