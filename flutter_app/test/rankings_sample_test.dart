import 'package:dba_research/data/rankings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('demo: sample ratings without any imported list', () {
    final r = Rankings('/nonexistent')..sampleOnly = true;
    expect(r.available, isTrue);
    expect(r.rate(issn: '01432095'), (ajg: '4*', vhb: 'A+'));
    expect(r.rate(journal: 'Journal of Management'), (ajg: '4*', vhb: 'A'));
    expect(r.rate(journal: 'Science'), (ajg: null, vhb: null));
  });

  test('outside the demo: nothing rated until lists are imported', () {
    final r = Rankings('/nonexistent');
    expect(r.available, isFalse);
    expect(r.rate(issn: '01432095'), (ajg: null, vhb: null));
  });
}
