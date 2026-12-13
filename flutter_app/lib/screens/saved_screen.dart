import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/mendeley_errors.dart';
import '../api/open_access.dart';
import '../app_state.dart';
import '../theme.dart';
import '../data/library_db.dart';
import '../data/research_db.dart';
import '../services/pdf_inbox.dart';
import '../services/article.dart';
import '../services/speaker.dart';
import 'article_tile.dart';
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
        final link = libraryLink(app.libraryLinkTemplate, a.doi, title: a.title);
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
        builder: (_) => ReaderScreen(speaker: app.speaker, paper: _asPaper(a), path: a.pdfPath!, app: app),
      ));

  Future<void> _listen(SavedArticle a) async {
    if (app.speaker.isPlaying('saved:${a.eid}', ListenWhat.article)) return app.speaker.stop();
    final article = await readArticle(a.pdfPath!);
    if (article.text.length < 200) {
      _snack('This PDF has no readable text (it may be a scan).');
      return;
    }
    await app.speaker.play(
        id: 'saved:${a.eid}', title: a.title, what: ListenWhat.article, text: article.text, chapters: article.chapters, paragraphs: article.paragraphs);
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
              decoration: const InputDecoration()),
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
              title: const Text('Saved'),
              toolbarHeight: 64,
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
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.bookmark_border_rounded, size: 44, color: Theme.of(context).colorScheme.outlineVariant),
                        const SizedBox(height: 12),
                        Text('Nothing saved yet', style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 6),
                        Text('Save articles from Search with the bookmark; get their PDFs here.',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                      ]),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) => _tile(items[i]),
                  ),
          );
        },
      );

  Widget _tile(SavedArticle a) {
    final t = Theme.of(context).textTheme;
    final busy = _busy.contains(a.eid);
    final hasPdf = a.hasPdf;
    final link = libraryLink(app.libraryLinkTemplate, a.doi, title: a.title);
    Widget btn(String label, IconData icon, VoidCallback? onPressed) => OutlinedButton.icon(
          onPressed: busy ? null : onPressed,
          icon: Icon(icon, size: 18),
          label: Text(label),
        );
    final sc = Theme.of(context).colorScheme;
    final (statusIcon, statusText) = switch (a.status) {
      SavedStatus.pdf when hasPdf => (Icons.description_rounded, 'PDF on this device'),
      SavedStatus.awaitingPdf => (Icons.hourglass_top_rounded, 'Waiting for the PDF'),
      _ => (Icons.bookmark_rounded, 'Shortlisted'),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.title, style: t.titleSmall?.copyWith(fontSize: 15, height: 1.3, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(
                  [
                    if (a.authors.isNotEmpty) a.authors.length > 2 ? '${a.authors.first} et al.' : a.authors.join(', '),
                    if (a.year != null) '${a.year}',
                    'cited ${a.citedBy}',
                  ].join(' · '),
                  style: t.bodySmall?.copyWith(color: sc.onSurfaceVariant),
                ),
                if (a.abstract != null) AbstractText(a.abstract!),
              ]),
            ),
            if (busy)
              const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
            Builder(
              builder: (menuContext) => PopupMenuButton<String>(
                tooltip: 'More',
                icon: const Icon(Icons.more_horiz_rounded),
                onSelected: (v) => switch (v) {
                  'notes' => _notes(a),
                  'share' => _share(a, menuContext),
                  'attach' => _attach(a),
                  'doi' => launchUrl(Uri.parse('https://doi.org/${a.doi}'), mode: LaunchMode.externalApplication),
                  'wait' => app.cancelWaiting(a),
                  'remove' => _remove(a),
                  _ => null,
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'notes', child: ListTile(leading: Icon(Icons.edit_note_rounded), title: Text('Notes'))),
                  if (hasPdf)
                    const PopupMenuItem(
                        value: 'share', child: ListTile(leading: Icon(Icons.ios_share_rounded), title: Text('GoodNotes / Share…'))),
                  if (!hasPdf)
                    const PopupMenuItem(
                        value: 'attach', child: ListTile(leading: Icon(Icons.upload_file_rounded), title: Text('Attach PDF…'))),
                  if (a.doi != null)
                    const PopupMenuItem(
                        value: 'doi', child: ListTile(leading: Icon(Icons.open_in_new_rounded), title: Text('Publisher page'))),
                  if (a.status == SavedStatus.awaitingPdf)
                    const PopupMenuItem(value: 'wait', child: ListTile(leading: Icon(Icons.close_rounded), title: Text('Stop waiting'))),
                  const PopupMenuItem(
                      value: 'remove', child: ListTile(leading: Icon(Icons.delete_outline_rounded), title: Text('Remove'))),
                ],
              ),
            ),
          ]),
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (a.ajg != null) RatingBadge('AJG ${a.ajg}', top: isTopRating(ajg: a.ajg)),
            if (a.vhb != null) RatingBadge('VHB ${a.vhb}', top: isTopRating(vhb: a.vhb)),
            if (a.journal != null)
              Text(a.journal!, style: t.bodySmall?.copyWith(color: sc.onSurfaceVariant, fontStyle: FontStyle.italic)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Icon(statusIcon, size: 16, color: a.status == SavedStatus.awaitingPdf ? Brand.gold : sc.primary),
            const SizedBox(width: 6),
            Text(statusText, style: t.labelMedium?.copyWith(color: sc.onSurfaceVariant)),
            if (a.mendeleyId != null) ...[
              const SizedBox(width: 14),
              Icon(Icons.check_circle_rounded, size: 16, color: sc.primary),
              const SizedBox(width: 6),
              Text(a.pdfInMendeley ? 'In Mendeley with PDF' : 'In Mendeley',
                  style: t.labelMedium?.copyWith(color: sc.onSurfaceVariant)),
            ],
          ]),
          if (a.notes.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 10, right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: sc.surfaceContainerLow,
                borderRadius: BorderRadius.circular(8),
                border: Border(left: BorderSide(color: sc.primary, width: 3)),
              ),
              child: Text(a.notes, style: t.bodyMedium),
            ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (hasPdf) ...[
              FilledButton.icon(
                  onPressed: () => _read(a),
                  icon: const Icon(Icons.chrome_reader_mode_outlined, size: 18),
                  label: const Text('Read')),
              ListenableBuilder(
                listenable: app.speaker,
                builder: (_, _) {
                  final on = app.speaker.isPlaying('saved:${a.eid}', ListenWhat.article);
                  return btn(on ? 'Stop' : 'Listen', on ? Icons.stop_rounded : Icons.headphones_rounded, () => _listen(a));
                },
              ),
            ] else if (a.status != SavedStatus.awaitingPdf)
              FilledButton.icon(
                  onPressed: busy ? null : () => _getPdf(a),
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('Get PDF'))
            else if (link != null)
              FilledButton.icon(
                  onPressed: busy
                      ? null
                      : canGetPdfInApp
                          ? () => _run(a.eid, () => _fromLibrary(a, link))
                          : () => launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication),
                  icon: const Icon(Icons.local_library_outlined, size: 18),
                  label: const Text('Get PDF from library')),
            if (a.mendeleyId == null || (hasPdf && !a.pdfInMendeley))
              btn(a.mendeleyId == null ? 'Add to Mendeley' : 'PDF to Mendeley', Icons.add_rounded, () => _toMendeley(a)),
          ]),
        ]),
      ),
    );
  }
}

/// The reader takes a Mendeley paper; a saved article is shown with the same fields.
Paper _asPaper(SavedArticle a) => Paper({
      'id': 'saved:${a.eid}',
      'title': a.title,
      'year': a.year,
      'source': a.journal,
      'abstract': ?a.abstract,
      'identifiers': {'doi': ?a.doi},
      'authors': [for (final n in a.authors) {'last_name': n}],
    }, const []);
