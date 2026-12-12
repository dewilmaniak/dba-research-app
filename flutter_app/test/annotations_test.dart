import 'dart:io';

import 'package:dba_research/api/mendeley_auth.dart';
import 'package:dba_research/api/mendeley_client.dart';
import 'package:dba_research/api/mendeley_errors.dart';
import 'package:dba_research/data/annotations.dart';
import 'package:dba_research/data/library_db.dart';
import 'package:dba_research/screens/reader_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fakes.dart';

Map<String, dynamic> highlight(String doc, {int page = 1, double y = 700}) => {
      'type': 'highlight',
      'document_id': doc,
      'filehash': 'abc123',
      'color': highlightColors.first.toJson(),
      'positions': [AnnotationBox(page: page, left: 72, top: y, right: 300, bottom: y - 12).toJson()],
    };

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

  test('positions: the reader measures from the visible area, Mendeley from the page', () {
    const origin = PageOrigin(36, 54); // a page cropped 36 pt from the left, 54 pt from the bottom
    final box = origin.toMendeley(3, 10, 700, 200, 688);
    expect((box.page, box.left, box.top, box.right, box.bottom), (3, 46, 754, 236, 742));
    expect(origin.fromMendeley(box), (10, 700, 200, 688));
    expect(AnnotationBox.fromJson(box.toJson()), box);
    // a note has only a top-left point
    final pin = AnnotationBox.fromJson({'top_left': {'x': 5, 'y': 6}, 'page': 2});
    expect((pin.page, pin.right, pin.bottom), (2, 5, 6));
  });

  test('a highlight made offline waits, then is sent once and gets its Mendeley id', () async {
    server.offline = true;
    final a = lib.addAnnotation(highlight('d1'));
    expect(a.isLocal, isTrue);
    expect(lib.annotations('d1').single.id, a.id); // shown at once
    await expectLater(lib.sync(client), throwsA(isA<Offline>()));
    expect(lib.pendingCount, 1);

    server.offline = false;
    await lib.sync(client);
    expect(lib.pendingCount, 0);
    expect(server.annotations, hasLength(1));
    final there = server.annotations.values.single;
    expect(there['type'], 'highlight');
    expect(there.containsKey('id') && !there['id'].toString().startsWith(localIdPrefix), isTrue);
    expect(lib.annotations('d1').single.id, there['id']);
    expect(lib.annotations('d1').single.boxes.single, AnnotationBox(page: 1, left: 72, top: 700, right: 300, bottom: 688));
  });

  test('changes to something not sent yet are folded into it; deleting it sends nothing', () async {
    server.offline = true;
    final a = lib.addAnnotation(highlight('d1'));
    lib.updateAnnotation(a.id, {'color': highlightColors[2].toJson()});
    final b = lib.addAnnotation(highlight('d1', y: 500));
    lib.deleteAnnotation(b.id);
    expect(lib.pendingCount, 1);
    server.offline = false;
    await lib.sync(client);
    expect(server.annotations.values.single['color'], highlightColors[2].toJson());
    expect(server.requests.where((r) => r.method == 'DELETE'), isEmpty);
  });

  test('a lost answer does not make the highlight twice', () async {
    lib.addAnnotation(highlight('d1'));
    server.loseNextAnswer = true;
    await expectLater(lib.sync(client), throwsA(isA<Offline>()));
    expect(server.annotations, hasLength(1)); // it got there
    await lib.sync(client);
    expect(server.annotations, hasLength(1));
    expect(lib.annotations('d1').single.id, server.annotations.keys.single);
  });

  test('edits and deletes of synced items; a 404 means it is already gone', () async {
    final a = lib.addAnnotation({'type': 'sticky_note', 'document_id': 'd1', 'filehash': 'abc123', 'text': 'first',
      'positions': [const AnnotationBox(page: 2, left: 100, top: 400, right: 100, bottom: 400).toJson()]});
    await lib.sync(client);
    final id = lib.annotations('d1').single.id;
    lib.updateAnnotation(id, {'text': 'second'});
    lib.updateAnnotation(id, {'text': 'third'}); // one PATCH with the latest
    await lib.sync(client);
    expect(server.annotations[id]!['text'], 'third');
    expect(server.requests.where((r) => r.method == 'PATCH'), hasLength(1));

    lib.deleteAnnotation(id);
    server.annotations.remove(id); // someone deleted it in Mendeley already
    await lib.sync(client);
    expect(lib.pendingCount, 0);
    expect(lib.annotations('d1'), isEmpty);
    expect(a.type, AnnotationType.pageNote);
  });

  test('a note changed in Mendeley and here is kept as two notes', () async {
    lib.addAnnotation({'type': 'note', 'document_id': 'd2', 'text': 'original'});
    await lib.sync(client);
    final id = lib.annotations('d2').single.id;
    server.editElsewhere(id, 'changed in Mendeley');
    lib.updateAnnotation(id, {'text': 'changed here'});
    await lib.sync(client);
    expect({for (final a in lib.annotations('d2')) a.text}, {'changed in Mendeley', 'changed here'});
    expect(server.annotations, hasLength(2));
  });

  test('read and favourite are sent as one change; Mendeley refusing one does not block the rest', () async {
    lib.updateDocument('d1', {'read': false});
    lib.updateDocument('d1', {'starred': true});
    lib.updateDocument('d3', {'read': true});
    expect(lib.papers().firstWhere((p) => p.id == 'd1').starred, isTrue); // at once, before the sync
    lib.addAnnotation(highlight('gone')); // a paper Mendeley no longer has: refused with 404
    await lib.sync(client);
    expect(server.documentPatches['d1'], [{'read': false, 'starred': true}]);
    expect(server.documentPatches['d3'], [{'read': true}]);
    expect(lib.pendingCount, 0);
  });

  test('signing out forgets the unsent changes too', () {
    lib.addAnnotation(highlight('d1'));
    lib.clear();
    expect(lib.pendingCount, 0);
    expect(lib.annotations('d1'), isEmpty);
  });

  test('reader helpers: lines of selected characters, words under a highlight', () {
    final chars = [
      for (var i = 0; i < 5; i++) PdfRect(10.0 + i * 6, 700, 15.0 + i * 6, 690), // "Hello" on one line
      const PdfRect(0, 0, 0, 0), // a line break PDFium adds
      for (var i = 0; i < 3; i++) PdfRect(10.0 + i * 6, 686, 15.0 + i * 6, 676), // "you" on the next
    ];
    final lines = mergeLines(chars);
    expect(lines, hasLength(2));
    expect((lines[0].left, lines[0].right, lines[0].top, lines[0].bottom), (10, 39, 700, 690));
    expect(textInRect('Hello\nyou', chars, 9, 701, 40, 689), 'Hello');
    expect(textInRect('Hello\nyou', chars, 9, 701, 40, 675).replaceAll(RegExp(r'\s+'), ' '), 'Hello you');
  });
}
