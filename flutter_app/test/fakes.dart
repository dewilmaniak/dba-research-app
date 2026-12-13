import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dba_research/api/mendeley_auth.dart';
import 'package:dba_research/services/secrets.dart';
import 'package:http/http.dart' as http;

/// Secrets kept in memory instead of the keychain.
class MemorySecrets extends Secrets {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async =>
      (value == null || value.isEmpty) ? values.remove(key) : values[key] = value;
}

final pdfBytes = Uint8List.fromList(utf8.encode('%PDF-1.4 test pdf %%EOF'));

/// A tiny Mendeley: 3 papers (2 + 1 over two pages), nested folders and one PDF behind a storage redirect.
class FakeMendeley extends http.BaseClient {
  final requests = <http.BaseRequest>[];
  Uint8List storedPdf = pdfBytes;

  static final docs = [
    {
      'id': 'd1', 'title': 'Dynamic capabilities', 'year': 2007, 'source': 'Strategic Management Journal',
      'identifiers': {'doi': '10.1/d1'}, 'authors': [{'first_name': 'D.', 'last_name': 'Teece'}],
      'created': '2026-01-01T00:00:00Z', 'read': true, 'tags': ['core'],
    },
    {
      'id': 'd2', 'title': 'Absorptive capacity', 'year': 1990, 'source': 'ASQ',
      'authors': [for (final n in ['Cohen', 'Levinthal', 'X', 'Y']) {'last_name': n}],
      'created': '2026-02-01T00:00:00Z', 'starred': true,
    },
    {'id': 'd3', 'title': 'Unfiled', 'created': '2026-03-01T00:00:00Z'},
  ];

  /// Highlights and notes kept by this Mendeley, by id.
  final annotations = <String, Map<String, dynamic>>{};
  int _next = 1;

  /// Every request fails as if there were no network.
  bool offline = false;

  /// The next write is done, but its answer never arrives.
  bool loseNextAnswer = false;

  /// Document patches received.
  final documentPatches = <String, List<Map<String, dynamic>>>{};

  /// Papers moved to the trash.
  final trashed = <String>{};

  /// Folders made, and papers put in or taken out of folders: (folder, paper).
  final madeFolders = <Map<String, dynamic>>[];
  final addedToFolder = <(String, String)>[];
  final removedFromFolder = <(String, String)>[];

  /// The PDFs this Mendeley has, as the files list gives them.
  final files = <Map<String, dynamic>>[
    {'id': 'file1', 'document_id': 'd1', 'file_name': 'teece.pdf', 'filehash': 'abc123',
     'size': pdfBytes.length, 'created': '2026-01-01T00:00:00Z'},
  ];

