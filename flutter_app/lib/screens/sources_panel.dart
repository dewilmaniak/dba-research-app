import 'package:flutter/material.dart';

import '../api/mendeley_errors.dart';
import '../api/open_access.dart';
import '../api/openalex.dart';
import '../api/scopus.dart';
import '../app_state.dart';
import '../data/rankings.dart';
import 'article_tile.dart';

enum SourcesTab { references, citing }

enum SourcesSort { cited, quality, newest, author }

const _sortLabels = {
  SourcesSort.cited: 'Most cited',
  SourcesSort.quality: 'Best journal',
  SourcesSort.newest: 'Newest',
  SourcesSort.author: 'Author A–Z',
};

/// A paper whose sources are shown: the open PDF first, then each one the person goes into.
typedef SourcePaper = ({String title, String? doi});

/// The sources of a paper, beside the PDF: its reference list ("References") and the papers that
/// cite it ("Cited by"), from OpenAlex. Each can be saved, added to Mendeley or opened, and "Its
/// sources" goes one step further into that paper's own sources (snowballing); back returns.
class SourcesPanel extends StatefulWidget {
  const SourcesPanel({super.key, required this.app, required this.paper, this.onClose});

  final AppState app;
  final SourcePaper paper;
  final VoidCallback? onClose;

  @override
  State<SourcesPanel> createState() => _SourcesPanelState();
}

class _SourcesPanelState extends State<SourcesPanel> {
  late final _trail = <SourcePaper>[widget.paper];
  late Future<PaperSources> _future = _load();
  var _tab = SourcesTab.references;
  var _sort = SourcesSort.cited;
  var _rankedOnly = false;
  final _filter = TextEditingController();
  final _adding = <String>{};
  final _added = <String>{};

  AppState get app => widget.app;

  Future<PaperSources> _load() => app.sources(doi: _trail.last.doi, title: _trail.last.title);

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  void _go(SourcePaper p) => setState(() {
        _trail.add(p);
        _tab = SourcesTab.references;
        _filter.clear();
        _future = _load();
      });

  void _back() => setState(() {
        _trail.removeLast();
        _future = _load();
      });

