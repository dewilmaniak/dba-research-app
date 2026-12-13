import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'mendeley_auth.dart';
import 'mendeley_errors.dart';

const docType = 'application/vnd.mendeley-document.1+json';
const folderType = 'application/vnd.mendeley-folder.1+json';
const fileType = 'application/vnd.mendeley-file.1+json';
const annotationType = 'application/vnd.mendeley-annotation.1+json';
const pageSize = 500; // Mendeley's maximum for documents, folders and files
const annotationPageSize = 200; // annotations accept at most 200 per page

/// Access to the signed-in person's Mendeley library.
///
/// Facts about the API that this relies on:
/// - list endpoints page with a `Link: <…>; rel="next"` header;
/// - `GET /files/{id}` answers with a redirect to a storage link (S3), which must be fetched
///   *without* the Mendeley token;
/// - `filehash` is Mendeley's own id for a file, not a plain SHA-1 of the bytes it serves;
/// - some uploaders store a PDF wrapped in a multipart form envelope ([unwrapPdf]);
/// - trashed papers only appear under `/trash`, not under `/documents`.
class MendeleyClient {
  MendeleyClient(this.auth, {http.Client? client}) : _http = client ?? http.Client();

  final MendeleyAuth auth;
  final http.Client _http;

  Future<Map<String, String>> _headers(String accept) async =>
      {'Authorization': 'Bearer ${await auth.accessToken()}', 'Accept': accept, 'User-Agent': userAgent};

  Future<http.Response> _get(Uri url, String accept) async {
    final http.Response r;
    try {
      r = await _http.get(url, headers: await _headers(accept)).timeout(const Duration(seconds: 60));
    } on SocketException {
      throw const Offline();
    } on TimeoutException {
      throw const Offline();
    } on http.ClientException {
      throw const Offline();
    }
    _check(r);
    return r;
  }

  void _check(http.BaseResponse r) {
    if (r.statusCode == 401) throw const NotSignedIn('Mendeley did not accept the login. Please sign in again.');
    if (r.statusCode >= 400) throw MendeleyException('Mendeley error ${r.statusCode}.', status: r.statusCode);
  }

  /// Every item of a list endpoint, following the `rel="next"` links.
  Future<List<Map<String, dynamic>>> all(String path, String accept,
      [Map<String, String> params = const {}, int limit = pageSize]) async {
    final out = <Map<String, dynamic>>[];
    Uri? url = Uri.parse('$mendeleyApi$path').replace(queryParameters: {'limit': '$limit', ...params});
    while (url != null) {
      final r = await _get(url, accept);
      out.addAll((jsonDecode(utf8.decode(r.bodyBytes)) as List).cast<Map<String, dynamic>>());
      final next = nextLink(r.headers['link']);
      url = next == null ? null : Uri.parse(next);
    }
    return out;
  }

