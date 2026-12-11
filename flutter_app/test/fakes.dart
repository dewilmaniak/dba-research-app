import 'dart:convert';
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

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final u = request.url;
    http.StreamedResponse json(Object body, {Map<String, String> headers = const {}}) =>
        http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(body))), 200, headers: headers);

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
        return json([
          {'id': 'file1', 'document_id': 'd1', 'file_name': 'teece.pdf', 'filehash': 'abc123',
           'size': storedPdf.length, 'created': '2026-01-01T00:00:00Z'},
        ]);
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
