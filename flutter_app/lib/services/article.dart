import 'package:pdfrx/pdfrx.dart';

import 'speaker.dart';

/// A heading of a paper: where it starts in [Article.text].
class Chapter {
  const Chapter(this.title, this.offset, {this.level = 1});

  final String title;
  final int offset;

  /// 1 for "3. Method", 2 for "3.1 Sample".
  final int level;

  @override
  String toString() => '$level $title @$offset';
}

/// The text of a paper for reading aloud, with its chapters.
class Article {
  const Article(this.text, this.chapters, {this.paragraphs = const []});

  final String text;

  /// Empty when the paper has no headings that could be found.
  final List<Chapter> chapters;

  /// Where paragraphs start in [text], as far as the layout of the PDF shows them.
  final List<int> paragraphs;
}

Future<Article> readArticle(String path) async {
  final doc = await PdfDocument.openFile(path);
  try {
    final buf = StringBuffer();
    for (final page in doc.pages) {
      final t = await page.loadText();
      if (t != null) buf.writeln(t.fullText);
    }
    return articleFromText(buf.toString());
  } finally {
    await doc.dispose();
  }
}

const _mark = '\uE000'; // put before each heading line, found again after the text is cleaned up
const _para = '\uE001'; // put after the last line of a paragraph

/// Finds the headings in the raw text of a PDF (one line per line of the page) and cleans the
/// text up for reading aloud. A heading gets a full stop, so the voice pauses after it.
Article articleFromText(String raw) {
  // PDFs may hold these private characters themselves (and U+0001, the mark used before)
  final lines = raw.replaceAll(RegExp('[\u0001\uE000\uE001]'), '').replaceAll('\r', '\n').split('\n');
  final found = findHeadings(lines);
  for (final end in paragraphEnds(lines)) {
    lines[end] = '${lines[end]}$_para';
  }
  for (final h in found) {
    lines[h.line] = '$_mark${h.title}.';
  }
  final cleaned = cleanArticleText(lines.join('\n'));
  final text = StringBuffer();
  final chapters = <Chapter>[];
  final paragraphs = <int>[];
  var n = 0;
  for (var i = 0; i < cleaned.length; i++) {
    final ch = cleaned[i];
    if (ch == _mark && n < found.length) {
      final h = found[n++];
      chapters.add(Chapter(h.title, text.length, level: h.level));
    } else if (ch == _para) {
      while (i + 1 < cleaned.length && cleaned[i + 1] == ' ') {
        text.write(' ');
        i++;
      }
      if (paragraphs.isEmpty || paragraphs.last < text.length) paragraphs.add(text.length);
    } else {
      text.write(ch);
    }
  }
  final result = text.toString();
  paragraphs.removeWhere((o) => o >= result.length);
  // a few headings are no help; the text before the first one is the title page and abstract
  if (chapters.length < 2) return Article(result, const [], paragraphs: paragraphs);
  if (chapters.first.offset > 200) {
    chapters.insert(0, const Chapter('Beginning', 0));
  } else {
    chapters[0] = Chapter(chapters[0].title, 0, level: chapters[0].level);
  }
  return Article(result, chapters, paragraphs: paragraphs);
}

/// The lines that end a paragraph: followed by an empty line, or ending a sentence well before
/// the right margin (shorter than most lines of the text).
List<int> paragraphEnds(List<String> lines) {
  final text = [for (var i = 0; i < lines.length; i++) if (lines[i].trim().isNotEmpty) i];
  final lengths = [for (final i in text) lines[i].trim().length].where((n) => n >= 20).toList()..sort();
  if (lengths.length < 5) return const [];
  final usual = lengths[(lengths.length * 0.75).floor()]; // a full line
  // some PDFs put an empty line after every line: then empty lines say nothing
  final blanks = lines.length - text.length;
  final blankMeansBreak = blanks < text.length * 0.3;
  final sentenceEnd = RegExp(r'[.!?:]["”’)\]]*$');
  final ends = <int>[];
  for (var k = 0; k < text.length; k++) {
    final i = text[k];
    final l = lines[i].trim();
    // a word broken over the lines, or the next line going on in lower case: the same paragraph
    if (l.endsWith('-') || l.endsWith('‐')) continue;
    final next = k + 1 < text.length ? lines[text[k + 1]].trim() : '';
    if (next.isNotEmpty && next[0] != next[0].toUpperCase()) continue;
    final blankNext = blankMeansBreak && i + 1 < lines.length && lines[i + 1].trim().isEmpty;
    if (blankNext || (sentenceEnd.hasMatch(l) && l.length < usual * 0.8)) ends.add(i);
  }
  return ends;
}