  /// The signed-in account's name and e-mail ("Dennis Wilsmann · d@…"), to see which library this is.
  Future<String?> me() async {
    final r = await _get(Uri.parse('$mendeleyApi/profiles/me'), 'application/vnd.mendeley-profiles.1+json');
    final j = (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast<String, dynamic>();
    final name = (j['display_name'] as String?) ?? [j['first_name'], j['last_name']].whereType<String>().join(' ');
    final email = j['email'] as String?;
    final parts = [if (name.trim().isNotEmpty) name.trim(), ?email];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Future<List<Map<String, dynamic>>> documents() => all('/documents', docType, {'view': 'all'});
  Future<List<Map<String, dynamic>>> folders() => all('/folders', folderType);
  Future<List<String>> folderDocumentIds(String folderId) async =>
      [for (final d in await all('/folders/$folderId/documents', docType)) d['id'] as String];
  Future<List<Map<String, dynamic>>> files() => all('/files', fileType);

  /// Every highlight and note of the library, or only those of [documentId].
  Future<List<Map<String, dynamic>>> annotations({String? documentId}) => all('/annotations', annotationType,
      {'document_id': ?documentId}, annotationPageSize);

  /// One annotation, or null when it is gone.
  Future<Map<String, dynamic>?> annotation(String id) async {
    try {
      final r = await _get(Uri.parse('$mendeleyApi/annotations/$id'), annotationType);
      return (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast<String, dynamic>();
    } on MendeleyException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> createAnnotation(Map<String, dynamic> body) async {
    final r = await _send('POST', '/annotations',
        headers: {'Content-Type': annotationType, 'Accept': annotationType}, body: body);
    return (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> updateAnnotation(String id, Map<String, dynamic> patch) async {
    final r = await _send('PATCH', '/annotations/$id',
        headers: {'Content-Type': annotationType, 'Accept': annotationType}, body: patch);
    return (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast<String, dynamic>();
  }

  Future<void> deleteAnnotation(String id) => _send('DELETE', '/annotations/$id');

  Future<void> updateDocument(String id, Map<String, dynamic> patch) =>
      _send('PATCH', '/documents/$id', headers: {'Content-Type': docType, 'Accept': docType}, body: patch);

  /// Moves a paper to Mendeley's trash, where it can still be restored.
  Future<void> trashDocument(String id) => _send('POST', '/documents/$id/trash');

  Future<http.Response> _send(String method, String path, {Map<String, String> headers = const {}, Object? body}) async {
    final req = http.Request(method, Uri.parse('$mendeleyApi$path'))
      ..headers.addAll({'Authorization': 'Bearer ${await auth.accessToken()}', 'User-Agent': userAgent, ...headers});
    if (body is List<int>) {
      req.bodyBytes = body; // raw file bytes, never a form upload (Mendeley would keep the envelope)
    } else if (body != null) {
      req.body = jsonEncode(body);
    }
    try {
      final r = await http.Response.fromStream(await _http.send(req).timeout(const Duration(minutes: 2)));
      _check(r);
      return r;
    } on SocketException {
      throw const Offline();
    } on TimeoutException {
      throw const Offline();
    } on http.ClientException {
      throw const Offline();
    }
  }

  /// The richer Mendeley catalogue record for a DOI (abstract, all authors), if there is one.
  Future<Map<String, dynamic>?> catalogByDoi(String doi) async {
    try {
      final r = await _get(Uri.parse('$mendeleyApi/catalog').replace(queryParameters: {'doi': doi, 'view': 'bib'}), docType);
      final list = jsonDecode(utf8.decode(r.bodyBytes)) as List;
      return list.isEmpty ? null : (list.first as Map).cast<String, dynamic>();
    } on MendeleyException catch (e) {
      if (e is NotSignedIn || e is Offline) rethrow;
      return null; // not in the catalogue
    }
  }

  Future<Map<String, dynamic>> createDocument(Map<String, dynamic> body) async {
    final r = await _send('POST', '/documents', headers: {'Content-Type': docType, 'Accept': docType}, body: body);
    return (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast<String, dynamic>();
  }

  /// Removes a PDF from its paper in Mendeley.
  Future<void> deleteFile(String fileId) => _send('DELETE', '/files/$fileId');

  Future<void> attachFile(String documentId, List<int> pdf, String fileName) => _send('POST', '/files',
      headers: {
        'Content-Type': 'application/pdf',
        'Content-Disposition': 'attachment; filename="${fileName.replaceAll('"', '')}"',
        'Link': '<$mendeleyApi/documents/$documentId>; rel="document"',
        'Accept': fileType,
      },
      body: pdf);

  /// The id of the top-level folder [name], made if it does not exist yet.
  Future<String> folderId(String name) async {
    for (final f in await folders()) {
      if (f['name'] == name && f['parent_id'] == null) return f['id'] as String;
    }
    final r = await _send('POST', '/folders',
        headers: {'Content-Type': folderType, 'Accept': folderType}, body: {'name': name});
    return (jsonDecode(utf8.decode(r.bodyBytes)) as Map)['id'] as String;
  }

  Future<void> addToFolder(String folderId, String documentId) =>
      _send('POST', '/folders/$folderId/documents', headers: {'Content-Type': docType}, body: {'id': documentId});

  /// Takes a paper out of a folder (the paper itself stays in the library).
  Future<void> removeFromFolder(String folderId, String documentId) =>
      _send('DELETE', '/folders/$folderId/documents/$documentId');

  /// A new folder, inside [parentId] if given; its Mendeley JSON.
  Future<Map<String, dynamic>> createFolder(String name, {String? parentId}) async {
    final r = await _send('POST', '/folders',
        headers: {'Content-Type': folderType, 'Accept': folderType}, body: {'name': name, 'parent_id': ?parentId});
    return (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast<String, dynamic>();
  }

  /// The PDF bytes of a Mendeley file, checked against its expected [size].
  Future<Uint8List> downloadFile(String fileId, {int? size}) async {
    final req = http.Request('GET', Uri.parse('$mendeleyApi/files/$fileId'))
      ..followRedirects = false
      ..headers.addAll(await _headers('application/pdf'));
    http.StreamedResponse r;
    try {
      r = await _http.send(req).timeout(const Duration(seconds: 60));
      final location = r.headers['location'];
      if (r.isRedirect || (r.statusCode >= 300 && r.statusCode < 400 && location != null)) {
        await r.stream.drain<void>();
        // the storage link is signed by itself: never send it the Mendeley token
        final storage = http.Request('GET', Uri.parse(location!))..headers['User-Agent'] = userAgent;
        r = await _http.send(storage).timeout(const Duration(minutes: 3));
      }
    } on SocketException {
      throw const Offline();
    } on TimeoutException {
      throw const Offline();
    } on http.ClientException {
      throw const Offline();
    }
    _check(r);
    final data = await r.stream.toBytes();
    if (size != null && size > 0 && data.length != size) {
      throw const MendeleyException('The PDF from Mendeley arrived incomplete. Please try again.');
    }
    final pdf = unwrapPdf(data);
    if (!isPdf(pdf)) throw const MendeleyException('The file stored in Mendeley is not a readable PDF.');
    return pdf;
  }
}

/// The URL of the `rel="next"` entry of a `Link` header, if any.
String? nextLink(String? header) {
  if (header == null) return null;
  for (final part in header.split(',')) {
    final m = RegExp(r'<([^>]+)>\s*;\s*rel="?next"?').firstMatch(part.trim());
    if (m != null) return m.group(1);
  }
  return null;
}

bool isPdf(List<int> data) =>
    data.length >= 5 && data[0] == 0x25 && data[1] == 0x50 && data[2] == 0x44 && data[3] == 0x46 && data[4] == 0x2D;

/// The PDF inside a multipart form envelope (`--boundary`, part headers, file, `--boundary--`),
/// or [data] unchanged. Some uploaders send PDFs to Mendeley that way and Mendeley keeps the envelope.
Uint8List unwrapPdf(Uint8List data) {
  if (data.length < 4 || data[0] != 0x2D || data[1] != 0x2D) return data;
  final lineEnd = _indexOf(data, const [13, 10]);
  if (lineEnd < 0) return data;
  final boundary = data.sublist(0, lineEnd);
  final start = _indexOf(data, const [13, 10, 13, 10]);
  final end = _lastIndexOf(data, [13, 10, ...boundary, 0x2D, 0x2D]);
  if (start < 0 || end <= start) return data;
  return Uint8List.sublistView(data, start + 4, end);
}

int _indexOf(List<int> data, List<int> needle, [int from = 0]) {
  outer:
  for (var i = from; i <= data.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (data[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

int _lastIndexOf(List<int> data, List<int> needle) {
  outer:
  for (var i = data.length - needle.length; i >= 0; i--) {
    for (var j = 0; j < needle.length; j++) {
      if (data[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}
