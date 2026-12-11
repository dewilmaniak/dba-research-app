import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../api/mendeley_client.dart';
import '../api/mendeley_errors.dart';

/// A paper of the Mendeley library, as shown in the list.
class Paper {
  Paper(this.doc, this.files);

  /// Mendeley's own JSON for the paper.
  final Map<String, dynamic> doc;
  final List<MendeleyFile> files;

  String get id => doc['id'] as String;
  String get title => (doc['title'] as String?)?.trim().isNotEmpty == true ? doc['title'] as String : 'Untitled';
  int? get year => (doc['year'] as num?)?.toInt();
  String? get source => doc['source'] as String?;
  String? get abstract => doc['abstract'] as String?;
  bool get read => doc['read'] == true;
  bool get starred => doc['starred'] == true;
  String get created => (doc['created'] as String?) ?? '';
  Map<String, dynamic> get identifiers => (doc['identifiers'] as Map?)?.cast<String, dynamic>() ?? const {};
  String? get doi => identifiers['doi'] as String?;
  List<String> get tags => [for (final t in (doc['tags'] as List?) ?? const []) '$t'];

  /// "Teece, Pisano" or "Cohen et al." for more than three authors.
  String get authorsShort {
    final names = [
      for (final a in (doc['authors'] as List?) ?? const [])
        ((a as Map)['last_name'] ?? a['first_name'] ?? '').toString(),
    ].where((n) => n.isNotEmpty).toList();
    return names.length > 3 ? '${names.first} et al.' : names.join(', ');
  }

  bool matches(String query) {
    final q = query.toLowerCase().trim();
    if (q.isEmpty) return true;
    return [title, authorsShort, source ?? '', '${year ?? ''}', ...tags].join(' ').toLowerCase().contains(q);
  }
}

class MendeleyFile {
  MendeleyFile({required this.id, required this.documentId, this.fileName, this.filehash, this.size});

  final String id;
  final String documentId;
  final String? fileName;
  final String? filehash;
  final int? size;
}

class Folder {
  Folder(this.id, this.name, this.count, this.children);

  final String id;
  final String name;

  /// Papers in this folder and all its subfolders, each counted once.
  final int count;
  final List<Folder> children;
}

class SyncResult {
  SyncResult(this.documents, this.folders, this.files);
  final int documents, folders, files;
}