class Heading {
  const Heading(this.line, this.title, this.level);
  final int line;
  final String title;
  final int level;

  @override
  String toString() => '$level $title (line $line)';
}

const _sectionWords = {
  'abstract', 'introduction', 'background', 'literature review', 'review of the literature',
  'theoretical background', 'theoretical framework', 'conceptual framework', 'theory', 'hypotheses',
  'hypothesis development', 'research model', 'method', 'methods', 'methodology', 'research design',
  'research method', 'research methods', 'data', 'data and methods', 'data and method', 'sample',
  'results', 'findings', 'analysis', 'empirical results', 'discussion', 'general discussion',
  'conclusion', 'conclusions', 'concluding remarks', 'implications', 'theoretical implications',
  'practical implications', 'managerial implications', 'limitations', 'future research',
  'limitations and future research', 'contribution', 'contributions', 'summary', 'appendix',
  'einleitung', 'methode', 'ergebnisse', 'diskussion', 'fazit', 'schluss', 'zusammenfassung',
};

final _numbered = RegExp(r'^(\d{1,2})(?:\.(\d{1,2}))?(?:\.(\d{1,2}))?\.?\s+(\p{Lu}.*)$', unicode: true);
final _roman = RegExp(r'^(I|II|III|IV|V|VI|VII|VIII|IX|X)\.\s+(\p{Lu}.*)$', unicode: true);
final _tocEntry = RegExp(r'(\.{2,}|\s)\s*\d{1,3}$'); // "2.1 Sample ........ 7"

/// The section headings among [lines]: numbered ones in order ("1 Introduction", "2.1 Sample";
/// a table of contents is replaced by the real headings that follow it) and the usual unnumbered
/// ones of papers ("Introduction", "Method", "Results", "Discussion" …).
List<Heading> findHeadings(List<String> lines) {
  var numbered = <Heading>[];
  final named = <Heading>[];
  var top = 0, sub = 0, roman = 0;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.length < 3 || line.length > 90) continue;
    final m = _numbered.firstMatch(line);
    if (m != null && m[3] == null) {
      // "Introduction3": a footnote mark glued to the heading
      final title = m[4]!.trim().replaceFirst(RegExp(r'(?<=\p{Ll})\d{1,2}$', unicode: true), '');
      if (!_looksLikeTitle(title)) continue;
      final a = int.parse(m[1]!);
      final b = m[2] == null ? null : int.parse(m[2]!);
      if (b == null) {
        if (a == 1 && top >= 1) {
          numbered = []; // the numbers start again: what came before was a table of contents
          top = 0;
        }
        if (a != top + 1 && !(top == 0 && a == 2)) continue; // footnotes, list items, years
        top = a;
        sub = 0;
        numbered.add(Heading(i, '$a $title', 1));
      } else {
        if (a != top || b != sub + 1) continue;
        sub = b;
        numbered.add(Heading(i, '$a.$b $title', 2));
      }
      continue;
    }
    final r = _roman.firstMatch(line);
    if (r != null && _looksLikeTitle(r[2]!)) {
      const order = ['I', 'II', 'III', 'IV', 'V', 'VI', 'VII', 'VIII', 'IX', 'X'];
      final k = order.indexOf(r[1]!) + 1;
      if (k == roman + 1) {
        roman = k;
        named.add(Heading(i, '${r[1]}. ${r[2]!.trim()}', 1));
      }
      continue;
    }
    final word = line.replaceAll(RegExp(r'[:.]$'), '').toLowerCase();
    if (_sectionWords.contains(word) && !named.any((h) => h.title.toLowerCase() == word)) {
      named.add(Heading(i, _titleCase(line.replaceAll(RegExp(r'[:.]$'), '')), 1));
    }
  }
  // numbered headings win; unnumbered ones only add what comes before the first number (an abstract)
  if (numbered.length >= 2) {
    final first = numbered.first.line;
    return [...named.where((h) => h.line < first && h.title == 'Abstract'), ...numbered];
  }
  return named;
}

bool _looksLikeTitle(String t) =>
    t.split(RegExp(r'\s+')).length <= 14 &&
    !RegExp(r'[,;:]$').hasMatch(t) &&
    !(t.endsWith('.') && !t.endsWith('etc.')) &&
    !_tocEntry.hasMatch(t) &&
    !RegExp(r'^(Table|Figure|Fig)\b').hasMatch(t);

String _titleCase(String s) =>
    s == s.toUpperCase() ? s[0] + s.substring(1).toLowerCase() : s;
