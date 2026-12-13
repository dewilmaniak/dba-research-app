import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/mendeley_errors.dart';
import '../api/open_access.dart';
import '../app_state.dart';
import '../data/annotations.dart';
import '../data/library_db.dart';
import '../services/article.dart';
import '../services/highlight_text.dart';
import '../services/pdf_inbox.dart';
import '../services/speaker.dart';
import '../theme.dart';
import 'folder_dialogs.dart';
import 'library_pdf_screen.dart';
import 'reader_screen.dart';

/// Details of one paper: abstract, ratings, tags, DOI, its PDFs and reading aloud.
class PaperScreen extends StatefulWidget {
  const PaperScreen({super.key, required this.app, required this.paper});

  final AppState app;
  final Paper paper;

  @override
  State<PaperScreen> createState() => _PaperScreenState();
}

class _PaperScreenState extends State<PaperScreen> {
  String? _busy; // file id being downloaded, or 'listen' / 'attach'
  late Paper _paper = widget.paper;

  AppState get app => widget.app;

  void _snack(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _open(MendeleyFile f) async {
    setState(() => _busy = f.id);
    try {
      final file = await app.library.ensurePdf(app.client, f);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(speaker: app.speaker, paper: _paper, path: file.path, app: app, file: f),
      ));
    } on MendeleyException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _listen(ListenWhat what) async {
    final p = _paper;
    if (app.speaker.isPlaying(p.id, what)) {
      await app.speaker.stop();
      return;
    }
    String text;
    var chapters = const <Chapter>[];
    var paragraphs = const <int>[];
    if (what == ListenWhat.abstract) {
      text = '${p.title}. ${p.abstract ?? ''}';
    } else if (what == ListenWhat.highlights) {
      setState(() => _busy = 'listen');
      try {
        final file = await app.library.ensurePdf(app.client, p.files.first);
        final hash = p.files.first.filehash;
        final article = await highlightsArticle(file.path,
            app.annotations(p.id).where((a) => a.filehash == null || hash == null || a.filehash == hash));
        text = article.text;
        chapters = article.chapters;
      } on MendeleyException catch (e) {
        _snack(e.message);
        return;
      } catch (_) {
        _snack('Could not read the highlights of this PDF.');
        return;
      } finally {
        if (mounted) setState(() => _busy = null);
      }
      if (text.isEmpty) {
        _snack('The highlights have no readable text (the PDF may be a scan).');
        return;
      }
    } else {
      setState(() => _busy = 'listen');
      try {
        final file = await app.library.ensurePdf(app.client, p.files.first);
        final article = await readArticle(file.path);
        text = article.text;
        chapters = article.chapters;
        paragraphs = article.paragraphs;
      } on MendeleyException catch (e) {
        _snack(e.message);
        return;
      } catch (_) {
        _snack('Could not read the text of this PDF.');
        return;
      } finally {
        if (mounted) setState(() => _busy = null);
      }
      if (text.length < 200) {
        _snack('This PDF has no readable text (it may be a scan).');
        return;
      }
    }
    app.speaker.play(id: p.id, title: p.title, what: what, text: text, chapters: chapters, paragraphs: paragraphs);
  }

