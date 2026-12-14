import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import '../app_state.dart';
import '../data/annotations.dart';
import '../services/ai_tasks.dart';
import 'ai_panel.dart';
import '../data/library_db.dart';
import '../data/pdf_positions.dart';
import '../services/article.dart';
import '../services/highlight_text.dart';
import '../services/speaker.dart';
import 'sources_panel.dart';

/// Reads a PDF from the device, with "listen" in the top bar. While the paper is read aloud, the
/// sentence being read is marked in the PDF and the page follows it.
///
/// For a PDF of the Mendeley library ([app] and [file] given) it also shows and makes highlights and
/// notes: select text to highlight it, tap a highlight to change it, long-press a page for a note.
/// They are kept on the device at once and sent to Mendeley by the next sync.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({super.key, required this.speaker, required this.paper, required this.path, this.app, this.file});

  final Speaker speaker;
  final Paper paper;
  final String path;
  final AppState? app;
  final MendeleyFile? file;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  final _controller = PdfViewerController();
  bool _viewerReady = false;
  // The text is read from a copy of its own: the viewer loads pages bit by bit, and a page it has
  // not loaded yet has no text.
  late final Future<PdfDocument> _textDoc = PdfDocument.openFile(widget.path);
  final _pages = <int, PageWords>{};
  String? _shown; // the sentence the marks belong to
  var _marks = <int, List<PdfRect>>{}; // page number → lines of the sentence
  var _word = <int, List<PdfRect>>{}; // page number → the word being spoken
  _Spot? _spot; // where the sentence being read is
  int _lastPage = 1;

  // highlights and notes of this PDF, by page; and where each page's visible area starts
  var _notes = <Annotation>[];
  final _origins = <int, PageOrigin>{};
  HighlightColor _colour = highlightColors.first;
  bool _hasSelection = false;

  // the sources panel beside the PDF (on a wide window; a narrow one opens it as a page of its own)
  late bool _sourcesOpen = _app?.prefs.getBool(_sourcesPref) ?? false;
  static const _sourcesPref = 'reader_sources_open';
  static const _sourcesWidth = 430.0;
  static const _wideEnough = 980.0;

  Speaker get _speaker => widget.speaker;
  AppState? get _app => widget.app;
  bool get _annotating => widget.app != null && widget.file != null;

  bool get _following =>
      _speaker.paperId == widget.paper.id && _speaker.what != ListenWhat.abstract && _speaker.state != ListenState.idle;

  bool get _hasHighlights => _notes.any((a) => a.type == AnnotationType.highlight);

  @override
  void initState() {
    super.initState();
    _speaker.addListener(_onSpeaker);
    _speaker.wordOffset.addListener(_onWord);
    _app?.addListener(_onLibrary);
    _loadNotes();
    _speaker.warmUp(); // the natural voice loads while the PDF opens
    _textDoc.then((doc) {
      for (final page in doc.pages) {
        _origins[page.pageNumber] = pageOrigin(page);
      }
      if (_controller.isReady) _controller.invalidate();
    }).ignore();
  }

  @override
  void dispose() {
    _speaker.removeListener(_onSpeaker);
    _speaker.wordOffset.removeListener(_onWord);
    _app?.removeListener(_onLibrary);
    _textDoc.then((d) => d.dispose()).ignore();
    super.dispose();
  }

  void _onLibrary() => _loadNotes();

  void _loadNotes() {
    if (!_annotating) return;
    final hash = widget.file!.filehash;
    final notes = [
      for (final a in _app!.annotations(widget.paper.id))
        if (a.type != AnnotationType.note && (a.filehash == null || hash == null || a.filehash == hash)) a,
    ];
    if (mounted) setState(() => _notes = notes);
    if (_controller.isReady) _controller.invalidate();
  }

  PageOrigin _origin(int page) => _origins[page] ?? PageOrigin.zero;

  // --- reading aloud ---

  Future<void> _listenHighlights() async {
    final article = await highlightsArticle(widget.path, _notes);
    if (article.text.isEmpty) {
      _snack('The highlights have no readable text (the PDF may be a scan).');
      return;
    }
    await _speaker.play(
        id: widget.paper.id,
        title: widget.paper.title,
        what: ListenWhat.highlights,
        text: article.text,
        chapters: article.chapters, paragraphs: article.paragraphs);
  }

  Future<void> _listen() async {
    final article = await readArticle(widget.path);
    if (article.text.length < 200) {
      _snack('This PDF has no readable text (it may be a scan).');
      return;
    }
    await _speaker.play(
        id: widget.paper.id,
        title: widget.paper.title,
        what: ListenWhat.article,
        text: article.text,
        chapters: article.chapters, paragraphs: article.paragraphs);
  }

  /// "Read aloud" (just the selected text) and "Read from here" (the article from the selection on).
  List<Widget> _readButtons(PdfTextSelectionDelegate selection, {bool compact = false, VoidCallback? before}) => [
        IconButton(
          tooltip: 'Read the selection aloud',
          visualDensity: compact ? VisualDensity.compact : null,
          icon: const Icon(Icons.record_voice_over_outlined, size: 20),
          onPressed: () {
            before?.call();
            _readSelection(selection, onward: false);
          },
        ),
        IconButton(
          tooltip: 'Read aloud from here',
          visualDensity: compact ? VisualDensity.compact : null,
          icon: const Icon(Icons.play_circle_outline, size: 22),
          onPressed: () {
            before?.call();
            _readSelection(selection, onward: true);
          },
        ),
      ];

  Future<void> _readSelection(PdfTextSelectionDelegate selection, {required bool onward}) async {
    final text = (await selection.getSelectedText()).trim();
    await selection.clearTextSelection();
    if (text.isEmpty) return;
    if (onward) {
      final article = await readArticle(widget.path);
      final at = Speaker.pieceContaining(Speaker.piecesOf(article.text, article.chapters, article.paragraphs).$1, text);
      if (at >= 0) {
        await _speaker.play(
            id: widget.paper.id,
            title: widget.paper.title,
            what: ListenWhat.article,
            text: article.text,
            chapters: article.chapters, paragraphs: article.paragraphs,
            startAt: at);
        return;
      }
      _snack('This passage is not in the text read aloud (a table, a caption or the references), '
          'so only the selection is read.');
    }
    await _speaker.play(
        id: widget.paper.id, title: widget.paper.title, what: ListenWhat.selection, text: text, startAt: 0);
  }

  void _snack(String msg) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _onSpeaker() {
    final text = _following ? _speaker.currentText : null;
    if (text == _shown) return;
    _shown = text;
    _mark(text);
  }

  /// Finds [text] in the PDF, marks it and brings it into view.
  Future<void> _mark(String? text) async {
    if (text == null || !_viewerReady) {
      _show({});
      return;
    }
    final doc = await _textDoc;
    final pages = doc.pages.length;
    // from the page of the last sentence onwards: usually it is there or on the next page
    for (var k = 0; k < pages; k++) {
      final n = (_lastPage - 1 + k) % pages + 1;
      final page = await _page(doc, n);
      final next = n < pages ? await _page(doc, n + 1) : null;
      if (_shown != text) return; // the voice moved on
      final at = locateSentence(text, page, next);
      if (at == null) continue;
      final marks = at.lines(page, next);
      _lastPage = n;
      _spot = _Spot(text, n, page, next, at);
      _show({n: marks.$1, if (marks.$2.isNotEmpty) n + 1: marks.$2});
      _onWord();
      final first = marks.$1.firstOrNull;
      if (first != null && mounted) {
        await _controller.ensureVisible(_controller.calcRectForRectInsidePage(pageNumber: n, rect: first),
            margin: 120);
      }
      return;
    }
    _show({});
  }

  /// Marks the word the voice is at, inside the sentence found by [_mark].
  void _onWord() {
    final spot = _spot;
    if (spot == null || spot.text != _shown || !_following) {
      if (_word.isEmpty) return;
      _word = {};
    } else {
      _word = spot.word(_speaker.wordOffset.value);
    }
    if (_controller.isReady) _controller.invalidate();
  }

  void _show(Map<int, List<PdfRect>> marks) {
    _marks = marks;
    if (marks.isEmpty) {
      _spot = null;
      _word = {};
    }
    if (_controller.isReady) _controller.invalidate();
  }

  Future<PageWords> _page(PdfDocument doc, int n) async {
    final cached = _pages[n];
    if (cached != null) return cached;
    final t = await doc.pages[n - 1].loadText();
    return _pages[n] = PageWords(t?.fullText ?? '', t?.charRects ?? const []);
  }

  // --- drawing ---

  void _paint(Canvas canvas, Rect pageRect, PdfPage page) {
    final origin = _origin(page.pageNumber);
    for (final a in _notes) {
      for (final b in a.boxes) {
        if (b.page != page.pageNumber) continue;
        final (l, t, r, bt) = origin.fromMendeley(b);
        if (a.type == AnnotationType.highlight) {
          final rect = PdfRect(l, t, r < l ? l : r, bt > t ? t : bt).toRectInDocument(page: page, pageRect: pageRect);
          canvas.drawRect(rect, Paint()
            ..color = a.color.withValues(alpha: 0.5)
            ..blendMode = BlendMode.multiply);
        } else if (a.type == AnnotationType.pageNote) {
          _paintPin(canvas, PdfPoint(_pinX(page.width, l), t).toOffsetInDocument(page: page, pageRect: pageRect),
              pageRect.height / page.height);
        }
      }
    }
    // the sentence faintly, the word being spoken clearly
    final lines = _marks[page.pageNumber];
    if (lines == null) return;
    final faint = Paint()..color = Colors.amber.withValues(alpha: 0.12);
    for (final r in lines) {
      canvas.drawRect(r.toRectInDocument(page: page, pageRect: pageRect).inflate(1.5), faint);
    }
    final word = Paint()..color = Colors.amber.withValues(alpha: 0.55);
    for (final r in _word[page.pageNumber] ?? const <PdfRect>[]) {
      final rect = r.toRectInDocument(page: page, pageRect: pageRect).inflate(2);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)), word);
    }
  }

  /// Notes are shown in the page margin beside their line, not over the text: in the left margin
  /// when the note sits in the left half of the page, else in the right one. The note keeps its
  /// place in Mendeley; only where it is drawn changes.
  static double _pinX(double pageWidth, double x) => x < pageWidth / 2 ? noteMargin : pageWidth - noteMargin;

  /// A note: a small yellow sheet centred on its point.
  void _paintPin(Canvas canvas, Offset at, double scale) {
    final size = (noteSize * scale).clamp(14.0, 40.0);
    final rect = Rect.fromCenter(center: at, width: size, height: size);
    final r = RRect.fromRectAndRadius(rect, Radius.circular(size / 6));
    canvas.drawRRect(r.shift(const Offset(1, 1.5)), Paint()..color = Colors.black26);
    canvas.drawRRect(r, Paint()..color = const Color(0xFFFFE066));
    canvas.drawRRect(r, Paint()
      ..color = const Color(0xFFB38F00)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1);
    final line = Paint()
      ..color = const Color(0xFF8A6D00)
      ..strokeWidth = size / 14;
    for (var i = 1; i <= 3; i++) {
      final y = rect.top + rect.height * i / 4.2 + size * 0.05;
      canvas.drawLine(Offset(rect.left + size * 0.22, y), Offset(rect.right - size * 0.22, y), line);
    }
  }

  // --- making and changing highlights and notes ---

  Future<void> _highlightSelection(PdfTextSelectionDelegate selection, HighlightColor colour) async {
    final ranges = await selection.getSelectedTextRanges();
    final boxes = <AnnotationBox>[];
    for (final range in ranges) {
      final origin = _origin(range.pageNumber);
      for (final r in mergeLines(range.pageText.charRects.sublist(range.start, range.end))) {
        boxes.add(origin.toMendeley(range.pageNumber, r.left, r.top, r.right, r.bottom));
      }
    }
    await selection.clearTextSelection();
    if (boxes.isEmpty) return;
    _colour = colour;
    _app!.addAnnotation({
      'type': 'highlight',
      'document_id': widget.paper.id,
      'filehash': widget.file!.filehash,
      'color': colour.toJson(),
      'positions': [for (final b in boxes) b.toJson()],
    });
  }

  /// Highlights the passages the AI chose, in the AI's own colour (the kind and the reason are kept in
  /// the AI results, not on the highlight). Returns how many were found in the PDF; one already highlighted is not added again.
  Future<int> _highlightPassages(List<AiPassage> passages) async {
    final doc = await _textDoc;
    final pages = doc.pages.length;
    var found = 0;
    for (final passage in passages) {
      for (var n = 1; n <= pages; n++) {
        final page = await _page(doc, n);
        final next = n < pages ? await _page(doc, n + 1) : null;
        final at = locateSentence(passage.quote, page, next);
        if (at == null) continue;
        final (here, there) = at.lines(page, next);
        final boxes = [
          for (final r in here) _origin(n).toMendeley(n, r.left, r.top, r.right, r.bottom),
          for (final r in there) _origin(n + 1).toMendeley(n + 1, r.left, r.top, r.right, r.bottom),
        ];
        if (boxes.isEmpty) break;
        found++;
        final already = _notes.where((a) =>
            a.type == AnnotationType.highlight && a.boxes.isNotEmpty && boxes.contains(a.boxes.first));
        // made by an earlier version in another colour: it gets the AI's colour now
        for (final a in already) {
          if (!isAiColour(a.color)) _app!.updateAnnotation(a.id, {'color': aiHighlightColor.toJson()});
        }
        if (already.isEmpty) {
          _app!.addAnnotation({
            'type': 'highlight',
            'document_id': widget.paper.id,
            'filehash': widget.file!.filehash,
            'color': passage.kind.colour.toJson(),
            // no text: Mendeley makes a highlight with text a note; the reason stays in the AI results
            'positions': [for (final b in boxes) b.toJson()],
          });
        }
        break;
      }
    }
    return found;
  }

  Future<void> _addNote(int page, PdfPoint at) async {
    final text = await _editNote(context, title: 'New note');
    if (text == null || text.trim().isEmpty) return;
    final box = _origin(page).toMendeley(page, at.x, at.y, at.x, at.y);
    _app!.addAnnotation({
      'type': 'sticky_note',
      'document_id': widget.paper.id,
      'filehash': widget.file!.filehash,
      'text': text.trim(),
      'positions': [box.toJson()],
    });
  }

  /// The highlight or note at a point of a page, if any (the note's pin first).
  Annotation? _hit(int page, PdfPoint at, double tolerance) {
    final m = _origin(page).toMendeley(page, at.x, at.y, at.x, at.y);
    final width = _controller.isReady ? _controller.document.pages[page - 1].width : null;
    for (final a in _notes.reversed.where((a) => a.type == AnnotationType.pageNote)) {
      for (final b in a.boxes) {
        if (b.page != page) continue;
        final (l, t, _, _) = _origin(page).fromMendeley(b);
        final x = width == null ? l : _pinX(width, l);
        if ((x - at.x).abs() <= tolerance && (t - at.y).abs() <= tolerance) return a;
      }
    }
    for (final a in _notes.reversed.where((a) => a.type == AnnotationType.highlight)) {
      for (final b in a.boxes) {
        final top = b.top > b.bottom ? b.top : b.bottom, bottom = b.top > b.bottom ? b.bottom : b.top;
        if (b.page == page && m.left >= b.left - 1 && m.left <= b.right + 1 && m.top <= top + 1 && m.top >= bottom - 1) {
          return a;
        }
      }
    }
    return null;
  }

  bool _onTap(BuildContext context, PdfViewerController controller, PdfViewerGeneralTapHandlerDetails details) {
    if (!_annotating) return false;
    if (details.tapOn == PdfViewerPart.selectedText) return false;
    final hit = controller.getPdfPageHitTestResult(details.documentPosition, useDocumentLayoutCoordinates: true);
    if (hit == null) return false;
    final n = hit.page.pageNumber;
    switch (details.type) {
      case PdfViewerGeneralTapType.tap:
        final a = _hit(n, hit.offset, noteSize * 0.7);
        if (a == null) return false;
        _openAnnotation(a);
        return true;
      case PdfViewerGeneralTapType.longPress:
      case PdfViewerGeneralTapType.secondaryTap:
        if (details.tapOn == PdfViewerPart.nonSelectedText && details.type == PdfViewerGeneralTapType.longPress) {
          return false; // a long press on words selects them
        }
        final a = _hit(n, hit.offset, noteSize * 0.7);
        if (a != null) {
          _openAnnotation(a);
        } else {
          _addNote(n, hit.offset);
        }
        return true;
      case PdfViewerGeneralTapType.doubleTap:
        return false;
    }
  }

  Future<void> _openAnnotation(Annotation a) async {
    if (a.type == AnnotationType.pageNote) {
      final text = await _editNote(context, title: 'Note', initial: a.text, onDelete: () => _app!.deleteAnnotation(a.id));
      if (text != null && text.trim() != a.text) {
        text.trim().isEmpty ? _app!.deleteAnnotation(a.id) : _app!.updateAnnotation(a.id, {'text': text.trim()});
      }
      return;
    }
    final quote = await _quote(a);
    if (!mounted) return;
    final ai = aiPassageFor(_app!.aiResults.of(widget.paper.id), quote);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (quote.isNotEmpty)
              Text('“$quote”', maxLines: 4, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium),
            if (isAiColour(a.color))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  Icon(Icons.auto_awesome, size: 16, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 6),
                  Text(ai == null ? 'AI highlight' : 'AI highlight · ${ai.kind.label}',
                      style: Theme.of(context).textTheme.labelMedium),
                ]),
              ),
            if (a.text.isNotEmpty || ai != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(a.text.isNotEmpty ? a.text : ai!.why, style: Theme.of(context).textTheme.bodySmall),
              ),
            if (isAiColour(a.color))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Pick a colour below to make it your own highlight.',
                    style: Theme.of(context).textTheme.bodySmall),
              ),
            const SizedBox(height: 12),
            Row(children: [
              for (final c in highlightColors)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: _ColourDot(
                    colour: c,
                    selected: c.color.toARGB32() == a.color.toARGB32(),
                    onTap: () {
                      Navigator.pop(context);
                      _colour = c;
                      _app!.updateAnnotation(a.id, {'color': c.toJson()});
                    },
                  ),
                ),
            ]),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              TextButton.icon(
                icon: const Icon(Icons.sticky_note_2_outlined),
                label: const Text('Add note'),
                onPressed: () {
                  Navigator.pop(context);
                  final b = a.boxes.first;
                  final (l, t, _, _) = _origin(b.page).fromMendeley(b);
                  _addNote(b.page, PdfPoint(l, t));
                },
              ),
              if (quote.isNotEmpty)
                TextButton.icon(
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy text'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: quote));
                    Navigator.pop(context);
                  },
                ),
              TextButton.icon(
                icon: const Icon(Icons.delete_outline),
                label: const Text('Remove highlight'),
                onPressed: () {
                  Navigator.pop(context);
                  _app!.deleteAnnotation(a.id);
                },
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  /// Deletes every highlight of this PDF after asking; notes stay. True when they were deleted.
  Future<bool> _removeAllHighlights() async {
    final all = [for (final a in _notes) if (a.type == AnnotationType.highlight) a];
    if (all.isEmpty) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove all highlights?'),
        content: Text('All ${all.length} highlight${all.length == 1 ? '' : 's'} of this PDF are deleted, '
            'here and in Mendeley. Your notes stay. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove all'),
          ),
        ],
      ),
    );
    if (ok != true) return false;
    for (final a in all) {
      _app!.deleteAnnotation(a.id);
    }
    _snack('${all.length} highlight${all.length == 1 ? '' : 's'} removed.');
    return true;
  }

  /// Notes the AI highlighting made before it kept its reasons out of Mendeley (Mendeley had made
  /// those highlights notes): their text starts with "AI · ".
  /// ...and the highlights in the AI's colour.
  List<Annotation> get _aiNotes => [
        for (final a in _notes)
          if (a.type == AnnotationType.pageNote && a.text.startsWith('AI · ') ||
              a.type == AnnotationType.highlight && isAiColour(a.color))
            a
      ];

  /// Deletes the AI's notes after asking; the person's own notes and all highlights stay.
  Future<bool> _removeAiNotes() async {
    final all = _aiNotes;
    if (all.isEmpty) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove the AI marks?'),
        content: Text('The ${all.length} violet AI highlight${all.length == 1 ? '' : 's'} and AI note'
            '${all.length == 1 ? '' : 's'} ${all.length == 1 ? 'is' : 'are'} deleted, here and in Mendeley. '
            'Your own highlights and notes stay. This cannot be undone; the AI panel can highlight the passages again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return false;
    for (final a in all) {
      _app!.deleteAnnotation(a.id);
    }
    _snack('${all.length} AI mark${all.length == 1 ? '' : 's'} removed.');
    return true;
  }

  /// The words under a highlight (Mendeley keeps no text with it).
  Future<String> _quote(Annotation a) async => highlightQuote(await _textDoc, a);

  Future<void> _showList() async {
    final items = inReadingOrder(_notes);
    final quotes = {for (final a in items) if (a.type == AnnotationType.highlight) a.id: await _quote(a)};
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true, // never under the status bar
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (context, scroll) => items.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No highlights or notes yet.\n\nSelect text to highlight it. '
                    'Long-press or right-click an empty spot of a page to add a note.'),
              )
            : ListView(controller: scroll, children: [
                Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 12, 4),
                    // wraps on narrow phones when both buttons show
                    child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                      Text(() {
                        final h = items.where((a) => a.type == AnnotationType.highlight).length;
                        final m = items.length - h;
                        return '$h highlight${h == 1 ? '' : 's'}${m > 0 ? ' · $m note${m == 1 ? '' : 's'}' : ''}';
                      }(),
                          style: Theme.of(context).textTheme.titleSmall),
                      if (_aiNotes.isNotEmpty)
                        TextButton.icon(
                          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                          icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                          label: Text('Remove AI marks (${_aiNotes.length})'),
                          onPressed: () async {
                            if (await _removeAiNotes() && context.mounted) Navigator.pop(context);
                          },
                        ),
                      if (items.any((a) => a.type == AnnotationType.highlight))
                        TextButton.icon(
                          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                          icon: const Icon(Icons.layers_clear_outlined, size: 18),
                          label: const Text('Remove all highlights'),
                          onPressed: () async {
                            if (await _removeAllHighlights() && context.mounted) Navigator.pop(context);
                          },
                        ),
                    ]),
                  ),
                for (final a in items)
                  ListTile(
                    leading: a.type == AnnotationType.highlight
                        ? Container(width: 14, height: 36, color: a.color)
                        : const Icon(Icons.sticky_note_2, color: Color(0xFFE0B000)),
                    title: Text(a.type == AnnotationType.highlight ? (quotes[a.id] ?? '') : a.text,
                        maxLines: 3, overflow: TextOverflow.ellipsis),
                    subtitle: Text('Page ${a.page}${a.isLocal ? ' · not synced yet' : ''}'),
                    onTap: () {
                      Navigator.pop(context);
                      _goTo(a);
                    },
                  ),
              ]),
      ),
    );
  }

  Future<void> _goTo(Annotation a) async {
    final b = a.boxes.firstOrNull;
    if (b == null) return;
    final (l, t, r, bt) = _origin(b.page).fromMendeley(b);
    final rect = PdfRect(l, t, r < l ? l : r, bt > t ? t : bt);
    await _controller.ensureVisible(_controller.calcRectForRectInsidePage(pageNumber: b.page, rect: rect), margin: 120);
  }

  Widget? _contextMenu(BuildContext context, PdfViewerContextMenuBuilderParams params) {
    if (params.contextMenuFor != PdfViewerPart.selectedText) return null;
    final delegate = params.textSelectionDelegate;
    return Positioned(
      left: params.anchorA.dx,
      top: params.anchorA.dy,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -1.25),
        child: Material(
          elevation: 6,
          borderRadius: BorderRadius.circular(24),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (_annotating) ...[
                for (final c in highlightColors)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: _ColourDot(
                      colour: c,
                      selected: c == _colour,
                      onTap: () {
                        params.dismissContextMenu();
                        _highlightSelection(delegate, c);
                      },
                    ),
                  ),
                const SizedBox(width: 4),
              ],
              ..._readButtons(delegate, compact: true, before: params.dismissContextMenu),
              IconButton(
                tooltip: 'Copy',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.copy, size: 20),
                onPressed: () {
                  params.dismissContextMenu();
                  delegate.copyTextSelection();
                },
              ),
            ]),
          ),
        ),
      ),
    );
  }

  SourcePaper get _sourcePaper => (title: widget.paper.title, doi: widget.paper.doi);

  void _toggleSources() {
    final app = _app;
    if (app == null) return;
    if (MediaQuery.sizeOf(context).width < _wideEnough) {
      Navigator.of(context).push(MaterialPageRoute(
        builder: (context) => Scaffold(
          body: SafeArea(
            child: SourcesPanel(app: app, paper: _sourcePaper, onClose: () => Navigator.of(context).pop()),
          ),
        ),
      ));
      return;
    }
    setState(() => _sourcesOpen = !_sourcesOpen);
    app.prefs.setBool(_sourcesPref, _sourcesOpen);
  }

  @override
  Widget build(BuildContext context) {
    final app = _app;
    final side = app != null && _sourcesOpen && MediaQuery.sizeOf(context).width >= _wideEnough;
    final reader = Stack(children: [
      Positioned.fill(child: _viewer()),
      // with a mouse pdfrx shows its menu only on a right click: the colours show here as soon as
      // text is selected
      if (_hasSelection)
        Positioned(
          left: 0,
          right: 0,
          bottom: 24,
          child: Center(child: _selectionBar()),
        ),
    ]);
    return Scaffold(
        appBar: AppBar(
          title: Text(widget.paper.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            if (app != null)
              IconButton(
                tooltip: side ? 'Hide the sources' : 'Sources: references and citing papers',
                isSelected: side,
                icon: const Icon(Icons.account_tree_outlined),
                selectedIcon: const Icon(Icons.account_tree),
                onPressed: _toggleSources,
              ),
            if (app != null)
              IconButton(
                tooltip: 'AI: highlights, screening, extraction, summary',
                icon: const Icon(Icons.auto_awesome_outlined),
                onPressed: () => showAiPanel(
                  context,
                  AiPanel(
                    app: app,
                    paperId: widget.paper.id,
                    title: widget.paper.title,
                    pdfPath: widget.path,
                    onHighlight: _annotating ? _highlightPassages : null,
                    canNote: _annotating,
                  ),
                ),
              ),
            if (_annotating)
              IconButton(
                tooltip: 'Highlights and notes',
                icon: Badge(
                  isLabelVisible: _notes.isNotEmpty,
                  label: Text('${_notes.length}'),
                  child: const Icon(Icons.format_list_bulleted),
                ),
                onPressed: _showList,
              ),
            ListenableBuilder(
              listenable: _speaker,
              builder: (context, _) {
                final active = _speaker.isPlaying(widget.paper.id, ListenWhat.article) ||
                    _speaker.isPlaying(widget.paper.id, ListenWhat.highlights) ||
                    _speaker.isPlaying(widget.paper.id, ListenWhat.selection);
                if (active) {
                  return IconButton(
                      tooltip: 'Stop reading aloud', icon: const Icon(Icons.stop_circle_outlined), onPressed: _speaker.stop);
                }
                if (!_hasHighlights) {
                  return IconButton(tooltip: 'Read aloud', icon: const Icon(Icons.headphones), onPressed: _listen);
                }
                return PopupMenuButton<ListenWhat>(
                  tooltip: 'Read aloud',
                  icon: const Icon(Icons.headphones),
                  onSelected: (w) => w == ListenWhat.highlights ? _listenHighlights() : _listen(),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: ListenWhat.article, child: Text('Read the whole article')),
                    PopupMenuItem(value: ListenWhat.highlights, child: Text('Read only the highlights')),
                  ],
                );
              },
            ),
          ],
        ),
        body: side
            ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(child: reader),
                const VerticalDivider(width: 1),
                SizedBox(
                  width: _sourcesWidth,
                  child: SourcesPanel(app: app, paper: _sourcePaper, onClose: _toggleSources),
                ),
              ])
            : reader,
      );
  }

  Widget _selectionBar() => Material(
        elevation: 6,
        borderRadius: BorderRadius.circular(28),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (_annotating) ...[
              const Text('Highlight'),
              const SizedBox(width: 10),
              for (final c in highlightColors)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: _ColourDot(
                    colour: c,
                    selected: c == _colour,
                    onTap: () => _highlightSelection(_controller.textSelectionDelegate, c),
                  ),
                ),
              const SizedBox(width: 6),
            ],
            ..._readButtons(_controller.textSelectionDelegate),
            IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy, size: 20),
              onPressed: () async {
                await _controller.textSelectionDelegate.copyTextSelection();
                await _controller.textSelectionDelegate.clearTextSelection();
              },
            ),
          ]),
        ),
      );

  Widget _viewer() => PdfViewer.file(
          widget.path,
          controller: _controller,
          params: PdfViewerParams(
            pagePaintCallbacks: [_paint],
            onGeneralTap: _onTap,
            // A thumb on the right to drag through the document; shows the page.
            viewerOverlayBuilder: (context, size, handleLinkTap) => [
              PdfViewerScrollThumb(
                controller: _controller,
                orientation: ScrollbarOrientation.right,
                thumbSize: const Size(40, 32),
                margin: 4,
                thumbBuilder: (context, thumbSize, pageNumber, controller) {
                  final scheme = Theme.of(context).colorScheme;
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withAlpha(235),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: scheme.outlineVariant),
                      boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 3, offset: Offset(0, 1))],
                    ),
                    child: Center(
                      child: Text(
                        pageNumber?.toString() ?? '',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: scheme.onSurface),
                      ),
                    ),
                  );
                },
              ),
            ],
            buildContextMenu: _annotating ? _contextMenu : null,
            textSelectionParams: PdfTextSelectionParams(
              onTextSelectionChange: (sel) {
                if (sel.hasSelectedText != _hasSelection && mounted) setState(() => _hasSelection = sel.hasSelectedText);
              },
            ),
            onViewerReady: (_, _) {
              _viewerReady = true;
              _app?.markOpened(widget.paper.id); // opened: counts as read
              _shown = null;
              _onSpeaker(); // already reading this paper: mark where it is
            },
          ),
        );
}