  /// Someone changes a note in Mendeley itself.
  void editElsewhere(String id, String text) =>
      annotations[id] = {...annotations[id]!, 'text': text, 'last_modified': 'elsewhere-${_next++}'};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (offline) throw const SocketException('offline');
    requests.add(request);
    final u = request.url;
    http.StreamedResponse json(Object body, {Map<String, String> headers = const {}, int status = 200}) =>
        http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(body))), status, headers: headers);
    Map<String, dynamic> body() => (jsonDecode((request as http.Request).body) as Map).cast<String, dynamic>();
    http.StreamedResponse written(http.StreamedResponse r) {
      if (loseNextAnswer) {
        loseNextAnswer = false;
        throw const SocketException('answer lost');
      }
      return r;
    }

    if (u.path == '/annotations') {
      if (request.method == 'POST') {
        final id = 'a${_next++}';
        final made = {...body(), 'id': id, 'last_modified': 'm${_next++}', 'profile_id': 'me'};
        annotations[id] = made;
        return written(json(made, status: 201));
      }
      final doc = u.queryParameters['document_id'];
      return json([for (final a in annotations.values) if (doc == null || a['document_id'] == doc) a]);
    }
    if (u.path.startsWith('/annotations/')) {
      final id = u.pathSegments.last;
      final a = annotations[id];
      if (a == null) return json({'message': 'not found'}, status: 404);
      switch (request.method) {
        case 'GET':
          return json(a);
        case 'PATCH':
          final changed = annotations[id] = {...a, ...body(), 'last_modified': 'm${_next++}'};
          return written(json(changed));
        case 'DELETE':
          annotations.remove(id);
          return written(http.StreamedResponse(const Stream.empty(), 204));
      }
    }
    if (request.method == 'PATCH' && u.path.startsWith('/documents/')) {
      final id = u.pathSegments.last;
      if (!docs.any((d) => d['id'] == id)) return json({'message': 'not found'}, status: 404);
      documentPatches.putIfAbsent(id, () => []).add(body());
      return written(json({...docs.firstWhere((d) => d['id'] == id), ...body()}));
    }

    if (request.method == 'POST' && u.path.startsWith('/documents/') && u.path.endsWith('/trash')) {
      final id = u.pathSegments[1];
      if (!docs.any((d) => d['id'] == id)) return json({'message': 'not found'}, status: 404);
      trashed.add(id);
      return written(http.StreamedResponse(const Stream.empty(), 204));
    }
    if (u.path.startsWith('/files/') && request.method == 'DELETE') {
      final before = files.length;
      files.removeWhere((f) => f['id'] == u.pathSegments.last);
      return http.StreamedResponse(const Stream.empty(), files.length < before ? 204 : 404);
    }
    if (u.path == '/folders' && request.method == 'POST') {
      final made = {...body(), 'id': 'f${_next++}'};
      madeFolders.add(made);
      return written(json(made, status: 201));
    }
    if (u.pathSegments.length == 3 && u.pathSegments[0] == 'folders' && u.pathSegments[2] == 'documents' &&
        request.method == 'POST') {
      addedToFolder.add((u.pathSegments[1], body()['id'] as String));
      return written(http.StreamedResponse(const Stream.empty(), 201));
    }
    if (u.pathSegments.length == 4 && u.pathSegments[0] == 'folders' && request.method == 'DELETE') {
      removedFromFolder.add((u.pathSegments[1], u.pathSegments[3]));
      return written(http.StreamedResponse(const Stream.empty(), 204));
    }
    if (u.host == 's3.example.com') return http.StreamedResponse(Stream.value(storedPdf), 200);
    switch (u.path) {
      case '/oauth/token':
        return json({'access_token': 'fresh-token', 'refresh_token': 'refresh-2', 'expires_in': 3600});
      case '/documents':
        if (u.queryParameters['page'] == '2') return json(docs.sublist(2));
        return json(docs.sublist(0, 2), headers: {
          'link': '<https://api.mendeley.com/documents?page=2&limit=500&view=all>; rel="next"',
        });
      case '/folders':
        return json([
          {'id': 'f-top', 'name': 'Thesis'},
          {'id': 'f-sub', 'name': 'Chapter 2', 'parent_id': 'f-top'},
        ]);
      case '/folders/f-top/documents':
        return json([{'id': 'd1'}]);
      case '/folders/f-sub/documents':
        return json([{'id': 'd1'}, {'id': 'd2'}]);
      case '/files':
        if (request.method == 'POST') {
          final doc = RegExp(r'/documents/([^>]+)>').firstMatch(request.headers['Link'] ?? '')![1]!;
          final name = RegExp(r'filename="([^"]*)"').firstMatch(request.headers['Content-Disposition'] ?? '')![1]!;
          final made = {'id': 'upload${_next++}', 'document_id': doc, 'file_name': name,
              'filehash': 'h${_next++}', 'size': (request as http.Request).bodyBytes.length, 'created': '2026-12-12T00:00:00Z'};
          files.add(made);
          return json(made, status: 201);
        }
        return json(files);
      case '/files/file1':
        return http.StreamedResponse(const Stream.empty(), 303,
            headers: {'location': 'https://s3.example.com/bucket/file1?sig=x'}, isRedirect: true);
    }
    return http.StreamedResponse(const Stream.empty(), 404);
  }
}

Future<MemorySecrets> signedInSecrets({DateTime? expires}) async {
  final s = MemorySecrets();
  await s.write(Secrets.mendeleyClientId, 'id');
  await s.write(Secrets.mendeleyClientSecret, 'secret');
  await s.write(
      Secrets.mendeleyToken,
      jsonEncode(MendeleyToken('secret-token', 'refresh-1', expires ?? DateTime.now().add(const Duration(hours: 1)))
          .toJson()));
  return s;
}
