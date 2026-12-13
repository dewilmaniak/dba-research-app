import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dba_research/api/mendeley_auth.dart';
import 'package:dba_research/api/mendeley_client.dart';
import 'package:dba_research/api/mendeley_errors.dart';
import 'package:dba_research/data/library_db.dart';
import 'package:dba_research/services/secrets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fakes.dart';

void main() {
  late FakeMendeley server;
  late MendeleyClient client;
  late LibraryDb lib;
  late Directory tmp;

  setUp(() async {
    server = FakeMendeley();
    final auth = MendeleyAuth(await signedInSecrets(), client: server);
    client = MendeleyClient(auth, client: server);
    tmp = Directory.systemTemp.createTempSync('dba-test-');
    lib = LibraryDb(sqlite3.openInMemory(), '${tmp.path}/pdfs');
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('sync follows pages, counts subfolders once and sends a User-Agent', () async {
    final r = await lib.sync(client);
    expect((r.documents, r.folders, r.files), (3, 2, 1));
    expect(server.requests.every((q) => q.headers['User-Agent']!.startsWith('DBA-Research/')), isTrue);

    final tree = lib.folderTree();
    expect([for (final f in tree) (f.name, f.count)], [('Thesis', 2)]); // d1 is in both, counted once
    expect([for (final f in tree.single.children) (f.name, f.count)], [('Chapter 2', 2)]);

    final papers = lib.papers();
    expect([for (final p in papers) p.id], ['d3', 'd2', 'd1']); // most recently added first
    expect(papers[1].authorsShort, 'Cohen et al.');
    expect(papers[2].authorsShort, 'Teece');
    expect(papers[2].read, isTrue);
    expect(papers[1].starred, isTrue);
    expect(papers[2].files.single.filehash, 'abc123');
    expect({for (final p in lib.papers(folderId: 'f-top')) p.id}, {'d1', 'd2'}); // includes the subfolder
    expect(lib.lastSync, isNotNull);
  });

  test('a new sync replaces the old copy; clear forgets it', () async {
    await lib.sync(client);
    lib.db.execute("INSERT INTO m_documents VALUES ('gone', '{\"id\":\"gone\"}', '2027')");
    await lib.sync(client);
    expect(lib.papers().map((p) => p.id), isNot(contains('gone')));
    lib.clear();
    expect(lib.papers(), isEmpty);
    expect(lib.lastSync, isNull);
  });

  test('PDF download drops the token on the storage redirect and is cached', () async {
    await lib.sync(client);
    final f = lib.papers().last.files.single;
    final file = await lib.ensurePdf(client, f);
    expect(file.readAsBytesSync(), pdfBytes);
    expect(file.path.endsWith('abc123.pdf'), isTrue);
    final api = server.requests[server.requests.length - 2];
    final storage = server.requests.last;
    expect(api.headers['Authorization'], 'Bearer secret-token');
    expect(storage.url.host, 's3.example.com');
    expect(storage.headers.containsKey('Authorization'), isFalse);

    final n = server.requests.length;
    await lib.ensurePdf(client, f);
    expect(server.requests.length, n); // already on the device
  });

  test('a PDF wrapped in a form envelope is unwrapped; truncated or non-PDF files are refused', () async {
    final wrapped = Uint8List.fromList([
      ...utf8.encode('--Abc123\r\nContent-Disposition: form-data; name="file"\r\n'
          'Content-Type: application/octet-stream\r\n\r\n'),
      ...pdfBytes,
      ...utf8.encode('\r\n--Abc123--\r\n'),
    ]);
    expect(unwrapPdf(wrapped), pdfBytes);
    expect(unwrapPdf(pdfBytes), pdfBytes);

    server.storedPdf = wrapped;
    expect(await client.downloadFile('file1', size: wrapped.length), pdfBytes);
    await expectLater(client.downloadFile('file1', size: 5), throwsA(isA<MendeleyException>()));
    server.storedPdf = Uint8List.fromList(utf8.encode('<html>not a pdf</html>'));
    await expectLater(client.downloadFile('file1'), throwsA(isA<MendeleyException>()));
  });

  test('folders: made and filled here at once, sent with the next sync, undo drops the change', () async {
    await lib.sync(client);
    final id = lib.createFolder(' Reading list ');
    expect(lib.folderPaths().map((f) => f.$2), containsAll(['Reading list', 'Thesis', 'Thesis › Chapter 2']));
    lib.setInFolder('d3', id, true);
    lib.setInFolder('d2', 'f-sub', false);
    lib.setInFolder('d1', 'f-top', false);
    lib.setInFolder('d1', 'f-top', true); // undone before sending: nothing goes
    expect(lib.foldersOf('d3'), {id});
    expect(lib.foldersOf('d2'), isEmpty);
    expect(lib.pendingCount, 3);

    await lib.push(client);
    expect(lib.pendingCount, 0);
    final made = server.madeFolders.single;
    expect(made['name'], 'Reading list');
    expect(server.addedToFolder, [(made['id'], 'd3')]); // the new folder by its Mendeley id
    expect(server.removedFromFolder, [('f-sub', 'd2')]);
    expect(lib.foldersOf('d3'), {made['id']});
  });

  test('a paper moved between folders: added to one, taken out of the other; undo sends nothing', () async {
    await lib.sync(client);
    // the move the library screen makes: into the new folder, out of the one it came from
    lib.setInFolder('d2', 'f-top', true);
    lib.setInFolder('d2', 'f-sub', false);
    expect(lib.foldersOf('d2'), {'f-top'});
    // undone at once: nothing left to send
    lib.setInFolder('d2', 'f-top', false);
    lib.setInFolder('d2', 'f-sub', true);
    expect(lib.foldersOf('d2'), {'f-sub'});
    expect(lib.pendingCount, 0);

    lib.setInFolder('d2', 'f-top', true);
    lib.setInFolder('d2', 'f-sub', false);
    await lib.push(client);
    expect(server.addedToFolder, [('f-top', 'd2')]);
    expect(server.removedFromFolder, [('f-sub', 'd2')]);
    expect(lib.pendingCount, 0);
  });

  test('a new folder whose answer was lost is not made twice', () async {
    await lib.sync(client);
    lib.createFolder('Thesis'); // the fake already has a top-level "Thesis"
    server.loseNextAnswer = true;
    await expectLater(lib.push(client), throwsA(isA<Offline>()));
    await lib.push(client);
    expect(server.madeFolders.length, 1); // the lost try; the retry found an existing one
    expect(lib.pendingCount, 0);
  });

  test('Link header parsing', () {
    expect(nextLink('<https://a/x?page=2>; rel="next", <https://a/x?page=9>; rel="last"'), 'https://a/x?page=2');
    expect(nextLink('<https://a/x?page=9>; rel="last"'), isNull);
    expect(nextLink(null), isNull);
  });

  test('an expired token is refreshed and saved; sign-in checks the state', () async {
    final secrets = await signedInSecrets(expires: DateTime.now().subtract(const Duration(minutes: 1)));
    final auth = MendeleyAuth(secrets, client: server);
    expect(await auth.accessToken(), 'fresh-token');
    final saved = jsonDecode((await secrets.read(Secrets.mendeleyToken))!) as Map<String, dynamic>;
    expect(saved['refresh_token'], 'refresh-2');

    final url = await auth.authorizeUrl();
    expect(url.queryParameters['redirect_uri'], redirectUri);
    final state = url.queryParameters['state']!;
    await expectLater(
        auth.finishSignIn(Uri.parse('$redirectUri?code=c&state=wrong')), throwsA(isA<MendeleyException>()));
    await auth.finishSignIn(Uri.parse('$redirectUri?code=c&state=$state'));
    expect(await auth.signedIn, isTrue);
    expect(MendeleyAuth.isRedirect(Uri.parse('$redirectUri?code=c')), isTrue);
    expect(MendeleyAuth.isRedirect(Uri.parse('https://www.mendeley.com/sign-in')), isFalse);
  });

  test('not signed in is reported as such', () async {
    final auth = MendeleyAuth(MemorySecrets(), client: server);
    await expectLater(MendeleyClient(auth, client: server).documents(), throwsA(isA<NotSignedIn>()));
  });
}