/// Size of a note's pin, in PDF points.
const noteSize = 18.0;

/// How far from the page edge a note's pin is drawn, in PDF points.
const noteMargin = 20.0;

class _ColourDot extends StatelessWidget {
  const _ColourDot({required this.colour, required this.selected, required this.onTap});
  final HighlightColor colour;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: colour.name,
        child: InkResponse(
          onTap: onTap,
          radius: 20,
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: colour.color,
              shape: BoxShape.circle,
              border: Border.all(color: selected ? Colors.black87 : Colors.black26, width: selected ? 2.5 : 1),
            ),
          ),
        ),
      );
}

/// Asks for a note's text; null when cancelled.
Future<String?> _editNote(BuildContext context, {required String title, String initial = '', VoidCallback? onDelete}) {
  final text = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 420,
        child: TextField(controller: text, autofocus: true, minLines: 3, maxLines: 10,
            decoration: const InputDecoration(hintText: 'Your note')),
      ),
      actions: [
        if (onDelete != null)
          TextButton(
            onPressed: () {
              onDelete();
              Navigator.pop(context);
            },
            child: const Text('Delete'),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, text.text), child: const Text('Save')),
      ],
    ),
  ).whenComplete(text.dispose);
}

/// The text of a page with only letters and digits, lower case, to find a sentence in it whatever
/// the line breaks, hyphens and spaces; [map] leads back to the characters of the page.
class PageWords {
  factory PageWords(String text, List<PdfRect> rects) {
    final (norm, map) = normalizeWords(text);
    return PageWords._(norm, map, rects);
  }
  PageWords._(this.norm, this.map, this.rects);

