import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/mendeley_errors.dart';
import '../api/open_access.dart';
import '../app_state.dart';
import '../data/library_db.dart';
import '../data/research_db.dart';
import '../services/pdf_inbox.dart';
import '../services/article.dart';
import '../services/speaker.dart';
import 'library_pdf_screen.dart';
import 'reader_screen.dart';

/// The shortlist from searches (the desktop app's "Library" tab): get the PDF, read, listen,
/// send to GoodNotes, add to Mendeley, keep notes.
class SavedScreen extends StatefulWidget {
  const SavedScreen({super.key, required this.app});

  final AppState app;

  @override
  State<SavedScreen> createState() => _SavedScreenState();
}

class _SavedScreenState extends State<SavedScreen> {
  final _busy = <String>{};
  var _checking = false;
  Timer? _watch;

  @override
  void initState() {
    super.initState();
    // like the desktop app: while a PDF is awaited, Downloads is checked every 10 seconds
    if (canWatchDownloads) {
      _watch = Timer.periodic(const Duration(seconds: 10), (_) {
        if (app.research.saved().any((a) => a.status == SavedStatus.awaitingPdf)) _checkDownloads(quiet: true);
      });
    }
  }

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }

  AppState get app => widget.app;

  void _snack(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _run(String eid, Future<void> Function() job) async {
    setState(() => _busy.add(eid));
    try {
      await job();
    } on MendeleyException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy.remove(eid));
    }
  }

  Future<void> _getPdf(SavedArticle a) => _run(a.eid, () async {
        if (await app.fetchPdf(a)) {
          _snack('Free open-access PDF saved.');
          return;
        }
        final link = libraryLink(app.libraryLinkTemplate, a.doi);
        if (link != null && canGetPdfInApp) {
          await _fromLibrary(a, link);
          return;
        }
        if (link != null) await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
        _snack(canWatchDownloads
            ? 'No free PDF. Download it in the library page that opened; the app finds it in Downloads.'
            : 'No free PDF. Download it in the library page, then use “Attach PDF…”.');
      });

  /// One article: the library page in the app; the PDF found there is kept for the article.
  Future<void> _fromLibrary(SavedArticle a, String link) async {
    final r = await getPdfFromLibrary(context, url: Uri.parse(link), title: a.title, doi: a.doi);
    if (!mounted) return;
    if (r?.pdf != null) {
      await app.storeSavedPdf(a, r!.pdf!);
      _snack('PDF from the library saved.');
    } else if (r?.openedInBrowser == true) {
      _snack(canWatchDownloads
          ? 'Opened in your browser. Download the PDF there; the app finds it in Downloads.'
          : 'Opened in your browser. Download the PDF there, then use “Attach PDF…”.');
    }
  }

  Future<void> _attach(SavedArticle a) async {
    final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['pdf']);
    if (picked == null) return;
    await _run(a.eid, () async {
      await app.storeSavedPdf(a, await picked.readAsBytes());
      _snack('PDF saved.');
    });
  }

  Future<void> _checkDownloads({bool quiet = false}) async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final titles = await app.checkDownloads();
      if (titles.isNotEmpty) {
        _snack('Found in Downloads: ${titles.join('; ')}');
      } else if (!quiet) {
        _snack('No matching PDF in Downloads yet.');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _toMendeley(SavedArticle a) => _run(a.eid, () async {
        if (!app.signedIn) {
          _snack('Sign in to Mendeley first (Settings).');
          return;
        }
        final uploaded = await app.savedToMendeley(a);
        _snack(uploaded ? 'In Mendeley (${app.mendeleyFolder}) with the PDF.' : 'In Mendeley (${app.mendeleyFolder}).');
      });

  /// The system share sheet: GoodNotes, Files, Mail … (on iPad and Mac GoodNotes is listed there).
  Future<void> _share(SavedArticle a, BuildContext tileContext) async {
    final box = tileContext.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(ShareParams(
      files: [XFile(a.pdfPath!, mimeType: 'application/pdf')],
      fileNameOverrides: [a.fileName],
      subject: a.title,
      sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    ));
  }

  void _read(SavedArticle a) => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(speaker: app.speaker, paper: _asPaper(a), path: a.pdfPath!),
      ));

  Future<void> _listen(SavedArticle a) async {
    if (app.speaker.isPlaying('saved:${a.eid}', ListenWhat.article)) return app.speaker.stop();
    final article = await readArticle(a.pdfPath!);
    if (article.text.length < 200) {
      _snack('This PDF has no readable text (it may be a scan).');
      return;
    }
    await app.speaker.play(
        id: 'saved:${a.eid}', title: a.title, what: ListenWhat.article, text: article.text, chapters: article.chapters);
  }

  Future<void> _notes(SavedArticle a) async {
    final c = TextEditingController(text: a.notes);
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Notes'),
        content: SizedBox(
          width: 520,
          child: TextField(controller: c, maxLines: 10, minLines: 5, autofocus: true,
              decoration: const InputDecoration(border: OutlineInputBorder())),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
    c.dispose();
    if (text == null) return;
    app.research.setNotes(a.eid, text);
    app.savedChanged();
  }

  Future<void> _remove(SavedArticle a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove from the shortlist?'),
        content: Text('“${a.title}” and its PDF on this device are removed. Mendeley is not changed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) app.removeSaved(a.eid);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final items = app.research.saved();
          final waiting = items.where((a) => a.status == SavedStatus.awaitingPdf).length;
          return Scaffold(
            appBar: AppBar(
              title: Text('Saved (${items.length})'),
              actions: [
                if (canWatchDownloads && waiting > 0)
                  TextButton.icon(
                    onPressed: _checking ? null : () => _checkDownloads(),
                    icon: _checking
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.download_done),
                    label: Text('Look in Downloads ($waiting)'),
                  ),
              ],
            ),
            body: items.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(32),
                      child: Text('Nothing saved yet. Save articles from Search with the bookmark.', textAlign: TextAlign.center),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.only(bottom: 40),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) => _tile(items[i]),
                  ),
          );
        },
      );

  Widget _tile(SavedArticle a) {
    final t = Theme.of(context).textTheme;
    final busy = _busy.contains(a.eid);
    final hasPdf = a.hasPdf;
    final link = libraryLink(app.libraryLinkTemplate, a.doi);
    Widget btn(String label, IconData icon, VoidCallback? onPressed) => OutlinedButton.icon(
          style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
          onPressed: busy ? null : onPressed,
          icon: Icon(icon, size: 18),
          label: Text(label),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(a.title, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
          if (busy) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          IconButton(tooltip: 'Remove', icon: const Icon(Icons.delete_outline), onPressed: () => _remove(a)),
        ]),
        Text(
          [
            if (a.authors.isNotEmpty) a.authors.join('; '),
            if (a.year != null) '${a.year}',
            if (a.journal != null) a.journal!,
            'cited ${a.citedBy}',
            if (a.ajg != null) 'AJG ${a.ajg}',
            if (a.vhb != null) 'VHB ${a.vhb}',
          ].join(' · '),
          style: t.bodySmall,
        ),
        const SizedBox(height: 4),
        Wrap(spacing: 6, children: [
          Chip(
            visualDensity: VisualDensity.compact,
            avatar: Icon(
                switch (a.status) {
                  SavedStatus.pdf => Icons.picture_as_pdf,
                  SavedStatus.awaitingPdf => Icons.hourglass_top,
                  SavedStatus.shortlisted => Icons.bookmark,
                },
                size: 16),
            label: Text(switch (a.status) {
              SavedStatus.pdf when hasPdf => 'PDF on this device',
              SavedStatus.awaitingPdf => 'Waiting for the PDF',
              _ => 'Shortlisted',
            }),
          ),
          if (a.mendeleyId != null)
            Chip(
                visualDensity: VisualDensity.compact,
                avatar: const Icon(Icons.check, size: 16),
                label: Text(a.pdfInMendeley ? 'In Mendeley with PDF' : 'In Mendeley')),
        ]),
        if (a.notes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(a.notes, style: t.bodyMedium?.copyWith(fontStyle: FontStyle.italic)),
          ),
        const SizedBox(height: 6),
        Builder(
          builder: (tileContext) => Wrap(spacing: 8, runSpacing: 6, children: [
            if (hasPdf) ...[
              FilledButton.icon(
                  style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => _read(a),
                  icon: const Icon(Icons.menu_book, size: 18),
                  label: const Text('Read')),
              ListenableBuilder(
                listenable: app.speaker,
                builder: (_, _) {
                  final on = app.speaker.isPlaying('saved:${a.eid}', ListenWhat.article);
                  return btn(on ? 'Stop' : 'Listen', on ? Icons.stop : Icons.headphones, () => _listen(a));
                },
              ),
              btn('GoodNotes / Share…', Icons.ios_share, () => _share(a, tileContext)),
            ] else ...[
              if (a.status != SavedStatus.awaitingPdf)
                FilledButton.icon(
                    style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: busy ? null : () => _getPdf(a),
                    icon: const Icon(Icons.download, size: 18),
                    label: const Text('Get PDF')),
              if (a.status == SavedStatus.awaitingPdf) ...[
                if (link != null)
                  canGetPdfInApp
                      ? btn('Get PDF from library', Icons.local_library_outlined,
                          () => _run(a.eid, () => _fromLibrary(a, link)))
                      : btn('Library', Icons.local_library_outlined,
                          () => launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication)),
                btn('Stop waiting', Icons.close, () => app.cancelWaiting(a)),
              ],
              btn('Attach PDF…', Icons.upload_file, () => _attach(a)),
            ],
            if (a.mendeleyId == null || (hasPdf && !a.pdfInMendeley))
              btn(a.mendeleyId == null ? 'Add to Mendeley' : 'PDF to Mendeley', Icons.add, () => _toMendeley(a)),
            btn('Notes', Icons.edit_note, () => _notes(a)),
            if (a.doi != null)
              btn('DOI', Icons.open_in_new,
                  () => launchUrl(Uri.parse('https://doi.org/${a.doi}'), mode: LaunchMode.externalApplication)),
          ]),
        ),
      ]),
    );
  }
}

/// The reader takes a Mendeley paper; a saved article is shown with the same fields.
Paper _asPaper(SavedArticle a) => Paper({
      'id': 'saved:${a.eid}',
      'title': a.title,
      'year': a.year,
      'source': a.journal,
      'identifiers': {'doi': ?a.doi},
      'authors': [for (final n in a.authors) {'last_name': n}],
    }, const []);
