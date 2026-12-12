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
    app.speaker.play(id: p.id, title: p.title, what: what, text: text, chapters: chapters);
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

  /// One article: the library page in the app, the PDF found there goes to Mendeley.
  Future<void> _fromLibrary(String link) async {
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
              decoration: const InputDecoration(border: OutlineInputBorder())),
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

  @override
  Widget build(BuildContext context) {
    final p = _paper;
    final note = _note;
    final marks = app.annotations(p.id).where((a) => a.type != AnnotationType.note).length;
    final t = Theme.of(context).textTheme;
    final rating = app.rate(p);
    final link = libraryLink(app.libraryLinkTemplate, p.doi);
    return Scaffold(
      appBar: AppBar(title: const Text('Paper'), actions: [
        IconButton(
          tooltip: p.read ? 'Mark as unread' : 'Mark as read',
          icon: Icon(p.read ? Icons.mark_email_read_outlined : Icons.mark_email_unread_outlined),
          onPressed: () => app.updatePaper(p.id, {'read': !p.read}),
        ),
        IconButton(
          tooltip: p.starred ? 'Remove from favourites' : 'Add to favourites',
          icon: Icon(p.starred ? Icons.star : Icons.star_border, color: p.starred ? Colors.amber.shade700 : null),
          onPressed: () => app.updatePaper(p.id, {'starred': !p.starred}),
        ),
      ]),
      body: ListenableBuilder(
        listenable: app.speaker,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(20),
          children: [
            SelectableText(p.title, style: t.headlineSmall),
            const SizedBox(height: 8),
            Text([p.authorsShort, if (p.year != null) '${p.year}'].where((s) => s.isNotEmpty).join(' · '), style: t.bodyLarge),
            if (p.source != null) Text(p.source!, style: t.bodyLarge?.copyWith(fontStyle: FontStyle.italic)),
            if (rating.ajg != null || rating.vhb != null) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 6, children: [
                if (rating.ajg != null) Chip(label: Text('AJG ${rating.ajg}')),
                if (rating.vhb != null) Chip(label: Text('VHB ${rating.vhb}')),
              ]),
            ],
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final (i, f) in p.files.indexed)
                FilledButton.icon(
                  onPressed: _busy == null ? () => _open(f) : null,
                  icon: _busy == f.id
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.menu_book),
                  label: Text(_busy == f.id ? 'Downloading…' : (p.files.length > 1 ? 'Read PDF ${i + 1}' : 'Read PDF')),
                ),
              if (p.files.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: _busy == null ? _replace : null,
                  icon: _busy == 'attach'
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.swap_horiz),
                  label: const Text('Replace PDF…'),
                ),
              if (p.files.isEmpty)
                FilledButton.tonalIcon(
                  onPressed: _busy == null ? _attach : null,
                  icon: _busy == 'attach'
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.upload_file),
                  label: const Text('Attach PDF…'),
                ),
              if (p.files.isEmpty && link != null)
                canGetPdfInApp
                    ? FilledButton.icon(
                        onPressed: _busy == null ? () => _fromLibrary(link) : null,
                        icon: const Icon(Icons.local_library),
                        label: const Text('Get PDF from library'),
                      )
                    : OutlinedButton.icon(
                        onPressed: () async {
                          await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
                          if (mounted) _inBrowser();
                        },
                        icon: const Icon(Icons.local_library_outlined),
                        label: const Text('Library'),
                      ),
              if (p.doi != null)
                OutlinedButton.icon(
                  onPressed: () => launchUrl(Uri.parse('https://doi.org/${p.doi}'), mode: LaunchMode.externalApplication),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('DOI'),
                ),
            ]),
            const SizedBox(height: 12),
            Text('Listen', style: t.titleMedium),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _listenButton(ListenWhat.abstract, 'Abstract', enabled: p.abstract?.trim().isNotEmpty == true),
              _listenButton(ListenWhat.article, 'Whole article', enabled: p.files.isNotEmpty),
              if (p.files.isNotEmpty && app.annotations(p.id).any((a) => a.type == AnnotationType.highlight))
                _listenButton(ListenWhat.highlights, 'Only highlights', enabled: true),
            ]),
            Text('Read aloud by this device’s own voice; works offline. The reference list is skipped.',
                style: t.bodySmall),
            if (p.tags.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final tag in p.tags) Chip(label: Text(tag))]),
            ],
            const SizedBox(height: 20),
            Row(children: [
              Text('Notes', style: t.titleMedium),
              if (marks > 0) ...[
                const SizedBox(width: 8),
                Text('· $marks highlight${marks == 1 ? '' : 's'} and notes in the PDF', style: t.bodySmall),
              ],
              const Spacer(),
              TextButton.icon(
                onPressed: _editNote,
                icon: Icon(note == null ? Icons.add : Icons.edit_outlined, size: 18),
                label: Text(note == null ? 'Add' : 'Edit'),
              ),
            ]),
            if (note != null) SelectableText(note.text, style: t.bodyLarge?.copyWith(height: 1.4)),
            const SizedBox(height: 20),
            Text('Abstract', style: t.titleMedium),
            const SizedBox(height: 6),
            SelectableText(p.abstract?.trim().isNotEmpty == true ? p.abstract! : 'No abstract in Mendeley.',
                style: t.bodyLarge?.copyWith(height: 1.5)),
            const SizedBox(height: 80),
          ],
        ),
      ),
    );
  }

  Widget _listenButton(ListenWhat what, String label, {required bool enabled}) {
    final active = app.speaker.isPlaying(_paper.id, what);
    final loading = what != ListenWhat.abstract && _busy == 'listen';
    return OutlinedButton.icon(
      onPressed: enabled && (_busy == null || active) ? () => _listen(what) : null,
      icon: loading
          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          : Icon(active ? Icons.stop : Icons.play_arrow),
      label: Text(active ? 'Stop' : label),
    );
  }
}