  final String norm;
  final List<int> map;
  final List<PdfRect> rects;

  /// The characters from [from] to [to] in [norm] as one rectangle per line.
  List<PdfRect> lines(int from, int to) {
    final out = <PdfRect>[];
    for (var j = from; j < to && j < map.length; j++) {
      final k = map[j];
      if (k >= rects.length) continue;
      final r = rects[k];
      final last = out.lastOrNull;
      // same line: overlaps the last rectangle vertically and goes on to its right
      if (last != null && r.bottom < last.top && r.top > last.bottom && r.left >= last.left - 2) {
        out[out.length - 1] = last.merge(r);
      } else {
        out.add(r);
      }
    }
    return out;
  }
}

/// Where [sentence] is on [page] (and, when it goes on there, on [next]): its lines on each, or
/// null when it is not on [page]. A sentence that starts with a heading is found by its start.
(List<PdfRect>, List<PdfRect>)? findSentence(String sentence, PageWords page, PageWords? next) =>
    locateSentence(sentence, page, next)?.lines(page, next);

/// Where a sentence is: from [start] in the page's words for [length] letters, and the rest of it
/// from [nextAt] on the next page.
class SentenceAt {
  SentenceAt(this.start, this.length, this.nextAt, this.total);
  final int start, length, total;
  final int? nextAt;

