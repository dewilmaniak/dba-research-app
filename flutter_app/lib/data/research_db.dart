import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../api/open_access.dart';
import '../api/scopus.dart';
import 'rankings.dart';

/// Where a saved article stands: just saved, PDF expected from the library, PDF on the device.
enum SavedStatus { shortlisted, awaitingPdf, pdf }

/// An article on the shortlist (the "Saved" tab), with the person's notes and its PDF.
class SavedArticle {
  SavedArticle(this.row);

  final Row row;

  String get eid => row['eid'] as String;
  String? get doi => row['doi'] as String?;
  String get title => row['title'] as String;
  List<String> get authors => (jsonDecode(row['authors'] as String? ?? '[]') as List).cast<String>();
  int? get year => row['year'] as int?;
  String? get journal => row['journal'] as String?;
  String? get issn => row['issn'] as String?;
  int get citedBy => row['cited_by'] as int? ?? 0;
  bool get openAccess => row['open_access'] == 1;
  String? get abstract => row['abstract'] as String?;
  String? get ajg => row['ajg'] as String?;
  String? get vhb => row['vhb'] as String?;
  SavedStatus get status => SavedStatus.values.asNameMap()[row['status']] ?? SavedStatus.shortlisted;
  String? get pdfPath => row['pdf_path'] as String?;
  bool get hasPdf => pdfPath != null && File(pdfPath!).existsSync();
  String? get mendeleyId => row['mendeley_id'] as String?;
  bool get pdfInMendeley => row['pdf_in_mendeley'] == 1;
  String get notes => row['notes'] as String? ?? '';
  DateTime get addedAt => DateTime.fromMillisecondsSinceEpoch(row['added_at'] as int);
  DateTime? get awaitingSince =>
      row['awaiting_since'] == null ? null : DateTime.fromMillisecondsSinceEpoch(row['awaiting_since'] as int);

  String get fileName => pdfFileName(firstAuthor: authors.firstOrNull, year: year, title: title);

  /// The same article as a search result, to add it to Mendeley.
  Article toArticle() => Article(
        eid: eid,
        doi: doi,
        title: title,
        authors: authors,
        year: year,
        journal: journal,
        issn: issn,
        eissn: row['eissn'] as String?,
        citedBy: citedBy,
        openAccess: openAccess,
        abstract: abstract,
      )
        ..ajg = ajg
        ..vhb = vhb;
}

/// One logged Scopus search.
class SearchLog {
  SearchLog(this.row);

  final Row row;

  int get id => row['id'] as int;
  DateTime get at => DateTime.fromMillisecondsSinceEpoch(row['ts'] as int);
  String get keywords => row['keywords'] as String;
  bool get raw => row['raw'] == 1;
  String get query => row['query'] as String;
  Map<String, dynamic> get filters => (jsonDecode(row['filters'] as String? ?? '{}') as Map).cast<String, dynamic>();
  int get total => row['total'] as int;
  int get fetched => row['fetched'] as int;
  int get kept => row['kept'] as int;
  String get filtersText => describeFilters(filters);
}

/// "Years 2015–2024; Journal quality 3+ (AJG 3 / VHB B or better); ≥ 10 citations"
String describeFilters(Map<String, dynamic> f) {
  final parts = <String>[];
  if (f['year_from'] != null || f['year_to'] != null) parts.add('Years ${f['year_from'] ?? '…'}–${f['year_to'] ?? '…'}');
  final q = f['min_quality'] as int? ?? 0;
  if (q > 0) {
    final src = const {'ajg': ' (AJG only)', 'vhb': ' (VHB only)'}[f['quality_source']] ?? '';
    parts.add('Journal quality ${levelLabel[q]} (${levelMeaning[q]} or better)$src');
  }
  if ((f['min_citations'] as int? ?? 0) > 0) parts.add('≥ ${f['min_citations']} citations');
  final subjects = (f['subject_areas'] as List?) ?? const [];
  if (subjects.isNotEmpty) parts.add('Subjects ${subjects.join(', ')}');
  return parts.isEmpty ? 'no filters' : parts.join('; ');
}

