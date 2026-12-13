import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../api/mendeley_client.dart';
import '../api/mendeley_errors.dart';
import 'annotations.dart';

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
      CREATE TABLE IF NOT EXISTS m_annotations (id TEXT PRIMARY KEY, document_id TEXT, data TEXT NOT NULL);
      CREATE INDEX IF NOT EXISTS idx_m_annotations_doc ON m_annotations(document_id);
      CREATE TABLE IF NOT EXISTS outbox (seq INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL,
                                         target TEXT NOT NULL, body TEXT NOT NULL, tries INTEGER NOT NULL DEFAULT 0);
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

  /// Send the changes made on this device, then fetch the whole library (personal libraries are
  /// small) and replace the local copy at once. Nothing is fetched while changes are still waiting,
  /// so a change is never overwritten by the older copy in Mendeley.
  Future<SyncResult> sync(MendeleyClient client) async {
    await push(client);
    final docs = await client.documents();
    final folders = await client.folders();
    final members = <(String, String)>[];
    for (final f in folders) {
      for (final d in await client.folderDocumentIds(f['id'] as String)) {
        members.add((f['id'] as String, d));
      }
    }
    final files = await client.files();
    final annotations = await client.annotations();

    // a change made while fetching: keep the local copy; the next sync sends it and fetches again
    if (pendingCount > 0) return SyncResult(docs.length, folders.length, files.length);
    db.execute('BEGIN');
    try {
      for (final t in _mirrored) {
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
      final insNote = db.prepare('INSERT OR REPLACE INTO m_annotations VALUES (?, ?, ?)');
      for (final a in annotations) {
        insNote.execute([a['id'], a['document_id'], jsonEncode(a)]);
      }
      insNote.close();
      db.execute("INSERT OR REPLACE INTO kv VALUES ('last_sync', ?)", [DateTime.now().toIso8601String()]);
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return SyncResult(docs.length, folders.length, files.length);
  }

  static const _mirrored = ['m_documents', 'm_folders', 'm_folder_docs', 'm_files', 'm_annotations'];

  /// Forget the local copy and any unsent changes (after signing out). Downloaded PDFs stay; they
  /// are named by hash.
  void clear() {
    for (final t in [..._mirrored, 'outbox']) {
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

  /// Puts [bytes] in place of [paper]'s PDF(s) in Mendeley: the new one is uploaded first, so
  /// the paper is never left without one, then the old ones are removed there and on this
  /// device. Highlights stay with the old file in Mendeley but no longer show.
  Future<void> replacePdf(MendeleyClient client, Paper paper, List<int> bytes, String fileName) async {
    final old = [...paper.files];
    await client.attachFile(paper.id, bytes, fileName);
    for (final f in old) {
      try {
        await client.deleteFile(f.id);
      } on MendeleyException catch (e) {
        if (e.status != 404) rethrow; // already gone
      }
      final local = pdfFile(f);
      if (local.existsSync()) local.deleteSync();
    }
  }

  /// Removes [paper]'s PDF(s) in Mendeley and on this device; the paper itself stays.
  /// Highlights stay with the file in Mendeley's records but no longer show.
  Future<void> removePdf(MendeleyClient client, Paper paper) async {
    for (final f in [...paper.files]) {
      try {
        await client.deleteFile(f.id);
      } on MendeleyException catch (e) {
        if (e.status != 404) rethrow; // already gone
      }
      final local = pdfFile(f);
      if (local.existsSync()) local.deleteSync();
    }
  }

  // --- highlights and notes ---

  List<Annotation> annotations(String documentId) => [
        for (final r in db.select('SELECT data FROM m_annotations WHERE document_id = ? ORDER BY rowid', [documentId]))
          Annotation((jsonDecode(r['data'] as String) as Map).cast<String, dynamic>()),
      ];

  /// Number of highlights and notes per paper, for the list.
  Map<String, int> annotationCounts() => {
        for (final r in db.select('SELECT document_id, COUNT(*) AS n FROM m_annotations GROUP BY document_id'))
          r['document_id'] as String: r['n'] as int,
      };

  Annotation? annotation(String id) {
    final r = db.select('SELECT data FROM m_annotations WHERE id = ?', [id]);
    return r.isEmpty ? null : Annotation((jsonDecode(r.first['data'] as String) as Map).cast<String, dynamic>());
  }

  void _putAnnotation(Map<String, dynamic> data) => db.execute(
      'INSERT OR REPLACE INTO m_annotations VALUES (?, ?, ?)', [data['id'], data['document_id'], jsonEncode(data)]);

  int _localIds = 0;

  /// A new highlight or note: kept here at once and sent to Mendeley by the next sync.
  /// [data] is in Mendeley's shape, without an id.
  Annotation addAnnotation(Map<String, dynamic> data) {
    final id = '$localIdPrefix${DateTime.now().microsecondsSinceEpoch}-${_localIds++}';
    final now = DateTime.now().toUtc().toIso8601String();
    final full = {...data, 'id': id, 'privacy_level': data['privacy_level'] ?? 'private', 'created': now, 'last_modified': now};
    db.execute('BEGIN');
    try {
      _putAnnotation(full);
      _enqueue(OutboxKind.createAnnotation, id, _sendable(full));
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return Annotation(full);
  }

  /// Changes some fields of a highlight or note ([patch] in Mendeley's shape, e.g. text or colour).
  void updateAnnotation(String id, Map<String, dynamic> patch) {
    final old = annotation(id);
    if (old == null) return;
    db.execute('BEGIN');
    try {
      _putAnnotation({...old.data, ...patch, 'last_modified': DateTime.now().toUtc().toIso8601String()});
      final pending = _pendingFor(id);
      final create = pending.where((e) => e.kind == OutboxKind.createAnnotation).firstOrNull;
      final update = pending.where((e) => e.kind == OutboxKind.updateAnnotation).firstOrNull;
      if (create != null && create.tries == 0) {
        _setBody(create.seq, {...create.body, ...patch}); // not in Mendeley yet: send it as it is now
      } else if (update != null) {
        _setBody(update.seq, {...update.body, 'patch': {...(update.body['patch'] as Map), ...patch}});
      } else {
        // what Mendeley had when the change was made, to notice a note changed there too
        _enqueue(OutboxKind.updateAnnotation, id, {'patch': patch, 'base_text': old.text, 'base_modified': old.lastModified});
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  void deleteAnnotation(String id) {
    db.execute('BEGIN');
    try {
      db.execute('DELETE FROM m_annotations WHERE id = ?', [id]);
      final pending = _pendingFor(id);
      final created = pending.any((e) => e.kind == OutboxKind.createAnnotation && e.tries == 0);
      db.execute('DELETE FROM outbox WHERE target = ?', [id]);
      // made here and never sent: nothing to delete in Mendeley. Sent but unanswered: the delete
      // finds it there by its content first.
      if (!created) {
        final sent = pending.where((e) => e.kind == OutboxKind.createAnnotation).firstOrNull;
        _enqueue(OutboxKind.deleteAnnotation, id, sent == null ? const {} : {'unconfirmed': sent.body});
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  // --- paper details (read, starred, …) ---

  void updateDocument(String id, Map<String, dynamic> patch) {
    final r = db.select('SELECT data FROM m_documents WHERE id = ?', [id]);
    if (r.isEmpty) return;
    final doc = (jsonDecode(r.first['data'] as String) as Map).cast<String, dynamic>();
    db.execute('BEGIN');
    try {
      db.execute('UPDATE m_documents SET data = ? WHERE id = ?', [jsonEncode({...doc, ...patch}), id]);
      final update = _pendingFor(id).where((e) => e.kind == OutboxKind.updateDocument).firstOrNull;
      if (update != null) {
        _setBody(update.seq, {...update.body, ...patch});
      } else {
        _enqueue(OutboxKind.updateDocument, id, patch);
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  Paper? paper(String id) => papers().where((p) => p.id == id).firstOrNull;

  /// Moves a paper to Mendeley's trash: gone from this device at once (with its PDFs, highlights
  /// and waiting changes), sent with the next sync. Mendeley keeps it in its trash.
  void trashDocument(String id) {
    final p = paper(id);
    if (p == null) return;
    final notes = [for (final r in db.select('SELECT id FROM m_annotations WHERE document_id = ?', [id])) r['id'] as String];
    db.execute('BEGIN');
    try {
      for (final target in [id, ...notes]) {
        db.execute('DELETE FROM outbox WHERE target = ?', [target]);
      }
      db.execute('DELETE FROM m_annotations WHERE document_id = ?', [id]);
      db.execute('DELETE FROM m_files WHERE document_id = ?', [id]);
      db.execute('DELETE FROM m_folder_docs WHERE document_id = ?', [id]);
      db.execute('DELETE FROM m_documents WHERE id = ?', [id]);
      _enqueue(OutboxKind.trashDocument, id, const {});
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    for (final f in p.files) {
      final local = pdfFile(f);
      if (local.existsSync()) local.deleteSync();
    }
  }

  // --- folders ---

  /// Every folder, flat, with its path ("Thesis › Chapter 2"), sorted by path.
  List<(String id, String path)> folderPaths() {
    final rows = db.select('SELECT id, name, parent_id FROM m_folders');
    final byId = {for (final r in rows) r['id'] as String: r};
    String path(String id, [int depth = 0]) {
      final r = byId[id]!;
      final parent = r['parent_id'] as String?;
      final name = r['name'] as String;
      return parent != null && byId.containsKey(parent) && depth < 10 ? '${path(parent, depth + 1)} › $name' : name;
    }

    return [for (final id in byId.keys) (id, path(id))]..sort((a, b) => a.$2.toLowerCase().compareTo(b.$2.toLowerCase()));
  }

  /// The folders [documentId] is in.
  Set<String> foldersOf(String documentId) => {
        for (final r in db.select('SELECT folder_id FROM m_folder_docs WHERE document_id = ?', [documentId]))
          r['folder_id'] as String,
      };

  /// A new folder: here at once, made in Mendeley by the next sync. Returns its (local) id.
  String createFolder(String name, {String? parentId}) {
    final id = '$localIdPrefix${DateTime.now().microsecondsSinceEpoch}-${_localIds++}';
    db.execute('BEGIN');
    try {
      db.execute('INSERT INTO m_folders VALUES (?, ?, ?)', [id, name.trim(), parentId]);
      _enqueue(OutboxKind.createFolder, id, {'name': name.trim(), 'parent_id': ?parentId});
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return id;
  }

  /// Puts a paper in a folder or takes it out; sent by the next sync. A change that undoes one
  /// still waiting just drops that one.
  void setInFolder(String documentId, String folderId, bool inFolder) {
    if (foldersOf(documentId).contains(folderId) == inFolder) return;
    final opposite = inFolder ? OutboxKind.removeFromFolder : OutboxKind.addToFolder;
    db.execute('BEGIN');
    try {
      if (inFolder) {
        db.execute('INSERT OR IGNORE INTO m_folder_docs VALUES (?, ?)', [folderId, documentId]);
      } else {
        db.execute('DELETE FROM m_folder_docs WHERE folder_id = ? AND document_id = ?', [folderId, documentId]);
      }
      final undo = _pendingFor(documentId).where((e) => e.kind == opposite && e.body['folder'] == folderId && e.tries == 0);
      if (undo.isNotEmpty) {
        _done(undo.first.seq);
      } else {
        _enqueue(inFolder ? OutboxKind.addToFolder : OutboxKind.removeFromFolder, documentId, {'folder': folderId});
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  // --- the outbox ---

  int get pendingCount => db.select('SELECT COUNT(*) AS n FROM outbox').first['n'] as int;

  List<OutboxEntry> pending() => [for (final r in db.select('SELECT * FROM outbox ORDER BY seq')) _entry(r)];

  List<OutboxEntry> _pendingFor(String target) =>
      [for (final r in db.select('SELECT * FROM outbox WHERE target = ? ORDER BY seq', [target])) _entry(r)];

  OutboxEntry _entry(Row r) => OutboxEntry(r['seq'] as int, OutboxKind.values.byName(r['kind'] as String),
      r['target'] as String, (jsonDecode(r['body'] as String) as Map).cast<String, dynamic>(), r['tries'] as int);

  void _enqueue(OutboxKind kind, String target, Map<String, dynamic> body) =>
      db.execute('INSERT INTO outbox (kind, target, body) VALUES (?, ?, ?)', [kind.name, target, jsonEncode(body)]);

  void _setBody(int seq, Map<String, dynamic> body) =>
      db.execute('UPDATE outbox SET body = ? WHERE seq = ?', [jsonEncode(body), seq]);

  void _done(int seq) => db.execute('DELETE FROM outbox WHERE seq = ?', [seq]);

  static Map<String, dynamic> _sendable(Map<String, dynamic> a) =>
      {...a}..removeWhere((k, _) => const {'id', 'created', 'last_modified', 'profile_id'}.contains(k));

  /// Sends the waiting changes in the order they were made. Stops (and throws) when Mendeley cannot
  /// be reached; a change Mendeley refuses for good is dropped so it cannot block the others.
  /// Returns how many were sent.
  Future<int> push(MendeleyClient client) async {
    var sent = 0;
    for (final first in pending()) {
      // read again: an earlier step may have sent, renamed or dropped it
      final rows = db.select('SELECT * FROM outbox WHERE seq = ?', [first.seq]);
      if (rows.isEmpty) continue;
      final e = _entry(rows.first);
      // counted before sending: if the answer is lost, the next try looks in Mendeley first
      db.execute('UPDATE outbox SET tries = tries + 1 WHERE seq = ?', [e.seq]);
      try {
        await _send(client, e);
        sent++;
      } on MendeleyException catch (x) {
        if (x is Offline || x is NotSignedIn || x.status == null || x.status! >= 500 || x.status == 429) rethrow;
        _done(e.seq); // 4xx: Mendeley will never take it
      }
    }
    return sent;
  }

  Future<void> _send(MendeleyClient client, OutboxEntry e) async {
    switch (e.kind) {
      case OutboxKind.createAnnotation:
        final docId = e.body['document_id'] as String;
        Map<String, dynamic>? made;
        if (e.tries > 0) made = await _findSame(client, docId, e.body);
        made ??= await client.createAnnotation(e.body);
        db.execute('BEGIN');
        try {
          if (annotation(e.target) != null) {
            db.execute('DELETE FROM m_annotations WHERE id = ?', [e.target]);
            _putAnnotation(made);
          }
          db.execute('UPDATE outbox SET target = ? WHERE target = ?', [made['id'], e.target]);
          _done(e.seq);
          db.execute('COMMIT');
        } catch (_) {
          db.execute('ROLLBACK');
          rethrow;
        }
      case OutboxKind.updateAnnotation:
        final patch = (e.body['patch'] as Map).cast<String, dynamic>();
        final now = await client.annotation(e.target);
        if (now == null) {
          _done(e.seq); // deleted in Mendeley meanwhile
          return;
        }
        final changedThere = patch.containsKey('text') &&
            now['last_modified'] != e.body['base_modified'] &&
            (now['text'] ?? '') != (e.body['base_text'] ?? '') &&
            (now['text'] ?? '') != patch['text'];
        if (changedThere) {
          // the same note was changed in Mendeley too: keep both, as two notes
          final copy = await client.createAnnotation(_sendable({...now, ...patch}));
          _putAnnotation(copy);
          _putAnnotation(now);
        } else {
          _putAnnotation(await client.updateAnnotation(e.target, patch));
        }
        _done(e.seq);
      case OutboxKind.deleteAnnotation:
        var id = e.target;
        final unconfirmed = e.body['unconfirmed'];
        if (unconfirmed is Map) {
          final found = await _findSame(client, unconfirmed['document_id'] as String, unconfirmed.cast<String, dynamic>());
          if (found == null) {
            _done(e.seq); // it never reached Mendeley
            return;
          }
          id = found['id'] as String;
        }
        try {
          await client.deleteAnnotation(id);
        } on MendeleyException catch (x) {
          if (x.status != 404) rethrow;
        }
        _done(e.seq);
      case OutboxKind.updateDocument:
        try {
          await client.updateDocument(e.target, e.body);
        } on MendeleyException catch (x) {
          if (x.status != 404) rethrow;
        }
        _done(e.seq);
      case OutboxKind.trashDocument:
        try {
          await client.trashDocument(e.target);
        } on MendeleyException catch (x) {
          if (x.status != 404) rethrow; // already gone
        }
        _done(e.seq);
      case OutboxKind.createFolder:
        final name = e.body['name'] as String;
        final parent = e.body['parent_id'] as String?;
        Map<String, dynamic>? made;
        if (e.tries > 0) {
          // the answer to an earlier try may have been lost: look for the folder first
          made = (await client.folders()).where((f) => f['name'] == name && f['parent_id'] == parent).firstOrNull;
        }
        made ??= await client.createFolder(name, parentId: parent);
        final id = made['id'] as String;
        db.execute('BEGIN');
        try {
          // the folder may be known here already (found in Mendeley): then the two become one
          if (db.select('SELECT 1 FROM m_folders WHERE id = ?', [id]).isEmpty) {
            db.execute('UPDATE m_folders SET id = ? WHERE id = ?', [id, e.target]);
          } else {
            db.execute('DELETE FROM m_folders WHERE id = ?', [e.target]);
          }
          db.execute('UPDATE m_folders SET parent_id = ? WHERE parent_id = ?', [id, e.target]);
          db.execute('UPDATE OR IGNORE m_folder_docs SET folder_id = ? WHERE folder_id = ?', [id, e.target]);
          db.execute('DELETE FROM m_folder_docs WHERE folder_id = ?', [e.target]);
          // later changes that name the new folder by its local id
          for (final later in pending()) {
            if (later.body['folder'] == e.target) _setBody(later.seq, {...later.body, 'folder': id});
            if (later.body['parent_id'] == e.target) _setBody(later.seq, {...later.body, 'parent_id': id});
          }
          _done(e.seq);
          db.execute('COMMIT');
        } catch (_) {
          db.execute('ROLLBACK');
          rethrow;
        }
      case OutboxKind.addToFolder:
        await client.addToFolder(e.body['folder'] as String, e.target); // 4xx (e.g. already in it): dropped
        _done(e.seq);
      case OutboxKind.removeFromFolder:
        try {
          await client.removeFromFolder(e.body['folder'] as String, e.target);
        } on MendeleyException catch (x) {
          if (x.status != 404) rethrow; // not in it any more
        }
        _done(e.seq);
    }
  }

  /// The annotation in Mendeley that a create whose answer was lost made, if it got there.
  Future<Map<String, dynamic>?> _findSame(MendeleyClient client, String documentId, Map<String, dynamic> body) async {
    final want = Annotation({...body, 'id': '?'});
    for (final a in await client.annotations(documentId: documentId)) {
      final have = Annotation(a);
      if (have.type == want.type &&
          have.text == want.text &&
          have.boxes.length == want.boxes.length &&
          [for (var i = 0; i < want.boxes.length; i++) have.boxes[i] == want.boxes[i]].every((x) => x)) {
        return a;
      }
    }
    return null;
  }
}
