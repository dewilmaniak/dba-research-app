import 'package:pdfrx/pdfrx.dart';

import '../data/annotations.dart';
import '../data/pdf_positions.dart';
import 'article.dart';
import 'speaker.dart';

/// The words under a highlight, read from the PDF (Mendeley keeps no text with a highlight).
Future<String> highlightQuote(PdfDocument doc, Annotation a) async {
  final parts = <String>[];
  for (final b in a.boxes) {
    if (b.page < 1 || b.page > doc.pages.length) continue;
    final page = doc.pages[b.page - 1];
    final t = await page.loadText();
    if (t == null) continue;
    final (l, top, r, bottom) = pageOrigin(page).fromMendeley(b);
    parts.add(textInRect(t.fullText, t.charRects, l, top, r, bottom));
  }
  return cleanQuote(parts.join(' '));
}

/// One line of words: line ends joined, a word split by a hyphen at a line end made whole.
String cleanQuote(String s) => joinLineEndHyphens(s.replaceAll('\r', '\n'))
    .replaceAllMapped(RegExp(r'(\p{Ll})[-\u00AD]\s+(\p{Ll})', unicode: true), (m) => '${m[1]}${m[2]}')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Highlights in reading order: by page, then from the top of the page down.
List<Annotation> inReadingOrder(Iterable<Annotation> notes) => [...notes]..sort((a, b) {
    final p = a.page.compareTo(b.page);
    if (p != 0) return p;
    double top(Annotation x) => x.boxes.where((b) => b.page == x.page).map((b) => b.top).fold(0, (m, v) => v > m ? v : m);
    return top(b).compareTo(top(a));
  });

/// Only the highlighted passages of a PDF, to be read aloud: one after the other in reading
/// order, each page a chapter ("Page 4").
Future<Article> highlightsArticle(String path, Iterable<Annotation> notes) async {
  final doc = await PdfDocument.openFile(path);
  try {
    final quotes = <(int, String)>[];
    for (final a in inReadingOrder(notes.where((a) => a.type == AnnotationType.highlight))) {
      final q = await highlightQuote(doc, a);
      if (q.isNotEmpty) quotes.add((a.page, q));
    }
    return highlightsText(quotes);
  } finally {
    await doc.dispose();
  }
}

/// [quotes] (page, text) as one text with a chapter for each page.
Article highlightsText(List<(int, String)> quotes) {
  final text = StringBuffer();
  final chapters = <Chapter>[];
  int? lastPage;
  for (final (page, quote) in quotes) {
    if (page != lastPage) {
      chapters.add(Chapter('Page $page', text.length));
      lastPage = page;
    }
    // each passage its own sentence, so the voice pauses between them
    final q = RegExp(r'[.!?…:;"”’)]$').hasMatch(quote) ? quote : '$quote.';
    text.write('$q\n\n');
  }
  return Article(text.toString().trim(), chapters);
}
