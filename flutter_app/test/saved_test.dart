import 'dart:io';

import 'package:dba_research/api/scopus.dart';
import 'package:dba_research/data/research_db.dart';
import 'package:dba_research/services/pdf_inbox.dart';
import 'package:dba_research/services/search_report.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

Article _article(String eid, {String? doi, int cites = 10}) => Article(
      eid: eid,
      doi: doi,
      title: 'Explicating dynamic capabilities and the microfoundations of performance',
      authors: ['Teece D.J.'],
      year: 2007,
      journal: 'Strategic Management Journal',
      citedBy: cites,
    )
      ..ajg = '4*'
      ..vhb = 'A+';

void main() {
  late Directory tmp;
  late ResearchDb db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dba');
    db = ResearchDb(sqlite3.openInMemory(), '${tmp.path}/pdfs');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('abstract: kept, not lost when saved again off campus; old databases get the column', () {
    final raw = sqlite3.openInMemory()
      ..execute('''CREATE TABLE saved_articles (
        eid TEXT PRIMARY KEY, doi TEXT, title TEXT NOT NULL, authors TEXT, year INTEGER, journal TEXT,
        issn TEXT, eissn TEXT, cited_by INTEGER, open_access INTEGER, ajg TEXT, vhb TEXT,
        status TEXT DEFAULT 'shortlisted', pdf_path TEXT, mendeley_id TEXT, pdf_in_mendeley INTEGER DEFAULT 0,
        notes TEXT, added_at INTEGER, awaiting_since INTEGER)''');
    final old = ResearchDb(raw, '${tmp.path}/pdfs');
    old.save(Article(eid: 'e1', title: 'T', abstract: 'Firms adapt.'));
    old.save(Article(eid: 'e1', title: 'T'));
    expect(old.get('e1')!.abstract, 'Firms adapt.');
    expect(old.get('e1')!.toArticle().abstract, 'Firms adapt.');
  });

  test('shortlist: save, notes, waiting, PDF, Mendeley, remove', () async {
    db.save(_article('e1', doi: '10.1/a', cites: 5));
    db.save(_article('e2', cites: 50));
    db.save(_article('e1', doi: '10.1/a', cites: 7)); // saving again updates, no duplicate
    expect(db.saved().map((a) => a.eid), ['e2', 'e1']); // most cited first
    expect(db.get('e1')!.citedBy, 7);

    db.setNotes('e1', 'Key paper for chapter 2');
    db.setAwaiting('e1', true);
    expect(db.get('e1')!.status, SavedStatus.awaitingPdf);

    final file = await db.storePdf('e1', '%PDF-1.4 test'.codeUnits);
    final a = db.get('e1')!;
    expect(a.status, SavedStatus.pdf);
    expect(a.hasPdf, isTrue);
    expect(file.path, endsWith('Teece_2007_Explicating_dynamic_capabilities_and_the_microfoundations_of.pdf'));
    expect(a.notes, 'Key paper for chapter 2');

    db.setMendeley('e1', 'doc1', withPdf: false);
    expect(db.get('e1')!.pdfInMendeley, isFalse);
    db.setMendeley('e1', 'doc1', withPdf: true);
    db.setMendeley('e1', 'doc1', withPdf: false); // never forgets an uploaded PDF
    expect(db.get('e1')!.pdfInMendeley, isTrue);
    expect(db.get('e1')!.toArticle().ajg, '4*');

    db.remove('e1');
    expect(db.get('e1'), isNull);
    expect(file.existsSync(), isFalse);
  });

  test('search log, filters text, CSV and PDF report', () async {
    db.logSearch(
      keywords: 'dynamic capabilities',
      raw: false,
      query: 'TITLE-ABS-KEY(dynamic capabilities) AND SRCTYPE(j)',
      filters: {'year_from': 2015, 'min_quality': 3, 'quality_source': 'either', 'min_citations': 10, 'subject_areas': ['BUSI']},
      total: 12345,
      fetched: 100,
      kept: 42,
    );
    final s = db.searches().single;
    expect(s.filtersText, 'Years 2015–…; Journal quality 3+ (AJG 3 / VHB B or better); ≥ 10 citations; Subjects BUSI');
    expect(db.searchesCsv(), contains('"dynamic capabilities","no"'));
    db.save(_article('e1'));
    final pdf = await searchLogPdf(db.searches(), saved: db.saved());
    expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    db.deleteSearch(s.id);
    expect(db.searches(), isEmpty);
  });

  test('a downloaded PDF is matched by DOI, title or file name', () {
    db.save(_article('e1', doi: '10.1002/smj.640'));
    db.save(Article(eid: 'e2', doi: '10.5465/amr.2020.0001', title: 'Something else entirely about routines'));
    final waiting = db.saved();
    expect(matchArticle('… doi:10.1002/SMJ.640 …', 'x.pdf', waiting)!.eid, 'e1');
    expect(matchArticle('EXPLICATING DYNAMIC CAPABILITIES AND THE\nmicrofoundations of performance', 'x.pdf', waiting)!.eid, 'e1');
    expect(matchArticle('', 'amr.2020.0001.pdf', waiting)!.eid, 'e2');
    expect(matchArticle('unrelated', 'scan.pdf', waiting), isNull);
  });
}