  (List<PdfRect>, List<PdfRect>) lines(PageWords page, PageWords? next) => (
        page.lines(start, start + length),
        nextAt == null || next == null ? <PdfRect>[] : next.lines(nextAt!, nextAt! + total - length),
      );

  /// The letters [from] to [to] of the sentence (counted in its words' letters), by page offset:
  /// 0 for this page, 1 for the next.
  Map<int, List<PdfRect>> part(int from, int to, PageWords page, PageWords? next) {
    final out = <int, List<PdfRect>>{};
    if (from < length) out[0] = page.lines(start + from, start + (to < length ? to : length));
    if (to > length && nextAt != null && next != null) {
      final a = (from > length ? from : length) - length;
      out[1] = next.lines(nextAt! + a, nextAt! + to - length);
    }
    return out;
  }
}

/// Where [sentence] is on [page] (and, when it goes on there, on [next]), or null when it is not
/// on [page]. A sentence that starts with a heading is found by its start.
SentenceAt? locateSentence(String sentence, PageWords page, PageWords? next) {
  final target = normalizeWords(sentence).$1;
  if (target.length < 4) return null;
  var start = page.norm.indexOf(target);
  var length = target.length;
  if (start < 0) {
    // Not all of it here: the longest match of its start. Enough when it is long, or when it runs to
    // the end of the page text (then the rest is on the next page, after its running head).
    start = -1;
    length = 0;
    final head = target.substring(0, target.length.clamp(0, 12));
    if (head.length < 12) return null;
    for (var at = page.norm.indexOf(head); at >= 0; at = page.norm.indexOf(head, at + 1)) {
      var l = head.length;
      while (l < target.length && at + l < page.norm.length && page.norm.codeUnitAt(at + l) == target.codeUnitAt(l)) {
        l++;
      }
      if (l > length) (start, length) = (at, l);
    }
    if (start < 0 || (length < 40 && start + length < page.norm.length - 200)) return null;
  }
  int? nextAt;
  final tail = target.substring(length);
  if (tail.length > 8 && next != null) {
    final at = next.norm.indexOf(tail.substring(0, tail.length.clamp(0, 30)));
    if (at >= 0) nextAt = at;
  }
  return SentenceAt(start, length, nextAt, target.length);
}

