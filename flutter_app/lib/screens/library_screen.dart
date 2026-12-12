import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mendeley_errors.dart';
import '../app_state.dart';
import '../data/library_db.dart';
import '../data/annotations.dart';
import '../theme.dart';
import 'paper_screen.dart';
import 'sign_in.dart';

enum SortBy { added, year, title }

const _sortLabels = {SortBy.added: 'Recently added', SortBy.year: 'Newest publication', SortBy.title: 'Title A–Z'};

/// The Mendeley library: folders beside (wide screens) or in a menu (phones), and the papers.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.app, required this.openSettings});

  final AppState app;
  final VoidCallback openSettings;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String? _folderId;
  String _query = '';
  SortBy _sort = SortBy.added;
  bool _syncedThisSession = false;
  final _search = TextEditingController();

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      if (!mounted) return;
      setState(() {
        _folderId = prefs.getString('folder');
        _sort = SortBy.values.asNameMap()[prefs.getString('sort')] ?? SortBy.added;
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncOnce());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _syncOnce() {
    if (!_syncedThisSession && app.signedIn) {
      _syncedThisSession = true;
      _sync(quiet: true);
    }
  }

  void _snack(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _sync({bool quiet = false}) async {
    try {
      final r = await app.sync();
      if (!quiet && mounted) _snack('Synced: ${r.documents} papers, ${r.folders} folders, ${r.files} PDFs.');
    } on MendeleyException catch (e) {
      if (mounted && !(quiet && e is Offline)) _snack(e.message);
    }
  }

  Future<void> _signIn() async {
    try {
      await signInToMendeley(context, app.auth);
      await app.refreshLogin();
      _syncedThisSession = false;
      _syncOnce();
    } on MendeleyException catch (e) {
      if (mounted) _snack(e.message);
    }
  }

  Future<void> _pickFolder(String? id) async {
    setState(() => _folderId = id);
    final prefs = await SharedPreferences.getInstance();
    id == null ? await prefs.remove('folder') : await prefs.setString('folder', id);
  }

  Future<void> _setSort(SortBy s) async {
    setState(() => _sort = s);
    await (await SharedPreferences.getInstance()).setString('sort', s.name);
  }

  List<Paper> _visible(List<Paper> all) {
    final list = all.where((p) => p.matches(_query)).toList();
    switch (_sort) {
      case SortBy.added:
        list.sort((a, b) => b.created.compareTo(a.created));
      case SortBy.year:
        list.sort((a, b) => (b.year ?? 0).compareTo(a.year ?? 0));
      case SortBy.title:
        list.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        if (!app.configured) {
          return _Message(
            icon: Icons.key,
            text: 'Enter your Mendeley app ID and secret in Settings to see your library here.',
            action: FilledButton(onPressed: widget.openSettings, child: const Text('Open Settings')),
          );
        }
        if (!app.signedIn) {
          return _Message(
            icon: Icons.login,
            text: 'Sign in to Mendeley to see your library.',
            action: FilledButton(onPressed: _signIn, child: const Text('Sign in to Mendeley')),
          );
        }
        final folders = app.library.folderTree();
        if (_folderId != null && _find(folders, _folderId!) == null) _folderId = null; // folder was deleted
        final all = app.library.papers(folderId: _folderId);
        final papers = _visible(all);
        final wide = MediaQuery.sizeOf(context).width >= 760;
        final folderName = _folderId == null ? 'All papers' : _find(folders, _folderId!)!.name;

        final list = Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 12, 6),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search),
                    hintText: 'Search library',
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () => setState(() {
                                  _search.clear();
                                  _query = '';
                                })),
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
              PopupMenuButton<SortBy>(
                tooltip: 'Sort',
                icon: const Icon(Icons.sort),
                initialValue: _sort,
                onSelected: _setSort,
                itemBuilder: (_) => [for (final s in SortBy.values) PopupMenuItem(value: s, child: Text(_sortLabels[s]!))],
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 2, 20, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                app.library.lastSync == null
                    ? (app.syncing ? 'Loading your library…' : 'Not synced yet.')
                    : [
                        '${papers.length} of ${all.length} papers · synced ${_ago(app.library.lastSync!)}',
                        if (app.pdfDownload case (final done, final total)) 'saving PDFs for offline use $done of $total'
                        else if (app.missingPdfCount case final n when n > 0) '$n PDFs not on this device yet',
                      ].join(' · '),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _sync,
              child: papers.isEmpty
                  ? ListView(children: [
                      Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(app.library.lastSync == null ? '' : 'No papers here.', textAlign: TextAlign.center)),
                    ])
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      itemCount: papers.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => _PaperTile(app: app, paper: papers[i]),
                    ),
            ),
          ),
        ]);

        return Scaffold(
          appBar: AppBar(
            title: Text(wide ? 'Library' : folderName),
            toolbarHeight: 64,
            actions: [
              if (!wide && folders.isNotEmpty)
                IconButton(
                  tooltip: 'Folders',
                  icon: const Icon(Icons.folder_outlined),
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    showDragHandle: true,
                    builder: (sheet) => _FolderList(
                      folders: folders,
                      total: app.library.papers().length,
                      selected: _folderId,
                      onPick: (id) {
                        Navigator.pop(sheet);
                        _pickFolder(id);
                      },
                    ),
                  ),
                ),
              app.syncing
                  ? const Padding(
                      padding: EdgeInsets.all(14),
                      child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
                  : IconButton(
                      tooltip: app.pendingChanges > 0
                          ? 'Sync now (${app.pendingChanges} change${app.pendingChanges == 1 ? '' : 's'} not in Mendeley yet)'
                          : 'Sync now',
                      icon: Badge(
                        isLabelVisible: app.pendingChanges > 0,
                        label: Text('${app.pendingChanges}'),
                        child: const Icon(Icons.sync),
                      ),
                      onPressed: _sync),
            ],
          ),
          body: wide
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    width: 240,
                    child: _FolderList(
                        folders: folders, total: app.library.papers().length, selected: _folderId, onPick: _pickFolder),
                  ),
                  Expanded(child: list),
                ])
              : list,
        );
      },
    );
  }
}

