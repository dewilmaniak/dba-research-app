import 'package:dba_research/screens/reader_screen.dart';
import 'package:dba_research/services/article.dart';
import 'package:dba_research/services/speaker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

const _body = 'Firms change their resources over time. This is a sentence of the body text.';

String _paper(List<String> headings) => [
  'A study of dynamic capabilities',
  'Jane Doe',
  'Abstract',
  'We look at firms.',
  for (final h in headings) ...[h, _body, _body],
].join('\n');

void main() {
  group('chapters', () {
    test('numbered headings, a table of contents and footnotes', () {
      final lines = [
        'Contents', '1 Introduction 3', '2 Method 5', // table of contents: page numbers at the end
        '1 Introduction', _body, '50 The seven stages', _body, // a footnote is no heading
        '2 Theory and hypotheses', '2.1 Dynamic capabilities', _body, '2.2 Routines', _body,
        '3. Method', _body, '2023 Annual report', '4 Results9', _body,
      ];
      final titles = findHeadings(lines).map((h) => h.title).toList();
      expect(titles, [
        '1 Introduction',
        '2 Theory and hypotheses',
        '2.1 Dynamic capabilities',
        '2.2 Routines',
        '3 Method',
        '4 Results',
      ]);
    });

    test('the usual unnumbered headings', () {
      final a = articleFromText(_paper(['Introduction', 'Literature review', 'Method', 'RESULTS', 'Discussion']));
      // the abstract comes right after the title, so its chapter takes in the title page
      expect(a.chapters.map((c) => c.title), [
        'Abstract',
        'Introduction',
        'Literature review',
        'Method',
        'Results',
        'Discussion',
      ]);
      expect(a.chapters.first.offset, 0);
      // a heading starts its chapter, and ends with a full stop so the voice pauses
      for (final c in a.chapters.skip(1)) {
        expect(a.text.substring(c.offset), startsWith('${c.title}.'));
      }
    });

    test('a long title page before the first heading is a chapter of its own', () {
      final a = articleFromText(
        '${List.filled(30, 'Title page text.').join('\n')}\n${_paper(['Introduction', 'Method']).split('\n').skip(4).join('\n')}',
      );
      expect(a.chapters.map((c) => c.title), ['Beginning', 'Introduction', 'Method']);
    });

    test('no chapters when a paper has fewer than two headings', () {
      expect(articleFromText('A study of firms\nIntroduction\n$_body\n$_body').chapters, isEmpty);
    });

    test('each chapter starts with a piece of its own', () {
      final a = articleFromText(_paper(['Introduction', 'Method', 'Results']));
      final (pieces, chapters) = Speaker.piecesOf(a.text, a.chapters);
      expect(chapters.map((c) => c.title), ['Abstract', 'Introduction', 'Method', 'Results']);
      for (final c in chapters.skip(1)) {
        expect(pieces[c.piece], startsWith('${c.title}.'));
      }
      expect(pieces.every((p) => p.length <= Speaker.pieceLength * 2), isTrue);
    });
  });

  group('marking the sentence in the PDF', () {
    PageWords page(String text) =>
        PageWords(text, [for (var i = 0; i < text.length; i++) PdfRect(i * 5.0, 10, i * 5.0 + 5, 0)]);

    test('found across line breaks and hyphens', () {
      final p = page('Some text before. Dynamic capa-\nbilities let firms\nchange. After.');
      final found = findSentence('Dynamic capabilities let firms change.', p, null);
      expect(found, isNotNull);
      expect(found!.$1, hasLength(1)); // one line in this fake layout
      expect(found.$2, isEmpty);
    });

    test('a sentence going on on the next page', () {
      final p = page('The end of the page says that dynamic capabilities');
      final next = page('let firms change their resources. Then more.');
      final found = findSentence('Dynamic capabilities let firms change their resources.', p, next);
      expect(found!.$1, isNotEmpty);
      expect(found.$2, isNotEmpty);
    });

    test('not on this page', () {
      expect(findSentence('Something else entirely is said here.', page('Dynamic capabilities.'), null), isNull);
    });
  });

  test('WAV length from its header', () {
    expect(wavDuration('/no/such/file.wav'), isNull);
  });

  group('word by word', () {
    test('wordAround finds the word at an offset, and the next one on a space', () {
      const t = 'Firms re-use, then adapt.';
      expect(wordAround(t, 0), (0, 5));
      expect(wordAround(t, 3), (0, 5));
      expect(wordAround(t, 5), (6, 12)); // the space before "re-use"
      expect(wordAround(t, 8), (6, 12));
      expect(wordAround(t, 24), (25, 25));
    });

    test('a word is marked on the page, also when the sentence runs on to the next page', () {
      PageWords page(String text) =>
          PageWords(text, [for (var i = 0; i < text.length; i++) PdfRect(i * 5.0, 10, i * 5.0 + 5, 0)]);
      final p = page('Intro text. Dynamic capabilities let firms change');
      final next = page('Journal of Things 12 their resources quickly.');
      const s = 'Dynamic capabilities let firms change their resources quickly.';
      final at = locateSentence(s, p, next)!;
      // "let": letters 19..22 of the sentence, on this page
      final let = at.part(19, 22, p, next);
      expect(let.keys, [0]);
      expect(let[0]!.single.left, 'Intro text. Dynamic capabilities '.length * 5.0);
      // "resources": on the next page
      final from = normalizeWords(s.substring(0, s.indexOf('resources'))).$1.length;
      final res = at.part(from, from + 9, p, next);
      expect(res.keys, [1]);
      expect(res[1]!.single.left, 'Journal of Things 12 their '.length * 5.0);
    });
  });
}