/// The offline copy of the Mendeley library (SQLite). Mendeley holds the master copy.
class LibraryDb {
  LibraryDb(this.db, this.pdfDir) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS m_documents (id TEXT PRIMARY KEY, data TEXT NOT NULL, created TEXT);
      CREATE TABLE IF NOT EXISTS m_folders (id TEXT PRIMARY KEY, name TEXT, parent_id TEXT);
      CREATE TABLE IF NOT EXISTS m_folder_docs (folder_id TEXT, document_id TEXT, PRIMARY KEY (folder_id, document_id));
      CREATE TABLE IF NOT EXISTS m_files (id TEXT PRIMARY KEY, document_id TEXT, file_name TEXT, filehash TEXT,
                                          size INTEGER, created TEXT);
      CREATE INDEX IF NOT EXISTS idx_m_files_doc ON m_files(document_id);
      CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY, value TEXT);
      CREATE TABLE IF NOT EXISTS journal_metrics (issn TEXT PRIMARY KEY, citescore REAL, fetched_at TEXT);
    ''');
  }

  /// CiteScore cached for 30 days (null value = Scopus has none). Returns (found, value).
  (bool, double?) cachedCiteScore(String issn) {
    final r = db.select('SELECT citescore, fetched_at FROM journal_metrics WHERE issn = ?', [issn]);
    if (r.isEmpty) return (false, null);
    final at = DateTime.tryParse(r.first['fetched_at'] as String);
    if (at == null || DateTime.now().difference(at).inDays > 30) return (false, null);
    return (true, (r.first['citescore'] as num?)?.toDouble());
  }

  void cacheCiteScore(String issn, double? value) => db.execute(
      'INSERT OR REPLACE INTO journal_metrics VALUES (?, ?, ?)', [issn, value, DateTime.now().toIso8601String()]);

  factory LibraryDb.open(String dir) {
    Directory(dir).createSync(recursive: true);
    return LibraryDb(sqlite3.open(p.join(dir, 'library.sqlite3')), p.join(dir, 'mendeley-files'));
  }

  final Database db;

  /// Where downloaded PDFs are kept, named by Mendeley's file hash.
  final String pdfDir;

  DateTime? get lastSync {
    final r = db.select("SELECT value FROM kv WHERE key = 'last_sync'");
    return r.isEmpty ? null : DateTime.tryParse(r.first['value'] as String);
  }

  /// Fetch the whole library (personal libraries are small) and replace the local copy at once.
  Future<SyncResult> sync(MendeleyClient client) async {
    final docs = await client.documents();
    final folders = await client.folders();
    final members = <(String, String)>[];
    for (final f in folders) {
      for (final d in await client.folderDocumentIds(f['id'] as String)) {
        members.add((f['id'] as String, d));
      }
    }
    final files = await client.files();

    db.execute('BEGIN');
    try {
      for (final t in ['m_documents', 'm_folders', 'm_folder_docs', 'm_files']) {
        db.execute('DELETE FROM $t');
      }
      final insDoc = db.prepare('INSERT INTO m_documents VALUES (?, ?, ?)');
      for (final d in docs) {
        insDoc.execute([d['id'], jsonEncode(d), d['created']]);
      }
      insDoc.close();
      final insFolder = db.prepare('INSERT INTO m_folders VALUES (?, ?, ?)');
      for (final f in folders) {
        insFolder.execute([f['id'], f['name'], f['parent_id']]);
      }
      insFolder.close();
      final insMember = db.prepare('INSERT OR IGNORE INTO m_folder_docs VALUES (?, ?)');
      for (final (folder, doc) in members) {
        insMember.execute([folder, doc]);
      }
      insMember.close();
      final insFile = db.prepare('INSERT INTO m_files VALUES (?, ?, ?, ?, ?, ?)');
      for (final f in files) {
        insFile.execute([f['id'], f['document_id'], f['file_name'], f['filehash'], f['size'], f['created']]);
      }
      insFile.close();
      db.execute("INSERT OR REPLACE INTO kv VALUES ('last_sync', ?)", [DateTime.now().toIso8601String()]);
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return SyncResult(docs.length, folders.length, files.length);
  }

  /// Forget the local copy (after signing out). Downloaded PDFs stay; they are named by hash.
  void clear() {
    for (final t in ['m_documents', 'm_folders', 'm_folder_docs', 'm_files']) {
      db.execute('DELETE FROM $t');
    }
    db.execute("DELETE FROM kv WHERE key = 'last_sync'");
  }

  List<Folder> folderTree() {
    final rows = db.select('SELECT id, name, parent_id FROM m_folders ORDER BY name COLLATE NOCASE');
    final members = <String, Set<String>>{};
    for (final r in db.select('SELECT folder_id, document_id FROM m_folder_docs')) {
      members.putIfAbsent(r['folder_id'] as String, () => {}).add(r['document_id'] as String);
    }
    final ids = {for (final r in rows) r['id'] as String};
    final children = <String?, List<Row>>{};
    for (final r in rows) {
      final parent = ids.contains(r['parent_id']) ? r['parent_id'] as String : null;
      children.putIfAbsent(parent, () => []).add(r);
    }

    (Folder, Set<String>) build(Row r, Set<String> path) {
      final id = r['id'] as String;
      final papers = {...?members[id]};
      final kids = <Folder>[];
      for (final c in children[id] ?? const <Row>[]) {
        if (path.contains(c['id'])) continue; // a broken parent loop
        final (node, sub) = build(c, {...path, c['id'] as String});
        kids.add(node);
        papers.addAll(sub);
      }
      return (Folder(id, (r['name'] as String?) ?? '', papers.length, kids), papers);
    }

    return [for (final r in children[null] ?? const <Row>[]) build(r, {r['id'] as String}).$1];
  }

  Set<String> _withSubfolders(String folderId) {
    final rows = db.select('SELECT id, parent_id FROM m_folders');
    final found = {folderId};
    var frontier = [folderId];
    while (frontier.isNotEmpty) {
      final next = <String>[];
      for (final r in rows) {
        if (frontier.contains(r['parent_id']) && found.add(r['id'] as String)) next.add(r['id'] as String);
      }
      frontier = next;
    }
    return found;
  }

  /// Papers, most recently added first; a folder includes its subfolders.
  List<Paper> papers({String? folderId}) {
    final ResultSet rows;
    if (folderId == null) {
      rows = db.select('SELECT data FROM m_documents ORDER BY created DESC');
    } else {
      final ids = _withSubfolders(folderId).toList();
      rows = db.select(
          'SELECT data FROM m_documents WHERE id IN (SELECT document_id FROM m_folder_docs '
          'WHERE folder_id IN (${List.filled(ids.length, '?').join(',')})) ORDER BY created DESC',
          ids);
    }
    final files = <String, List<MendeleyFile>>{};
    for (final r in db.select('SELECT * FROM m_files ORDER BY created')) {
      files.putIfAbsent(r['document_id'] as String, () => []).add(MendeleyFile(
            id: r['id'] as String,
            documentId: r['document_id'] as String,
            fileName: r['file_name'] as String?,
            filehash: r['filehash'] as String?,
            size: r['size'] as int?,
          ));
    }
    return [
      for (final r in rows)
        () {
          final doc = (jsonDecode(r['data'] as String) as Map).cast<String, dynamic>();
          return Paper(doc, files[doc['id']] ?? const []);
        }(),
    ];
  }

  File pdfFile(MendeleyFile f) => File(p.join(pdfDir, '${f.filehash ?? f.id}.pdf'));

  bool hasPdf(MendeleyFile f) => pdfFile(f).existsSync();

  /// Files whose PDF is not on this device yet.
  List<MendeleyFile> missingPdfs() => [
        for (final r in db.select('SELECT id, document_id, file_name, filehash, size FROM m_files'))
          MendeleyFile(
            id: r['id'] as String,
            documentId: r['document_id'] as String,
            fileName: r['file_name'] as String?,
            filehash: r['filehash'] as String?,
            size: r['size'] as int?,
          ),
      ].where((f) => !hasPdf(f)).toList();

  /// The PDF on this device, downloaded from Mendeley the first time.
  Future<File> ensurePdf(MendeleyClient client, MendeleyFile f) async {
    final file = pdfFile(f);
    if (file.existsSync()) return file;
    final Uint8List data;
    try {
      data = await client.downloadFile(f.id, size: f.size);
    } on Offline {
      throw const Offline('This PDF is not on this device yet. Open it once while online, '
          'or turn on “Keep all Mendeley PDFs on this device” in Settings.');
    }
    await file.parent.create(recursive: true);
    final part = File('${file.path}.part');
    await part.writeAsBytes(data, flush: true);
    return part.rename(file.path);
  }
}