Folder? _find(List<Folder> list, String id) {
  for (final f in list) {
    if (f.id == id) return f;
    final sub = _find(f.children, id);
    if (sub != null) return sub;
  }
  return null;
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return '${t.day}.${t.month}.${t.year}';
}

class _FolderList extends StatelessWidget {
  const _FolderList({required this.folders, required this.total, required this.selected, required this.onPick});

  final List<Folder> folders;
  final int total;
  final String? selected;
  final ValueChanged<String?> onPick;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[
      _row(context, null, 'All papers', total, 0, Icons.library_books_outlined),
    ];
    void add(List<Folder> list, int depth) {
      for (final f in list) {
        rows.add(_row(context, f.id, f.name, f.count, depth, Icons.folder_outlined));
        add(f.children, depth + 1);
      }
    }

    add(folders, 0);
    if (folders.isEmpty) {
      rows.add(const Padding(padding: EdgeInsets.all(16), child: Text('No folders')));
    }
    return ListView(padding: const EdgeInsets.fromLTRB(12, 4, 4, 16), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 0, 8),
        child: Text('FOLDERS',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                letterSpacing: 0.9, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ),
      ...rows,
    ]);
  }

  Widget _row(BuildContext context, String? id, String name, int count, int depth, IconData icon) => ListTile(
        dense: true,
        selected: id == selected,
        contentPadding: EdgeInsets.only(left: 12.0 + depth * 16, right: 12),
        visualDensity: const VisualDensity(vertical: -1),
        leading: Icon(icon, size: 20),
        title: Text(name, overflow: TextOverflow.ellipsis),
        trailing: Text('$count', style: Theme.of(context).textTheme.bodySmall),
        onTap: () => onPick(id),
      );
}

class _PaperTile extends StatelessWidget {
  const _PaperTile({required this.app, required this.paper});

  final AppState app;
  final Paper paper;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final s = Theme.of(context).colorScheme;
    final rating = app.rate(paper);
    final hasLocalPdf = paper.files.any(app.library.hasPdf);
    final marks = app.annotations(paper.id).where((a) => a.type != AnnotationType.note).length;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PaperScreen(app: app, paper: paper))),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // a dot for papers not read yet, like unread mail
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 12),
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(shape: BoxShape.circle, color: paper.read ? Colors.transparent : s.primary),
              ),
            ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(paper.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.titleSmall?.copyWith(
                        fontSize: 15,
                        height: 1.3,
                        fontWeight: paper.read ? FontWeight.w500 : FontWeight.w700,
                        color: paper.read ? s.onSurface.withValues(alpha: 0.78) : s.onSurface)),
                const SizedBox(height: 4),
                Text(
                  [paper.authorsShort, if (paper.year != null) '${paper.year}'].where((x) => x.isNotEmpty).join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodySmall?.copyWith(color: s.onSurfaceVariant),
                ),
                if (paper.source != null || rating.ajg != null || rating.vhb != null) ...[
                  const SizedBox(height: 8),
                  Row(children: [
                    if (rating.ajg != null) ...[
                      RatingBadge('AJG ${rating.ajg}', top: isTopRating(ajg: rating.ajg)),
                      const SizedBox(width: 6),
                    ],
                    if (rating.vhb != null) ...[
                      RatingBadge('VHB ${rating.vhb}', top: isTopRating(vhb: rating.vhb)),
                      const SizedBox(width: 8),
                    ],
                    if (paper.source != null)
                      Expanded(
                        child: Text(paper.source!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodySmall?.copyWith(color: s.onSurfaceVariant, fontStyle: FontStyle.italic)),
                      ),
                  ]),
                ],
              ]),
            ),
            const SizedBox(width: 8),
            Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (paper.starred) const Icon(Icons.star_rounded, size: 20, color: Brand.gold),
              if (paper.files.isNotEmpty)
                Tooltip(
                  message: hasLocalPdf ? 'PDF on this device' : 'PDF in Mendeley, downloaded when you open it',
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Icon(hasLocalPdf ? Icons.description_rounded : Icons.cloud_outlined,
                        size: 19, color: hasLocalPdf ? s.primary : s.onSurfaceVariant),
                  ),
                ),
              if (marks > 0)
                Tooltip(
                  message: '$marks highlights and notes',
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.border_color_rounded, size: 14, color: s.onSurfaceVariant),
                      const SizedBox(width: 3),
                      Text('$marks', style: t.labelSmall?.copyWith(color: s.onSurfaceVariant)),
                    ]),
                  ),
                ),
            ]),
          ]),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, required this.action});

  final IconData icon;
  final String text;
  final Widget action;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Library')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 48),
              const SizedBox(height: 16),
              Text(text, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              action,
            ]),
          ),
        ),
      );
}
