import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/mendeley_errors.dart';
import '../api/open_access.dart';
import '../app_state.dart';
import '../data/library_db.dart';
import '../services/article.dart';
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
        builder: (_) => ReaderScreen(speaker: app.speaker, paper: _paper, path: file.path),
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

  /// One article: the library page in the app, the PDF found there goes to Mendeley.
  Future<void> _fromLibrary(String link) async {
    final r = await getPdfFromLibrary(context, url: Uri.parse(link), title: _paper.title);
    if (r == null || !mounted) return;
    if (r.pdf != null) {
      await _upload(r.pdf!, 'PDF from the library uploaded to Mendeley.');
    } else if (r.openedInBrowser) {
      _snack('Opened in your browser. Download the PDF there, then use “Attach PDF…”.');
    }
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
  Widget build(BuildContext context) {
    final p = _paper;
    final t = Theme.of(context).textTheme;
    final rating = app.rate(p);
    final link = libraryLink(app.libraryLinkTemplate, p.doi);
    return Scaffold(
      appBar: AppBar(title: const Text('Paper')),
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
                        onPressed: () => launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication),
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
            ]),
            Text('Read aloud by this device’s own voice; works offline. The reference list is skipped.',
                style: t.bodySmall),
            if (p.tags.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final tag in p.tags) Chip(label: Text(tag))]),
            ],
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
    final loading = what == ListenWhat.article && _busy == 'listen';
    return OutlinedButton.icon(
      onPressed: enabled && (_busy == null || active) ? () => _listen(what) : null,
      icon: loading
          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          : Icon(active ? Icons.stop : Icons.play_arrow),
      label: Text(active ? 'Stop' : label),
    );
  }
}
