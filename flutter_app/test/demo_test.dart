import 'dart:convert';
import 'dart:io';

import 'package:dba_research/api/ai.dart';
import 'package:dba_research/api/mendeley_auth.dart';
import 'package:dba_research/api/mendeley_client.dart';
import 'package:dba_research/api/scopus.dart';
import 'package:dba_research/data/library_db.dart';
import 'package:dba_research/services/ai_tasks.dart';
import 'package:dba_research/services/demo.dart';
import 'package:dba_research/services/secrets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqlite3/sqlite3.dart';

void main() {
  setUp(() {
    Demo.on = true;
    Secrets.demoValues = null;
  });
  tearDown(() {
    Demo.on = false;
    Secrets.demoValues = null;
  });

  test('the demo library syncs: sample papers, folders, the sample PDF; writes stay in the app', () async {
    final server = DemoServer();
    final secrets = Secrets();
    Secrets.demoValues = {
      Secrets.mendeleyClientId: 'demo',
      Secrets.mendeleyClientSecret: 'demo',
      Secrets.mendeleyToken: jsonEncode(MendeleyToken('demo-token', 'r', DateTime.now().add(const Duration(days: 1))).toJson()),
    };
    final auth = MendeleyAuth(secrets, client: server);
    final client = MendeleyClient(auth, client: server);
    final tmp = Directory.systemTemp.createTempSync('dba-demo-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final lib = LibraryDb(sqlite3.openInMemory(), '${tmp.path}/pdfs');

    final r = await lib.sync(client);
    expect(r.documents, 6);
    expect(r.files, 1);
    expect([for (final f in lib.folderTree()) f.name], containsAll(['DBA Research', 'Thesis']));
    final kim = lib.papers().firstWhere((p) => p.id == 'demo-kim');
    expect(kim.files, hasLength(1));

    final made = await client.createFolder('Chapter 3');
    await client.addToFolder(made['id'] as String, 'demo-vial');
    expect(await client.folderDocumentIds(made['id'] as String), ['demo-vial']);
    final note = await client.createAnnotation({'document_id': 'demo-kim', 'type': 'sticky_note', 'text': 'hi'});
    expect((await client.annotations(documentId: 'demo-kim')).single['id'], note['id']);
  });

  test('the demo keys never touch the real keychain', () async {
    Secrets.demoValues = {Secrets.scopusKey: 'demo'};
    final s = Secrets();
    expect(await s.read(Secrets.scopusKey), 'demo');
    expect(await s.read(Secrets.openAiKey), isNull);
    await s.write(Secrets.openAiKey, 'typed in the demo');
    expect(Secrets.demoValues![Secrets.openAiKey], 'typed in the demo');
  });

  test('demo search: matching sample articles, most cited first, with abstracts', () async {
    final r = await ScopusClient(apiKey: 'demo', client: DemoServer())
        .search(buildQuery('dynamic capabilities', subjectAreas: ['BUSI', 'PSYC']), maxResults: 100);
    expect(r.articles, isNotEmpty);
    expect(r.articles.every((a) => '${a.title} ${a.abstract}'.toLowerCase().contains('capabilit')), isTrue);
    expect(r.articles.first.citedBy >= r.articles.last.citedBy, isTrue);
    expect(r.withAbstracts, isTrue);
  });

  test('demo AI: highlights, screening, extraction and summary for the sample paper', () async {
    final ai = ClaudeClient('demo', client: DemoServer());
    const paper = 'Single Sample Heuristics under Uncertainty: From the Fermi Paradox to Cognitive Warfare ...';
    const profile = ResearchProfile(topic: 'judgment under uncertainty');
    final passages = parsePassages(await ai.ask(highlightRequest(profile, paper)));
    expect(passages.length, greaterThanOrEqualTo(8));
    final screened = await ai.ask(screeningRequest(profile, paper));
    expect(screened['decision'], 'include');
    final fields = parseExtraction(await ai.ask(extractionRequest(profile, paper)), profile.fieldList);
    expect(fields.values.every((v) => v.isNotEmpty), isTrue);
    expect(summaryNote(await ai.ask(summaryRequest(profile, paper))), startsWith('AI summary'));
  });

  test('the switch sends only Mendeley, Scopus and Claude to the demo', () {
    expect(DemoServer.handles(Uri.parse('https://api.mendeley.com/documents')), isTrue);
    expect(DemoServer.handles(Uri.parse('https://api.elsevier.com/content/search/scopus')), isTrue);
    expect(DemoServer.handles(Uri.parse('https://api.anthropic.com/v1/messages')), isTrue);
    expect(DemoServer.handles(Uri.parse('https://api.openalex.org/works')), isFalse);
    expect(SwitchingClient(), isA<http.Client>());
  });
}
