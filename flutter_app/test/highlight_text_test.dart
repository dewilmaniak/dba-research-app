import 'package:dba_research/data/annotations.dart';
import 'package:dba_research/services/highlight_text.dart';
import 'package:flutter_test/flutter_test.dart';

Annotation _hl(int page, double top) => Annotation({
      'id': 'h$page-$top',
      'type': 'highlight',
      'positions': [
        {'top_left': {'x': 10, 'y': top}, 'bottom_right': {'x': 50, 'y': top - 10}, 'page': page}
      ],
    });

void main() {
  test('quotes are cleaned: line ends joined, split words made whole', () {
    expect(cleanQuote('happy moods in-\ncrease,\n  and sad'), 'happy moods increase, and sad');
    expect(cleanQuote('well-known  result'), 'well-known result');
  });

  test('highlights are read page by page, top of the page first', () {
    final order = inReadingOrder([_hl(2, 700), _hl(1, 300), _hl(1, 600)]).map((a) => a.id);
    expect(order, ['h1-600.0', 'h1-300.0', 'h2-700.0']);
  });

  test('each page is a chapter and each passage ends a sentence', () {
    final a = highlightsText([(1, 'Moods matter'), (1, 'Scripts help.'), (4, 'Sad moods decrease reliance')]);
    expect(a.text, 'Moods matter.\n\nScripts help.\n\nSad moods decrease reliance.');
    expect(a.chapters.map((c) => c.title), ['Page 1', 'Page 4']);
    expect(a.text.substring(a.chapters[1].offset), startsWith('Sad moods'));
  });
}
