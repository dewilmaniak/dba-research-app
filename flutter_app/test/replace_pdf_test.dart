import 'dart:io';

import 'package:dba_research/api/mendeley_auth.dart';
import 'package:dba_research/api/mendeley_client.dart';
import 'package:dba_research/data/library_db.dart';
import 'package:dba_research/screens/library_pdf_screen.dart';
import 'package:dba_research/services/pdf_inbox.dart';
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
    client = MendeleyClient(MendeleyAuth(await signedInSecrets(), client: server), client: server);
    tmp = Directory.systemTemp.createTempSync('dba-test-');
    lib = LibraryDb(sqlite3.openInMemory(), '${tmp.path}/pdfs');
    await lib.sync(client);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('a wrong PDF is replaced: the new one is uploaded first, then the old one removed', () async {
    final paper = lib.paper('d1')!;
    final old = paper.files.single;
    await lib.ensurePdf(client, old);
    expect(lib.hasPdf(old), isTrue);

    await lib.replacePdf(client, paper, pdfBytes, 'Teece_2007.pdf');
    final writes = server.requests.where((r) => r.method != 'GET').map((r) => '${r.method} ${r.url.path}').toList();
    expect(writes, ['POST /files', 'DELETE /files/file1']);
    expect(lib.hasPdf(old), isFalse); // the wrong file is gone from this device too

    await lib.sync(client);
    final now = lib.paper('d1')!.files.single;
    expect((now.id == old.id, now.fileName), (false, 'Teece_2007.pdf'));
  });

  test('a wrong PDF is removed: gone in Mendeley and here, the paper stays', () async {
    final paper = lib.paper('d1')!;
    final old = paper.files.single;
    await lib.ensurePdf(client, old);

    await lib.removePdf(client, paper);
    final writes = server.requests.where((r) => r.method != 'GET').map((r) => '${r.method} ${r.url.path}').toList();
    expect(writes, ['DELETE /files/file1']);
    expect(lib.hasPdf(old), isFalse);

    await lib.sync(client);
    expect(lib.paper('d1')!.files, isEmpty);
    expect(server.trashed, isEmpty);
  });

  test('a PDF in Downloads is matched to a Mendeley paper by DOI or title', () {
    final papers = lib.papers();
    String title(Paper p) => p.title;
    String? doi(Paper p) => p.doi;
    expect(matchByText('see doi:10.1/D1 here', 'x.pdf', papers, title: title, doi: doi)?.id, 'd1');
    expect(matchByText('ABSORPTIVE CAPACITY: A new perspective', 'x.pdf', papers, title: title, doi: doi), isNull,
        reason: 'a title of 20 letters or fewer is too short to be sure');
    expect(matchByText('nothing alike', 'x.pdf', papers, title: title, doi: doi), isNull);
  });

  test('Wiley and Sage articles go straight to the browser', () {
    expect(opensInBrowserOnly('10.1002/smj.640'), isTrue);
    expect(opensInBrowserOnly('10.1111/j.1467-6486.2009.00855.x'), isTrue);
    expect(opensInBrowserOnly('10.1177/0001839219887663'), isTrue);
    expect(opensInBrowserOnly('10.5465/amj.2020.0001'), isFalse);
    expect(opensInBrowserOnly(null), isFalse);
  });

  test('a paper moved to the trash is gone here at once and sent with the next sync', () async {
    final paper = lib.paper('d1')!;
    await lib.ensurePdf(client, paper.files.single);
    lib.updateDocument('d1', {'read': false}); // a waiting change for it is dropped, not sent
    server.offline = true;
    lib.trashDocument('d1');
    expect(lib.paper('d1'), isNull);
    expect(lib.hasPdf(paper.files.single), isFalse);
    expect(lib.pending().map((e) => e.kind.name), ['trashDocument']);

    server.offline = false;
    await lib.sync(client);
    expect(server.trashed, {'d1'});
    expect(server.documentPatches['d1'], isNull);
    expect(lib.pendingCount, 0);
  });
}
