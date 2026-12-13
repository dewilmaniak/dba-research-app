import 'dart:convert';

import 'package:dba_research/api/openalex.dart';
import 'package:dba_research/api/scopus.dart';
import 'package:dba_research/screens/sources_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> work(int n, {int cited = 0, String? doi, String journal = 'Strategic Management Journal'}) => {
      'id': 'https://openalex.org/W$n',
      'doi': doi ?? 'https://doi.org/10.1/P$n',
      'title': 'Paper $n',
      'publication_year': 2000 + n % 20,
      'authorships': [
        {'author': {'display_name': 'Author $n'}},
        {'author': {'display_name': 'Second Person'}},
      ],
      'primary_location': {
        'source': {'display_name': journal, 'issn_l': '0143-2095', 'issn': ['0143-2095', '1097-0266']},
      },
      'cited_by_count': cited,
      'open_access': {'is_oa': n.isEven},
    };

void main() {
  group('OpenAlex', () {
    test('abstracts by DOI, put back in order from the inverted index', () async {
      final asked = <String>[];
      final client = MockClient((req) async {
        asked.add(req.url.queryParameters['filter']!);
        expect(req.url.queryParameters['select'], 'doi,abstract_inverted_index');
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'results': [
                {
                  'doi': 'https://doi.org/10.1002/SMJ.640',
                  'abstract_inverted_index': {
                    'This': [0], 'paper': [1], 'draws': [2], 'on': [3], 'the': [4, 7], 'sciences': [6],
                    'social': [5], 'to': [8], 'specify': [9], 'microfoundations': [10], 'of': [11],
                    'capabilities.': [12], 'It': [13], 'matters': [14], 'for': [15], 'strategy': [16],
                    'and': [17], 'performance.': [18], '©': [19], '2007': [20], 'Wiley.': [21],
                  },
                },
                {'doi': 'https://doi.org/10.1/none', 'abstract_inverted_index': null},
              ],
            })),
            200);
      });
      final found = await OpenAlex(client: client)
          .abstracts(['10.1002/smj.640', 'https://doi.org/10.1/none', '10.1/x,y', for (var i = 0; i < 60; i++) '10.9/$i']);
      expect(asked, hasLength(2)); // 62 usable DOIs: two requests of up to 50
      expect(asked.first, startsWith('doi:10.1002/smj.640|10.1/none|'));
      expect(asked.join(), isNot(contains('10.1/x,y')));
      expect(found.keys, ['10.1002/smj.640']);
      expect(found['10.1002/smj.640'],
          'This paper draws on the social sciences the to specify microfoundations of capabilities. It matters for strategy and performance.');
    });

    test('a few words are no abstract', () {
      expect(abstractFromIndex({'Editorial': [0]}), isNull);
      expect(abstractFromIndex(null), isNull);
    });

    test('finds a paper by DOI, then its references in pages of 50 and its citing papers', () async {
      final paths = <String>[];
      final client = MockClient((req) async {
        final q = req.url.queryParameters;
        paths.add('${req.url.path} ${q['filter'] ?? q['search'] ?? ''}');
        expect(q['api_key'], 'key');
        if (req.url.path == '/works/doi:10.2307/259373') {
          return http.Response(
              jsonEncode({
                'id': 'https://openalex.org/W1',
                'title': 'Social capital',
                'cited_by_count': 500,
                'referenced_works': [for (var i = 100; i < 160; i++) 'https://openalex.org/W$i'],
              }),
              200);
        }
        final filter = q['filter']!;
        if (filter.startsWith('openalex:')) {
          final ids = filter.substring(9).split('|');
          return http.Response(
              jsonEncode({'results': [for (final id in ids.take(ids.length - 1)) work(int.parse(id.substring(1)))]}), 200);
        }
        expect(filter, 'cites:W1');
        expect(q['sort'], 'cited_by_count:desc');
        return http.Response(jsonEncode({'results': [work(7, cited: 90), work(8, cited: 10)]}), 200);
      });
      final api = OpenAlex(apiKey: 'key', client: client);
      final w = (await api.find(doi: 'https://doi.org/10.2307/259373', title: 'Social capital'))!;
      expect(w.id, 'W1');
      expect(w.references, hasLength(60));
      expect(w.citedBy, 500);

      final refs = await api.references(w);
      expect(paths.where((p) => p.contains('openalex:')), hasLength(2)); // 50 + 10
      expect(refs, hasLength(58)); // one per page not known to OpenAlex
      final a = refs.first;
      expect(a.eid, 'openalex:W100');
      expect(a.inScopus, isFalse);
      expect(a.doi, '10.1/p100');
      expect(a.authors, ['Author 100', 'Second Person']);
      expect(a.journal, 'Strategic Management Journal');
      expect(a.issn, '0143-2095');
      expect(a.eissn, '1097-0266');
      expect(a.openAccess, isTrue);

      final citing = await api.citing(w);
      expect([for (final c in citing) c.title], ['Paper 7', 'Paper 8']);
    });

    test('without a known DOI, finds the paper by its title only when the title matches', () async {
      final client = MockClient((req) async {
        if (req.url.path.startsWith('/works/doi:')) return http.Response('{"error":"Not Found"}', 404);
        return http.Response(
            jsonEncode({
              'results': [
                {'id': 'https://openalex.org/W9', 'title': 'Something else entirely', 'referenced_works': []},
                {'id': 'https://openalex.org/W5', 'title': 'Dynamic Capabilities and Strategic Management', 'referenced_works': []},
              ]
            }),
            200);
      });
      final api = OpenAlex(client: client);
      expect((await api.find(doi: '10.9/none', title: 'Dynamic capabilities and strategic management'))!.id, 'W5');
      expect(await api.find(title: 'A completely different paper title'), isNull);
      expect(await api.find(title: 'Short'), isNull); // too short to search by
    });

    test('explains a used-up daily budget and a lost connection', () async {
      final budget = OpenAlex(client: MockClient((_) async => http.Response('', 429)));
      await expectLater(budget.find(doi: '10.1/x'),
          throwsA(isA<OpenAlexException>().having((e) => e.message, 'message', contains('API key'))));
      final offline = OpenAlex(client: MockClient((_) async => throw const SocketExceptionLike()));
      await expectLater(offline.find(doi: '10.1/x'),
          throwsA(isA<OpenAlexException>().having((e) => e.message, 'message', contains('online'))));
    });

    test('cleans DOIs and compares titles', () {
      expect(cleanDoi('https://doi.org/10.1002/SMJ.1'), '10.1002/smj.1');
      expect(cleanDoi('doi:10.1/A'), '10.1/a');
      expect(cleanDoi(' 10.1/a '), '10.1/a');
      expect(sameTitle('Absorptive Capacity: A New Perspective', 'absorptive capacity - a new perspective'), isTrue);
      expect(sameTitle('Absorptive capacity', 'Dynamic capabilities'), isFalse);
    });
  });

  group('Sources panel lists', () {
    final list = [
      articleFromOpenAlex(work(1, cited: 5, journal: 'Journal A'))..ajg = '3',
      articleFromOpenAlex(work(2, cited: 50, journal: 'Journal B')),
      articleFromOpenAlex(work(3, cited: 20, journal: 'Journal C'))..vhb = 'A+',
    ];

    test('filters by text and by ranked journals', () {
      expect([for (final a in filterSources(list, 'journal b')) a.title], ['Paper 2']);
      expect([for (final a in filterSources(list, 'author 3')) a.title], ['Paper 3']);
      expect([for (final a in filterSources(list, '', rankedOnly: true)) a.title], ['Paper 1', 'Paper 3']);
    });

    test('sorts by citations, journal, year and author', () {
      List<String> titles(List<Article> l) => [for (final a in l) a.title];
      expect(titles(sortSources(list, SourcesSort.cited)), ['Paper 2', 'Paper 3', 'Paper 1']);
      expect(titles(sortSources(list, SourcesSort.quality)), ['Paper 3', 'Paper 1', 'Paper 2']);
      expect(titles(sortSources(list, SourcesSort.newest)), ['Paper 3', 'Paper 2', 'Paper 1']);
      expect(titles(sortSources(list, SourcesSort.author)), ['Paper 1', 'Paper 2', 'Paper 3']);
      expect(titles(list), ['Paper 1', 'Paper 2', 'Paper 3']); // the list itself stays as it was
    });
  });
}

class SocketExceptionLike implements Exception {
  const SocketExceptionLike();
}