  Future<void> _attach() async {
    final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['pdf']);
    if (picked == null) return;
    await _upload(await picked.readAsBytes(), 'PDF uploaded to Mendeley.');
  }

  /// A wrong PDF attached: pick the right one; it takes the old one's place in Mendeley.
  Future<void> _replace() async {
    final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['pdf']);
    if (picked == null || !mounted) return;
    final marks = app.annotations(_paper.id).where((a) => a.type != AnnotationType.note).length;
    final old = _paper.files.map((f) => f.fileName ?? 'the PDF').join(', ');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Replace the PDF?'),
        content: Text([
          '“${picked.name}” takes the place of $old in Mendeley. The old file is removed there and on this device.',
          if (marks > 0) '$marks highlights and notes belong to the old PDF and will no longer show.',
        ].join('\n\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Replace')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = 'attach');
    try {
      await app.replacePdf(_paper, await picked.readAsBytes());
      _reload();
      _snack('PDF replaced in Mendeley.');
    } on MendeleyException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// A wrong PDF attached and no right one at hand: take it off the paper.
  Future<void> _removePdf() async {
    final marks = app.annotations(_paper.id).where((a) => a.type != AnnotationType.note).length;
    final old = _paper.files.map((f) => f.fileName ?? 'the PDF').join(', ');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove the PDF?'),
        content: Text([
          '$old is removed from this paper in Mendeley and from this device. The paper itself stays in your library.',
          if (marks > 0) '$marks highlights and notes belong to this PDF and will no longer show.',
        ].join('\n\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = 'attach');
    try {
      await app.removePdf(_paper);
      _reload();
      _snack('PDF removed.');
    } on MendeleyException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// One article: the library page in the app, the PDF found there goes to Mendeley.
  Future<void> _fromLibrary(String link) async {
    // a free open-access copy first; the library, and last the browser, only when there is none
    final doi = _paper.doi;
    if (doi != null && app.unpaywallEmail.isNotEmpty) {
      setState(() => _busy = 'attach');
      List<int>? free;
      try {
        free = await OpenAccess(app.unpaywallEmail).download(doi);
      } catch (_) {
        free = null; // no answer: go on with the library
      } finally {
        if (mounted) setState(() => _busy = null);
      }
      if (!mounted) return;
      if (free != null) return _upload(free, 'Free open-access PDF uploaded to Mendeley.');
    }
    final r = await getPdfFromLibrary(context, url: Uri.parse(link), title: _paper.title, doi: _paper.doi);
    if (r == null || !mounted) return;
    if (r.pdf != null) {
      await _upload(r.pdf!, 'PDF from the library uploaded to Mendeley.');
    } else if (r.openedInBrowser) {
      _inBrowser();
    }
  }

  /// The browser shows the publisher: the app watches Downloads for the PDF (on computers).
  void _inBrowser() {
    app.awaitPdfInDownloads(_paper);
    _snack(canWatchDownloads
        ? 'Opened in your browser. Download the PDF there; the app finds it in Downloads and asks to attach it.'
        : 'Opened in your browser. Download the PDF there, then use “Attach PDF…”.');
  }

  Future<void> _upload(List<int> bytes, String done) async {
    setState(() => _busy = 'attach');
    try {
      await app.attachPdf(_paper, bytes);
      final updated = app.library.papers().where((x) => x.id == _paper.id).firstOrNull;
      if (updated != null) _paper = updated;
      _snack(done);
    } on MendeleyException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  void initState() {
    super.initState();
    app.addListener(_reload);
  }

  @override
  void dispose() {
    app.removeListener(_reload);
    super.dispose();
  }

  /// After a sync or a change: the paper as it is now.
  /// Moves the paper to Mendeley's trash, after asking; it can be restored there.
  Future<void> _trash() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.delete_outline),
        title: const Text('Move to trash?'),
        content: Text('“${_paper.title}” goes to the trash in Mendeley, with its PDF, highlights and notes. '
            'It is removed from this device. You can restore it from the trash in Mendeley.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Move to trash')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    app.removeListener(_reload);
    app.trashPaper(_paper.id);
    Navigator.of(context).pop();
    messenger.showSnackBar(const SnackBar(content: Text('Moved to the trash in Mendeley.')));
  }

  void _reload() {
    final now = app.library.paper(_paper.id);
    if (now != null && mounted) setState(() => _paper = now);
  }

  Annotation? get _note =>
      app.annotations(_paper.id).where((a) => a.type == AnnotationType.note).firstOrNull;

  Future<void> _editNote() async {
    final note = _note;
    final text = TextEditingController(text: note?.text ?? '');
    final saved = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Notes on this paper'),
        content: SizedBox(
          width: 520,
          child: TextField(controller: text, autofocus: true, minLines: 6, maxLines: 16,
              decoration: const InputDecoration()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, text.text), child: const Text('Save')),
        ],
      ),
    );
    text.dispose();
    if (saved == null || saved.trim() == (note?.text ?? '').trim()) return;
    if (note == null) {
      app.addAnnotation({'type': 'note', 'document_id': _paper.id, 'text': saved.trim()});
    } else if (saved.trim().isEmpty) {
      app.deleteAnnotation(note.id);
    } else {
      app.updateAnnotation(note.id, {'text': saved.trim()});
    }
  }

  /// The Mendeley folders the paper is in, and a button to change them.
  Widget _folders(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final mine = app.library.foldersOf(_paper.id);
    final paths = [for (final (id, path) in app.library.folderPaths()) if (mine.contains(id)) path];
    return Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      for (final path in paths)
        Chip(
          avatar: Icon(Icons.folder_outlined, size: 15, color: s.onSurfaceVariant),
          label: Text(path),
          visualDensity: VisualDensity.compact,
        ),
      TextButton.icon(
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        icon: Icon(paths.isEmpty ? Icons.create_new_folder_outlined : Icons.edit_outlined, size: 16),
        label: Text(paths.isEmpty ? 'Add to folder' : 'Folders'),
        onPressed: () async {
          await editPaperFolders(context, app, _paper.id, _paper.title);
          if (mounted) setState(() {});
        },
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final p = _paper;
    final note = _note;
    final marks = app.annotations(p.id).where((a) => a.type != AnnotationType.note).length;
    final t = Theme.of(context).textTheme;
    final rating = app.rate(p);
    final link = libraryLink(app.libraryLinkTemplate, p.doi, title: p.title);
    final s = Theme.of(context).colorScheme;
    final busyIcon = const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2));
    final hasHighlights = app.annotations(p.id).any((a) => a.type == AnnotationType.highlight);
    // ratings are shown as badges; the same ratings kept as tags would only repeat them
    final tags = p.tags.where((x) => !RegExp(r'^(AJG|VHB)\b', caseSensitive: false).hasMatch(x.trim())).toList();
    final meta = [p.authorsShort, if (p.year != null) '${p.year}'].where((x) => x.isNotEmpty).join(' · ');

    // the one thing to do next is the big button: read the PDF, or get it
    final actions = <Widget>[
      for (final (i, f) in p.files.indexed)
        FilledButton.icon(
          onPressed: _busy == null ? () => _open(f) : null,
          icon: _busy == f.id ? busyIcon : const Icon(Icons.chrome_reader_mode_outlined, size: 20),
          label: Text(_busy == f.id ? 'Downloading…' : (p.files.length > 1 ? 'Read PDF ${i + 1}' : 'Read PDF')),
        ),
      if (p.files.isEmpty && link != null)
        FilledButton.icon(
          onPressed: _busy == null
              ? () async {
                  if (canGetPdfInApp) return _fromLibrary(link);
                  await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
                  if (mounted) _inBrowser();
                }
              : null,
          icon: _busy == 'attach' ? busyIcon : const Icon(Icons.download_rounded, size: 20),
          label: const Text('Get PDF'),
        ),
      if (p.files.isEmpty)
        (link == null ? FilledButton.icon : OutlinedButton.icon)(
          onPressed: _busy == null ? _attach : null,
          icon: link == null && _busy == 'attach' ? busyIcon : const Icon(Icons.upload_file_rounded, size: 20),
          label: const Text('Attach file…'),
        ),
      if (p.doi != null)
        OutlinedButton.icon(
          onPressed: () => launchUrl(Uri.parse('https://doi.org/${p.doi}'), mode: LaunchMode.externalApplication),
          icon: const Icon(Icons.open_in_new_rounded, size: 18),
          label: const Text('Publisher page'),
        ),
    ];

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 60,
        actions: [
          IconButton(
            tooltip: p.read ? 'Mark as unread' : 'Mark as read',
            icon: Icon(p.read ? Icons.mark_email_read_outlined : Icons.mark_email_unread_outlined),
            onPressed: () => app.updatePaper(p.id, {'read': !p.read}),
          ),
          IconButton(
            tooltip: p.starred ? 'Remove from favourites' : 'Add to favourites',
            icon: Icon(p.starred ? Icons.star_rounded : Icons.star_outline_rounded,
                color: p.starred ? Brand.gold : null),
            onPressed: () => app.updatePaper(p.id, {'starred': !p.starred}),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: const Icon(Icons.more_horiz_rounded),
            onSelected: (v) => switch (v) {
              'replace' => _replace(),
              'removePdf' => _removePdf(),
              'attach' => _attach(),
              'trash' => _trash(),
              _ => null,
            },
            itemBuilder: (_) => [
              if (p.files.isNotEmpty)
                const PopupMenuItem(
                    value: 'replace',
                    child: ListTile(leading: Icon(Icons.swap_horiz_rounded), title: Text('Replace PDF…'))),
              if (p.files.isNotEmpty)
                const PopupMenuItem(
                    value: 'removePdf',
                    child: ListTile(leading: Icon(Icons.link_off_rounded), title: Text('Remove PDF…'))),
              const PopupMenuItem(
                  value: 'trash',
                  child: ListTile(leading: Icon(Icons.delete_outline_rounded), title: Text('Move to trash'))),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListenableBuilder(
        listenable: app.speaker,
        builder: (context, _) => Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 40),
              children: [
                if (p.source != null || rating.ajg != null || rating.vhb != null)
                  Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    if (rating.ajg != null) RatingBadge('AJG ${rating.ajg}', top: isTopRating(ajg: rating.ajg)),
                    if (rating.vhb != null) RatingBadge('VHB ${rating.vhb}', top: isTopRating(vhb: rating.vhb)),
                    if (p.source != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 2),
                        child: Text(p.source!,
                            style: t.bodyMedium?.copyWith(color: s.onSurfaceVariant, fontStyle: FontStyle.italic)),
                      ),
                  ]),
                const SizedBox(height: 12),
                SelectableText(p.title, style: t.headlineSmall?.copyWith(fontSize: 26)),
                const SizedBox(height: 8),
                if (meta.isNotEmpty) Text(meta, style: t.bodyLarge?.copyWith(color: s.onSurfaceVariant)),
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    for (final tag in tags)
                      Chip(
                        avatar: Icon(Icons.sell_outlined, size: 14, color: s.onSurfaceVariant),
                        label: Text(tag),
                        visualDensity: VisualDensity.compact,
                      ),
                  ]),
                ],
                const SizedBox(height: 12),
                _folders(context),
                const SizedBox(height: 20),
                Wrap(spacing: 10, runSpacing: 10, children: actions),
                const SizedBox(height: 24),
                Section(
                  title: 'Listen',
                  subtitle: 'Offline, with this device’s voice · references skipped',
                  child: Wrap(spacing: 8, runSpacing: 8, children: [
                    _listenButton(ListenWhat.abstract, 'Abstract', enabled: p.abstract?.trim().isNotEmpty == true),
                    _listenButton(ListenWhat.article, 'Whole article', enabled: p.files.isNotEmpty),
                    if (p.files.isNotEmpty && hasHighlights)
                      _listenButton(ListenWhat.highlights, 'Only highlights', enabled: true),
                  ]),
                ),
                const SizedBox(height: 12),
                Section(
                  title: 'Notes',
                  subtitle: marks > 0 ? '$marks highlight${marks == 1 ? '' : 's'} and notes in the PDF' : null,
                  trailing: TextButton.icon(
                    onPressed: _editNote,
                    icon: Icon(note == null ? Icons.add_rounded : Icons.edit_outlined, size: 18),
                    label: Text(note == null ? 'Add note' : 'Edit'),
                  ),
                  child: note != null
                      ? SelectableText(note.text, style: t.bodyLarge?.copyWith(height: 1.5))
                      : Text('Your thoughts on this paper, kept in Mendeley.',
                          style: t.bodyMedium?.copyWith(color: s.onSurfaceVariant)),
                ),
                const SizedBox(height: 12),
                Section(
                  title: 'Abstract',
                  child: SelectableText(
                      p.abstract?.trim().isNotEmpty == true ? p.abstract! : 'No abstract in Mendeley.',
                      style: t.bodyLarge?.copyWith(height: 1.6)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _listenButton(ListenWhat what, String label, {required bool enabled}) {
    final active = app.speaker.isPlaying(_paper.id, what);
    final loading = what != ListenWhat.abstract && _busy == 'listen';
    final icon = loading
        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
        : Icon(active ? Icons.stop_rounded : Icons.play_arrow_rounded, size: 20);
    final onPressed = enabled && (_busy == null || active) ? () => _listen(what) : null;
    // the one playing stands out
    return active
        ? FilledButton.tonalIcon(onPressed: onPressed, icon: icon, label: const Text('Stop'))
        : OutlinedButton.icon(onPressed: onPressed, icon: icon, label: Text(label));
  }
}
