import 'dart:convert';
import 'dart:io';

import 'package:dba_research/api/open_access.dart';
import 'package:dba_research/api/scopus.dart';
import 'package:dba_research/data/rankings.dart';
import 'package:dba_research/services/speaker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('library link: by DOI, else by the exact title in a library search', () {
    const search = 'https://library.example/search?q={doi}';
    expect(libraryLink(search, '10.1/x'), 'https://library.example/search?q=10.1%2Fx');
    expect(libraryLink(search, null, title: ' Cognitive  "Warfare" '),
        'https://library.example/search?q=%22Cognitive%20Warfare%22');
    expect(libraryLink(search, null), isNull);
    // no library set: the publisher's page via the DOI
    expect(libraryLink('', '10.1/x'), 'https://doi.org/10.1/x');
    expect(libraryLink('', null, title: 'X'), isNull);
    expect(libraryLink('https://resolver/?id={doi_url}', null, title: 'X'), isNull);
  });

  group('Scopus', () {
    setUp(() => ScopusClient.completeRefusedUntil = null);

    test('builds the query like the desktop app', () {
      expect(
        buildQuery('dynamic capabilities', yearFrom: 2015, yearTo: 2024, subjectAreas: ['BUSI'], docTypes: ['ar', 're']),
        'TITLE-ABS-KEY(dynamic capabilities) AND PUBYEAR > 2014 AND PUBYEAR < 2025 AND (SUBJAREA(BUSI)) '
        'AND (DOCTYPE(ar) OR DOCTYPE(re)) AND SRCTYPE(j)',
      );
      expect(buildQuery('AUTH(teece)', raw: true), 'AUTH(teece) AND SRCTYPE(j)');
    });

    test('pages through results and reads each entry', () async {
      final starts = <String>[];
      final client = MockClient((req) async {
        expect(req.headers['X-ELS-APIKey'], 'k');
        final start = req.url.queryParameters['start']!;
        starts.add(start);
        final n = start == '0' ? 25 : 5;
        return utf8Response(
            jsonEncode({
              'search-results': {
                'opensearch:totalResults': '30',
                'entry': [
                  for (var i = 0; i < n; i++)
                    {
                      'eid': '2-s2.0-8500000${start}_$i',
                      'prism:doi': '10.1/ABC$i',
                      'dc:title': 'Paper $i',
                      'dc:creator': 'Teece D.J.',
                      'prism:coverDate': '2007-12-01',
                      'prism:publicationName': 'Strategic Management Journal',
                      'prism:issn': '01432095',
                      'citedby-count': '${100 - i}',
                      'openaccess': '1',
                    }
                ],
              }
            }),
            200);
      });
      final r = await ScopusClient(apiKey: 'k', client: client).search('q', maxResults: 100);
      expect(starts, ['0', '25']);
      expect(r.total, 30);
      expect(r.articles, hasLength(30));
      final a = r.articles.first;
      expect(a.doi, '10.1/abc0');
      expect(a.issn, '0143-2095');
      expect(a.year, 2007);
      expect(a.openAccess, isTrue);
      expect(a.citedByUrl, contains('scp=8500000'));
    });

    test('campus access: abstracts and all authors from the COMPLETE view', () async {
      final views = <String>[];
      final client = MockClient((req) async {
        views.add(req.url.queryParameters['view']!);
        return utf8Response(
            jsonEncode({
              'search-results': {
                'opensearch:totalResults': '1',
                'entry': [
                  {
                    'eid': '2-s2.0-1',
                    'dc:title': 'Dynamic capabilities',
                    'dc:creator': 'Teece D.J.',
                    'author': [
                      {'authname': 'Teece D.J.'},
                      {'authname': 'Pisano G.'},
                    ],
                    'dc:description': '  This paper   explains how firms adapt. © 1997 John Wiley & Sons, Ltd.',
                  }
                ],
              }
            }),
            200);
      });
      final r = await ScopusClient(apiKey: 'k', client: client).search('q', maxResults: 10);
      expect(views, ['COMPLETE']);
      expect(r.withAbstracts, isTrue);
      expect(r.articles.single.abstract, 'This paper explains how firms adapt.');
      expect(r.articles.single.authors, ['Teece D.J.', 'Pisano G.']);
      expect(documentBody(r.articles.single, null)['abstract'], 'This paper explains how firms adapt.');
    });

    test('off campus: falls back to STANDARD and asks for COMPLETE again only later', () async {
      final views = <String>[];
      final client = MockClient((req) async {
        final view = req.url.queryParameters['view']!;
        views.add(view);
        if (view == 'COMPLETE') return utf8Response('{"service-error":{}}', 401);
        return utf8Response(
            jsonEncode({
              'search-results': {
                'opensearch:totalResults': '1',
                'entry': [
                  {'eid': '2-s2.0-1', 'dc:title': 'Paper', 'dc:creator': 'Teece D.J.'}
                ],
              }
            }),
            200);
      });
      final scopus = ScopusClient(apiKey: 'k', client: client);
      final r = await scopus.search('q', maxResults: 10);
      expect(r.withAbstracts, isFalse);
      expect(r.articles.single.abstract, isNull);
      await scopus.search('q', maxResults: 10);
      expect(views, ['COMPLETE', 'STANDARD', 'STANDARD']);
      ScopusClient.completeRefusedUntil = DateTime.now().subtract(const Duration(seconds: 1));
      await scopus.search('q', maxResults: 10);
      expect(views.last, 'STANDARD');
      expect(views[3], 'COMPLETE');
    });

    test('abstract cleaning', () {
      expect(cleanAbstract('Abstract: Firms differ. Copyright © 2010 Elsevier.'), 'Firms differ.');
      expect(cleanAbstract('   '), isNull);
      expect(cleanAbstract(null), isNull);
    });

    test('explains a rejected key', () async {
      final client = MockClient((_) async => http.Response('{}', 401));
      expect(ScopusClient(apiKey: 'bad', client: client).search('q'),
          throwsA(isA<ScopusException>().having((e) => e.message, 'message', contains('API key'))));
    });
  });

  group('Rankings', () {
    test('reads an Excel-style AJG list with several editions', () {
      final csv = 'Some intro line\n'
          'Field;Journal Title;ISSN;AJG 2021;AJG 2024\n'
          'STRAT;Strategic Management Journal;0143-2095;4*;4*\n'
          'ENT;The Journal of Business Venturing;0883-9026;4;4\n'
          'GEN;"Business & Society";0007-6503;3;2\n';
      final rl = loadRankingCsv(csv, RankingKind.ajg);
      expect(rl.lookup(['0143-2095'], null), '4*');
      expect(rl.lookup([null], 'Journal of Business Venturing'), '4');
      expect(rl.lookup([], 'Business and Society'), '2'); // newest edition wins
    });

    test('quality levels across both lists', () {
      expect(qualityLevel('3', 'A'), 4);
      expect(qualityLevel('3', 'A', QualitySource.ajg), 3);
      expect(qualityLevel(null, null), 0);
    });

    test('decodes Windows text', () {
      expect(decodeCsv(latin1.encode('Zeitschrift;VHB\nZfB – Zeitschrift für Betriebswirtschaft;B\n'.replaceAll('–', '-'))),
          contains('für'));
    });
  });

  group('Reading aloud', () {
    test('cuts the reference list and joins hyphenated words', () {
      final body = List.filled(50, 'Firms build dynamic capa-\nbilities over time.').join('\n');
      final text = cleanArticleText('$body\nReferences\nTeece, D. (2007). Explicating.\n');
      expect(text, contains('capabilities'));
      expect(text, isNot(contains('Explicating')));
    });

    test('keeps an early "References" heading (e.g. in a table of contents)', () {
      final text = cleanArticleText('Contents\nReferences\n${List.filled(50, 'Body text.').join(' ')}');
      expect(text, contains('Body text'));
    });

    test('splits into short pieces at sentence ends', () {
      final pieces = splitForSpeech(List.filled(40, 'This is one sentence of about forty characters.').join(' '));
      expect(pieces.length, greaterThan(3));
      expect(pieces.every((p) => p.length <= 400), isTrue);
      expect(pieces.first, endsWith('.'));
    });

    test('guesses the language', () {
      expect(guessLanguage('Die Firma und der Markt ist nicht das Ziel für die Strategie'), 'de-DE');
      expect(guessLanguage('The firm and the market is the goal of the strategy'), 'en-US');
      expect(guessLanguage('动态能力是企业战略管理的核心概念'), 'zh-CN');
    });
  });

  test('PDF file names', () {
    expect(pdfFileName(firstAuthor: 'Teece D.J.', year: 2007, title: 'Explicating dynamic capabilities'),
        'Teece_2007_Explicating_dynamic_capabilities.pdf');
    expect(pdfFileName(firstAuthor: 'Müller, Jörg', year: null, title: 'Über Strategie'), 'Muller_nd_Uber_Strategie.pdf');
  });

  test('Mendeley document from a search result', () {
    final a = Article(eid: '2-s2.0-1', doi: '10.1/x', title: 'T', authors: ['van der Berg A.B.'], year: 2020)
      ..ajg = '4'
      ..vhb = 'A';
    final body = documentBody(a, {'abstract': 'Abs', 'authors': []});
    expect(body['abstract'], 'Abs');
    expect(body['authors'], [
      {'last_name': 'van der Berg', 'first_name': 'A.B.'}
    ]);
    expect(body['tags'], ['AJG 4', 'VHB A', 'dba-research-app']);
    expect(body['identifiers'], {'doi': '10.1/x', 'scopus': '2-s2.0-1'});
  });

  test('voices: natural ones first, joke and network voices left out', () {
    TtsVoice v(String name, String q, {String id = 'com.apple.voice.compact.x', String net = '0'}) =>
        TtsVoice.fromMap({'name': name, 'locale': 'en-US', 'quality': q, 'identifier': id, 'network_required': net});
    final premium = v('Zoe (Premium)', 'premium');
    final eddy = v('Eddy (Englisch (USA))', 'default', id: 'com.apple.eloquence.en-US.Eddy');
    final samantha = v('Samantha', 'default');
    expect(premium.score > samantha.score && samantha.score > eddy.score, isTrue);
    expect(premium.label, 'Zoe (en-US) · natural');
    expect(eddy.label, endsWith('robotic'));
    expect(v('Stimme 2', 'enhanced', id: 'com.apple.siri.natural.Helena').label, 'Helena (Siri, en-US) · good');
    expect(v('Zarvox', 'default').isNovelty, isTrue);
    expect(v('en-us-x-iol-network', 'very high', net: '1').needsNetwork, isTrue);
  });

  test('preloaded rankings are used, but never replace a list the user imported', () async {
    final dir = Directory.systemTemp.createTempSync('seed');
    final r = Rankings(dir.path);
    final bundled = utf8.encode('ISSN;Journal;AJG 2024\n0001-4273;Academy of Management Journal;4*\n');
    expect(await r.seed({RankingKind.ajg: bundled}), [RankingKind.ajg]);
    expect(r.rate(issn: '00014273').ajg, '4*');
    await r.import(utf8.encode('Journal;AJG\nAcademy of Management Journal;4\n'), RankingKind.ajg, 'mine.csv');
    expect(await r.seed({RankingKind.ajg: bundled}), isEmpty);
    expect(r.rate(journal: 'Academy of Management Journal').ajg, '4');
    dir.deleteSync(recursive: true);
  });
}

/// What Scopus sends: UTF-8, without a charset in the content type.
http.Response utf8Response(String body, int status, {Map<String, String> headers = const {}}) =>
    http.Response.bytes(utf8.encode(body), status, headers: headers);