  void _snack(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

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
    final t = Theme.of(context).textTheme;
    final sc = Theme.of(context).colorScheme;
    return Material(
      color: sc.surfaceContainerLow,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 4, 0),
          child: Row(children: [
            if (_trail.length > 1)
              IconButton(tooltip: 'Back to the previous paper', icon: const Icon(Icons.arrow_back), onPressed: _back)
            else
              const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.account_tree_outlined, size: 22)),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_trail.length > 1 ? 'Sources of a source' : 'Sources', style: t.titleMedium),
                Text(_trail.last.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodySmall?.copyWith(color: sc.onSurfaceVariant)),
              ]),
            ),
            if (widget.onClose != null)
              IconButton(tooltip: 'Close sources', icon: const Icon(Icons.close), onPressed: widget.onClose),
          ]),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: app,
            builder: (context, _) => FutureBuilder<PaperSources>(
              future: _future,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snap.hasError) {
                  return _message(
                    Icons.cloud_off,
                    snap.error is OpenAlexException ? '${snap.error}' : 'The sources could not be loaded.',
                    action: TextButton(
                        onPressed: () => setState(() => _future = _load()), child: const Text('Try again')),
                  );
                }
                return _sources(context, snap.data!);
              },
            ),
          ),
        ),
      ]),
    );
  }

  Widget _message(IconData icon, String text, {Widget? action}) => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 40, color: Theme.of(context).colorScheme.outlineVariant),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center),
            ?action,
          ]),
        ),
      );

  Widget _sources(BuildContext context, PaperSources s) {
    if (s.work == null) {
      return _message(
          Icons.search_off,
          _trail.last.doi == null
              ? 'OpenAlex does not know this paper. It has no DOI here and its title was not found.'
              : 'OpenAlex does not know this paper (DOI ${_trail.last.doi}).');
    }
    final t = Theme.of(context).textTheme;
    final sc = Theme.of(context).colorScheme;
    final all = _tab == SourcesTab.references ? s.references : s.citing;
    final shown = sortSources(filterSources(all, _filter.text, rankedOnly: _rankedOnly), _sort);
    final ids = app.signedIn ? app.libraryIds() : (dois: <String>{}, eids: <String>{});
    final saved = app.research.savedIds();
    final note = _tab == SourcesTab.references
        ? (s.references.isEmpty
            ? 'OpenAlex has no reference list for this paper.'
            : '${s.references.length} references${s.unmatched > 0 ? ' (${s.unmatched} more not found)' : ''}.')
        : (s.work!.citedBy == 0
            ? 'No paper in OpenAlex cites this one yet.'
            : s.work!.citedBy > s.citing.length
                ? 'The ${s.citing.length} most cited of ${s.work!.citedBy} citing papers.'
                : '${s.citing.length} citing papers.');

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
        child: SegmentedButton<SourcesTab>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
                value: SourcesTab.references,
                label: Text('References (${s.references.length})'),
                tooltip: 'The papers this one cites'),
            ButtonSegment(
                value: SourcesTab.citing,
                label: Text('Cited by (${s.work!.citedBy})'),
                tooltip: 'Later papers that cite this one'),
          ],
          selected: {_tab},
          onSelectionChanged: (v) => setState(() => _tab = v.first),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
        child: TextField(
          controller: _filter,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.filter_list, size: 20),
            hintText: 'Filter by title, author, journal',
            suffixIcon: _filter.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.clear, size: 18),
                    onPressed: () => setState(_filter.clear),
                  ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 0),
        child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilterChip(
            label: const Text('Ranked journals'),
            tooltip: 'Only journals rated in AJG or VHB',
            selected: _rankedOnly,
            onSelected: (v) => setState(() => _rankedOnly = v),
          ),
          DropdownButtonHideUnderline(
            child: DropdownButton<SourcesSort>(
              value: _sort,
              style: t.labelLarge,
              onChanged: (v) => setState(() => _sort = v!),
              items: [for (final e in _sortLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
            ),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
        child: Text(
          shown.length == all.length ? note : '$note ${shown.length} shown.',
          style: t.bodySmall?.copyWith(color: sc.onSurfaceVariant),
        ),
      ),
      Expanded(
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 24),
          itemCount: shown.length,
          separatorBuilder: (_, _) => const SizedBox(height: 6),
          itemBuilder: (_, i) {
            final a = shown[i];
            final inLibrary =
                _added.contains(a.eid) || ids.eids.contains(a.eid) || (a.doi != null && ids.dois.contains(a.doi));
            return ArticleTile(
              article: a,
              libraryUrl: libraryLink(app.libraryLinkTemplate, a.doi, title: a.title),
              inLibrary: inLibrary,
              adding: _adding.contains(a.eid),
              onAdd: () => _add(a),
              saved: saved.contains(a.eid),
              onSave: () => app.saveArticle(a),
              onExplore: () => _go((title: a.title, doi: a.doi)),
            );
          },
        ),
      ),
    ]);
  }
}

/// The articles whose title, authors, journal or year contain [query]; with [rankedOnly], only
/// those in a journal rated by AJG or VHB.
List<Article> filterSources(List<Article> all, String query, {bool rankedOnly = false}) {
  final q = query.toLowerCase().trim();
  return [
    for (final a in all)
      if ((!rankedOnly || a.ajg != null || a.vhb != null) &&
          (q.isEmpty || [a.title, ...a.authors, a.journal ?? '', '${a.year ?? ''}'].join(' ').toLowerCase().contains(q)))
        a,
  ];
}

/// [list] in the chosen order (a new list).
List<Article> sortSources(List<Article> list, SourcesSort sort) {
  String last(Article a) => (a.authors.firstOrNull ?? '').split(' ').last.toLowerCase();
  int byCites(Article x, Article y) => y.citedBy.compareTo(x.citedBy);
  return [...list]..sort((x, y) => switch (sort) {
        SourcesSort.cited => byCites(x, y),
        SourcesSort.quality => qualityLevel(y.ajg, y.vhb).compareTo(qualityLevel(x.ajg, x.vhb)) != 0
            ? qualityLevel(y.ajg, y.vhb).compareTo(qualityLevel(x.ajg, x.vhb))
            : byCites(x, y),
        SourcesSort.newest => (y.year ?? 0).compareTo(x.year ?? 0),
        SourcesSort.author => last(x).compareTo(last(y)),
      });
}
