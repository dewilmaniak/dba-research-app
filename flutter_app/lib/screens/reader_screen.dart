import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import '../app_state.dart';
import '../data/annotations.dart';
import '../data/library_db.dart';
import '../services/article.dart';
import '../services/speaker.dart';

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
  int _lastPage = 1;

  // highlights and notes of this PDF, by page; and where each page's visible area starts
  var _notes = <Annotation>[];
  final _origins = <int, PageOrigin>{};
  HighlightColor _colour = highlightColors.first;
  bool _hasSelection = false;

  Speaker get _speaker => widget.speaker;
  AppState? get _app => widget.app;
  bool get _annotating => widget.app != null && widget.file != null;

  bool get _following =>
      _speaker.paperId == widget.paper.id && _speaker.what == ListenWhat.article && _speaker.state != ListenState.idle;

  @override
  void initState() {
    super.initState();
    _speaker.addListener(_onSpeaker);
    _app?.addListener(_onLibrary);
    _loadNotes();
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

  Future<void> _listen() async {
    if (_speaker.isPlaying(widget.paper.id, ListenWhat.article)) return _speaker.stop();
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
        chapters: article.chapters);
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
      final marks = findSentence(text, page, next);
      if (marks == null) continue;
      _lastPage = n;
      _show({n: marks.$1, if (marks.$2.isNotEmpty) n + 1: marks.$2});
      final first = marks.$1.firstOrNull;
      if (first != null && mounted) {
        await _controller.ensureVisible(_controller.calcRectForRectInsidePage(pageNumber: n, rect: first),
            margin: 120);
      }
      return;
    }
    _show({});
  }

  void _show(Map<int, List<PdfRect>> marks) {
    _marks = marks;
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
          _paintPin(canvas, PdfPoint(l, t).toOffsetInDocument(page: page, pageRect: pageRect), pageRect.height / page.height);
        }
      }
    }
    final lines = _marks[page.pageNumber];
    if (lines == null) return;
    final paint = Paint()..color = Colors.amber.withValues(alpha: 0.35);
    for (final r in lines) {
      canvas.drawRect(r.toRectInDocument(page: page, pageRect: pageRect).inflate(1.5), paint);
    }
  }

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
    for (final a in _notes.reversed.where((a) => a.type == AnnotationType.pageNote)) {
      for (final b in a.boxes) {
        if (b.page == page && (b.left - m.left).abs() <= tolerance && (b.top - m.top).abs() <= tolerance) return a;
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
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (quote.isNotEmpty)
              Text('“$quote”', maxLines: 4, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium),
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

  /// The words under a highlight (Mendeley keeps no text with it).
  Future<String> _quote(Annotation a) async {
    final doc = await _textDoc;
    final out = <String>[];
    for (final b in a.boxes) {
      if (b.page < 1 || b.page > doc.pages.length) continue;
      final t = await doc.pages[b.page - 1].loadText();
      if (t == null) continue;
      final (l, top, r, bottom) = _origin(b.page).fromMendeley(b);
      out.add(textInRect(t.fullText, t.charRects, l, top, r, bottom));
    }
    return out.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  Future<void> _showList() async {
    final items = [..._notes]..sort((a, b) {
        final p = a.page.compareTo(b.page);
        if (p != 0) return p;
        return (b.boxes.firstOrNull?.top ?? 0).compareTo(a.boxes.firstOrNull?.top ?? 0);
      });
    final quotes = {for (final a in items) if (a.type == AnnotationType.highlight) a.id: await _quote(a)};
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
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
    if (!_annotating || params.contextMenuFor != PdfViewerPart.selectedText) return null;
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

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(widget.paper.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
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
                final active = _speaker.isPlaying(widget.paper.id, ListenWhat.article);
                return IconButton(
                  tooltip: active ? 'Stop reading aloud' : 'Read aloud',
                  icon: Icon(active ? Icons.stop_circle_outlined : Icons.headphones),
                  onPressed: _listen,
                );
              },
            ),
          ],
        ),
        body: Stack(children: [
          Positioned.fill(child: _viewer()),
          // with a mouse pdfrx shows its menu only on a right click: the colours show here as soon as
          // text is selected
          if (_annotating && _hasSelection)
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Center(child: _selectionBar()),
            ),
        ]),
      );

  Widget _selectionBar() => Material(
        elevation: 6,
        borderRadius: BorderRadius.circular(28),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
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
            buildContextMenu: _annotating ? _contextMenu : null,
            textSelectionParams: PdfTextSelectionParams(
              onTextSelectionChange: (sel) {
                if (sel.hasSelectedText != _hasSelection && mounted) setState(() => _hasSelection = sel.hasSelectedText);
              },
            ),
            onViewerReady: (_, _) {
              _viewerReady = true;
              _shown = null;
              _onSpeaker(); // already reading this paper: mark where it is
            },
          ),
        );
}

/// Size of a note's pin, in PDF points.
const noteSize = 18.0;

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
            decoration: const InputDecoration(hintText: 'Your note', border: OutlineInputBorder())),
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

/// Where a page's visible area starts in the page's own coordinates (see [PageOrigin]).
///
/// pdfrx measures text and taps from the lower-left corner of the page's bounding box (the crop box
/// within the media box) and keeps that corner on its PDFium page as `bbLeft` / `bbBottom`.
PageOrigin pageOrigin(PdfPage page) {
  try {
    final p = page as dynamic;
    return PageOrigin((p.bbLeft as num).toDouble(), (p.bbBottom as num).toDouble());
  } catch (_) {
    return PageOrigin.zero;
  }
}

/// Characters of a page as one rectangle per line (left, top, right, bottom; y up).
List<PdfRect> mergeLines(List<PdfRect> chars) {
  final out = <PdfRect>[];
  for (final r in chars) {
    if (r.width <= 0 && r.height <= 0) continue; // spaces and line breaks PDFium adds
    final last = out.lastOrNull;
    if (last != null && r.bottom < last.top && r.top > last.bottom && r.left >= last.left - 2) {
      out[out.length - 1] = last.merge(r);
    } else {
      out.add(r);
    }
  }
  return out;
}

/// The characters of a page whose centre lies inside the rectangle (y up).
String textInRect(String text, List<PdfRect> rects, double left, double top, double right, double bottom) {
  final hi = top > bottom ? top : bottom, lo = top > bottom ? bottom : top;
  final out = StringBuffer();
  for (var i = 0; i < text.length && i < rects.length; i++) {
    final r = rects[i];
    final cx = (r.left + r.right) / 2, cy = (r.top + r.bottom) / 2;
    if (cx >= left && cx <= right && cy >= lo && cy <= hi) {
      out.write(text[i]);
    } else if (out.isNotEmpty && (text[i] == ' ' || text[i] == '\n' || text[i] == '\r')) {
      out.write(' ');
    }
  }
  return out.toString().trim();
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
(List<PdfRect>, List<PdfRect>)? findSentence(String sentence, PageWords page, PageWords? next) {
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
  final here = page.lines(start, start + length);
  var there = <PdfRect>[];
  final tail = target.substring(length);
  if (tail.length > 8 && next != null) {
    final at = next.norm.indexOf(tail.substring(0, tail.length.clamp(0, 30)));
    if (at >= 0) there = next.lines(at, at + tail.length);
  }
  return (here, there);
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