/// The word of [text] at character [offset]: its start and end.
(int, int) wordAround(String text, int offset) {
  bool letter(int i) {
    final c = text.codeUnitAt(i);
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c > 191 && c != 0x2019);
  }

  if (text.isEmpty) return (0, 0);
  var i = offset.clamp(0, text.length - 1);
  while (i < text.length && !letter(i)) {
    i++; // on a space or a mark: the next word
  }
  if (i == text.length) return (text.length, text.length);
  var a = i, b = i;
  while (a > 0 && (letter(a - 1) || (text[a - 1] == '-' && a > 1 && letter(a - 2)))) {
    a--;
  }
  while (b < text.length && (letter(b) || (text[b] == '-' && b + 1 < text.length && letter(b + 1)))) {
    b++;
  }
  return (a, b);
}

(String, List<int>) normalizeWords(String s) {
  final norm = StringBuffer();
  final map = <int>[];
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    final keep = (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c > 191 && c != 0x2019);
    if (!keep) continue;
    norm.write(String.fromCharCode(c).toLowerCase());
    map.add(i);
  }
  return (norm.toString(), map);
}

/// The sentence being read and where it was found, to mark its words one by one.
class _Spot {
  _Spot(this.text, this.page, this.words, this.next, this.at);
  final String text;
  final int page;
  final PageWords words;
  final PageWords? next;
  final SentenceAt at;

  Map<int, List<PdfRect>> word(int offset) {
    final (a, b) = wordAround(text, offset);
    if (a >= b) return {};
    // letters of the sentence before the word and up to its end, as the page's words count them
    final from = normalizeWords(text.substring(0, a)).$1.length;
    final to = normalizeWords(text.substring(0, b)).$1.length;
    return {for (final e in at.part(from, to, words, next).entries) page + e.key: e.value};
  }
}
