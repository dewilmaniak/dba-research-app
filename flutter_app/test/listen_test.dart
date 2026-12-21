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
      final (pieces, chapters, _) = Speaker.piecesOf(a.text, a.chapters);
      expect(chapters.map((c) => c.title), ['Abstract', 'Introduction', 'Method', 'Results']);
      for (final c in chapters.skip(1)) {
        expect(pieces[c.piece], startsWith('${c.title}.'));
      }
      expect(pieces.every((p) => p.length <= Speaker.pieceLength * 2), isTrue);
    });
  });

  group('words split at a line end', () {
    test('PDFium marks the hyphen as U+0002 and drops the line break', () {
      expect(joinLineEndHyphens('environmental sus\u0002tainability and mainte\u0002nance'),
          'environmental sustainability and maintenance');
    });
    test('a hyphen with a line break, also after spaces and with letters beyond a-z', () {
      expect(joinLineEndHyphens('capa-\nbilities, capa- \n bilities, Unterneh-\nmensführung, über-\nprüfen'),
          'capabilities, capabilities, Unternehmensführung, überprüfen');
    });
    test('a soft hyphen at a line end', () {
      expect(joinLineEndHyphens('organi\u00AD\nsation'), 'organisation');
    });
    test('a compound keeps its hyphen', () {
      expect(joinLineEndHyphens('decision\u0002making and rules\u0002based email'),
          'decision-making and rules-based email');
      // written with a hyphen elsewhere in the paper
      expect(joinLineEndHyphens('context\u0002awareness ... context-awareness'),
          'context-awareness ... context-awareness');
    });
    test('the text read aloud has no U+0002 left', () {
      final a = articleFromText('Firms need dynamic capa\u0002bilities to sense and seize.\n$_body');
      expect(a.text, contains('capabilities'));
      expect(a.text.contains('\u0002'), isFalse);
    });
  });

  group('paragraphs', () {
    test('control characters in the PDF text (as in some APA PDFs) do not break the headings', () {
      final raw = [
        'Introduction',
        'Intrusive images \u0001are common in many disorders and they matter a great deal.',
        '\u0001Method\uE000',
        'We asked patients about their images and recorded how often they came back.',
        'Results',
        'Most patients reported vivid images that came back many times a week.',
      ].join('\r\n');
      final a = articleFromText(raw);
      expect(a.text, isNot(contains('\u0001')));
      expect(a.text, contains('Intrusive images are common'));
      expect(a.chapters.map((c) => c.title), containsAll(['Method', 'Results']));
    });

    const raw = 'Firms adapt their routines when markets change and managers notice\n'
        'the change early enough to act on it before rivals do.\n'
        'A second paragraph starts here and runs over more than a single line\n'
        'of the page, as paragraphs in journal articles usually do in print.\n'
        'Short end.\n'
        '\n'
        'The third paragraph follows an empty line and is also rather long here.';

    test('a short line ending a sentence, or an empty line, ends a paragraph', () {
      final a = articleFromText(raw);
      expect([for (final o in a.paragraphs) a.text.substring(o, o + 10)], ['A second p', 'The third ']);
    });

    test('an empty line after every line (as PDFium gives it) and broken words end no paragraph', () {
      final a = articleFromText(raw.replaceAll('\n', '\r\n').replaceFirst('notice', 'no-\r\ntice short.'));
      expect([for (final o in a.paragraphs) a.text.substring(o, o + 10)], ['A second p', 'The third ']);
    });

    test('each paragraph starts with a piece of its own, and forward goes to the next one', () {
      final a = articleFromText(raw);
      final (pieces, _, starts) = Speaker.piecesOf(a.text, a.chapters, a.paragraphs);
      expect(starts.length, 3);
      expect(pieces[starts[1]], startsWith('A second paragraph'));
      expect(pieces[starts[2]], startsWith('The third paragraph'));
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

  group('read from here', () {
    final pieces = [
      'Introduction.',
      'Dynamic capabilities enable firms to sense opportunities and seize them.',
      'They also transform the resource base as markets change over time.',
    ];

    test('finds the piece a selection starts in, whatever the line breaks and hyphens', () {
      expect(Speaker.pieceContaining(pieces, 'seize them.\nThey also trans-\nform'), 1);
      expect(Speaker.pieceContaining(pieces, 'They also transform the resource'), 2);
      expect(Speaker.pieceContaining(pieces, 'Introduction'), 0);
    });

    test('a selection reaching into text not read is found by its start', () {
      expect(Speaker.pieceContaining(pieces, 'transform the resource base as markets 3 Table 1 Firms'), 2);
    });

    test('a passage that is not read is not found', () {
      expect(Speaker.pieceContaining(pieces, 'Table 1: descriptive statistics of the sample'), -1);
      expect(Speaker.pieceContaining(pieces, '  '), -1);
    });
  });

  test('a long first sentence starts with a short part, cut at a comma or a space', () {
    expect(Speaker.quickStartCut('Short enough to be read at once.'), isNull);
    const long = 'Dynamic capabilities enable firms to sense opportunities, seize them, and transform their '
        'resources as markets change over time in many industries.';
    final cut = Speaker.quickStartCut(long)!;
    expect(cut.first, 'Dynamic capabilities enable firms to sense opportunities, seize them,');
    expect('${cut.first} ${cut.last}', long);
    final noComma = 'word ' * 30;
    expect(Speaker.quickStartCut(noComma)!.first.length, lessThanOrEqualTo(70));
  });
}
