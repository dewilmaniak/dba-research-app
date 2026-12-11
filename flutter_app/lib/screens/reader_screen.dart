import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../data/library_db.dart';
import '../services/article.dart';
import '../services/speaker.dart';

/// Reads a PDF from the device, with "listen" in the top bar. While the paper is read aloud, the
/// sentence being read is marked in the PDF and the page follows it.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({super.key, required this.speaker, required this.paper, required this.path});

  final Speaker speaker;
  final Paper paper;
  final String path;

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

  Speaker get _speaker => widget.speaker;

  bool get _following =>
      _speaker.paperId == widget.paper.id && _speaker.what == ListenWhat.article && _speaker.state != ListenState.idle;

  @override
  void initState() {
    super.initState();
    _speaker.addListener(_onSpeaker);
  }

  @override
  void dispose() {
    _speaker.removeListener(_onSpeaker);
    _textDoc.then((d) => d.dispose()).ignore();
    super.dispose();
  }

  Future<void> _listen() async {
    if (_speaker.isPlaying(widget.paper.id, ListenWhat.article)) return _speaker.stop();
    final article = await readArticle(widget.path);
    if (article.text.length < 200) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('This PDF has no readable text (it may be a scan).')));
      }
      return;
    }
    await _speaker.play(
        id: widget.paper.id,
        title: widget.paper.title,
        what: ListenWhat.article,
        text: article.text,
        chapters: article.chapters);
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

  void _paint(Canvas canvas, Rect pageRect, PdfPage page) {
    final lines = _marks[page.pageNumber];
    if (lines == null) return;
    final paint = Paint()..color = Colors.amber.withValues(alpha: 0.35);
    for (final r in lines) {
      canvas.drawRect(r.toRectInDocument(page: page, pageRect: pageRect).inflate(1.5), paint);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(widget.paper.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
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
        body: PdfViewer.file(
          widget.path,
          controller: _controller,
          params: PdfViewerParams(
            pagePaintCallbacks: [_paint],
            onViewerReady: (_, _) {
              _viewerReady = true;
              _shown = null;
              _onSpeaker(); // already reading this paper: mark where it is
            },
          ),
        ),
      );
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