/// The shortlist and the search log. Unlike the Mendeley copy they belong to the person, not to
/// a Mendeley account, so signing out keeps them.
class ResearchDb {
  ResearchDb(this.db, this.pdfDir) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS saved_articles (
        eid TEXT PRIMARY KEY, doi TEXT, title TEXT NOT NULL, authors TEXT, year INTEGER, journal TEXT,
        issn TEXT, eissn TEXT, cited_by INTEGER, open_access INTEGER, ajg TEXT, vhb TEXT,
        status TEXT DEFAULT 'shortlisted', pdf_path TEXT, mendeley_id TEXT, pdf_in_mendeley INTEGER DEFAULT 0,
        notes TEXT, added_at INTEGER, awaiting_since INTEGER);
      CREATE TABLE IF NOT EXISTS searches (
        id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER, keywords TEXT, raw INTEGER, query TEXT,
        filters TEXT, total INTEGER, fetched INTEGER, kept INTEGER);
    ''');
    final columns = {for (final r in db.select('PRAGMA table_info(saved_articles)')) r['name'] as String};
    if (!columns.contains('abstract')) db.execute('ALTER TABLE saved_articles ADD COLUMN abstract TEXT');
  }

  final Database db;

  /// Saved PDFs, named Author_Year_Title.pdf.
  final String pdfDir;

  // --- shortlist ---

  List<SavedArticle> saved() =>
      db.select('SELECT * FROM saved_articles ORDER BY cited_by DESC').map(SavedArticle.new).toList();

  SavedArticle? get(String eid) =>
      db.select('SELECT * FROM saved_articles WHERE eid = ?', [eid]).map(SavedArticle.new).firstOrNull;

  Set<String> savedIds() => {for (final r in db.select('SELECT eid FROM saved_articles')) r['eid'] as String};

  void save(Article a) => db.execute('''
      INSERT INTO saved_articles (eid, doi, title, authors, year, journal, issn, eissn, cited_by, open_access, ajg, vhb, added_at, abstract)
      VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(eid) DO UPDATE SET cited_by = excluded.cited_by, ajg = excluded.ajg, vhb = excluded.vhb,
        abstract = COALESCE(excluded.abstract, saved_articles.abstract)''', [
        a.eid, a.doi, a.title, jsonEncode(a.authors), a.year, a.journal, a.issn, a.eissn, a.citedBy,
        a.openAccess ? 1 : 0, a.ajg, a.vhb, DateTime.now().millisecondsSinceEpoch, a.abstract,
      ]);

  void remove(String eid) {
    final a = get(eid);
    db.execute('DELETE FROM saved_articles WHERE eid = ?', [eid]);
    if (a != null && a.hasPdf) File(a.pdfPath!).deleteSync();
  }

  void setNotes(String eid, String notes) => db.execute('UPDATE saved_articles SET notes = ? WHERE eid = ?', [notes, eid]);

  void setMendeley(String eid, String documentId, {required bool withPdf}) => db.execute(
      'UPDATE saved_articles SET mendeley_id = ?, pdf_in_mendeley = max(pdf_in_mendeley, ?) WHERE eid = ?',
      [documentId, withPdf ? 1 : 0, eid]);

  void setAwaiting(String eid, bool waiting) {
    final a = get(eid);
    if (a == null) return;
    db.execute('UPDATE saved_articles SET status = ?, awaiting_since = ? WHERE eid = ?', [
      waiting ? SavedStatus.awaitingPdf.name : (a.hasPdf ? SavedStatus.pdf.name : SavedStatus.shortlisted.name),
      waiting ? DateTime.now().millisecondsSinceEpoch : null,
      eid,
    ]);
  }

  /// Stores [bytes] as the article's PDF (replacing an earlier one) and returns the file.
  Future<File> storePdf(String eid, List<int> bytes) async {
    final a = get(eid)!;
    Directory(pdfDir).createSync(recursive: true);
    var file = File(p.join(pdfDir, a.fileName));
    if (file.existsSync() && a.pdfPath != file.path) {
      file = File(p.join(pdfDir, '${p.basenameWithoutExtension(a.fileName)}_${DateTime.now().millisecondsSinceEpoch}.pdf'));
    }
    await file.writeAsBytes(bytes, flush: true);
    db.execute("UPDATE saved_articles SET pdf_path = ?, status = 'pdf', awaiting_since = NULL WHERE eid = ?", [file.path, eid]);
    return file;
  }

  // --- search history ---

  void logSearch({
    required String keywords,
    required bool raw,
    required String query,
    required Map<String, dynamic> filters,
    required int total,
    required int fetched,
    required int kept,
  }) =>
      db.execute('INSERT INTO searches (ts, keywords, raw, query, filters, total, fetched, kept) VALUES (?,?,?,?,?,?,?,?)', [
        DateTime.now().millisecondsSinceEpoch, keywords, raw ? 1 : 0, query, jsonEncode(filters), total, fetched, kept,
      ]);

  List<SearchLog> searches() => db.select('SELECT * FROM searches ORDER BY ts DESC').map(SearchLog.new).toList();

  void deleteSearch(int id) => db.execute('DELETE FROM searches WHERE id = ?', [id]);

  /// The log as CSV, as the desktop app wrote it.
  String searchesCsv() {
    String esc(Object? v) => '"${'${v ?? ''}'.replaceAll('"', '""')}"';
    final lines = [
      'timestamp,keywords,advanced_query,scopus_query,filters,total_in_scopus,fetched,after_filters',
      for (final s in searches().reversed)
        [s.at.toIso8601String().substring(0, 19), s.keywords, s.raw ? 'yes' : 'no', s.query, s.filtersText, s.total, s.fetched, s.kept]
            .map(esc)
            .join(','),
    ];
    return '${lines.join('\n')}\n';
  }
}
