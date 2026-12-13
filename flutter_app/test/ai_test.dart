import 'dart:convert';

import 'package:dba_research/api/ai.dart';
import 'package:dba_research/data/annotations.dart';
import 'package:dba_research/services/ai_tasks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _profile = ResearchProfile(
  topic: 'Dynamic capabilities in family SMEs',
  questions: 'How do family SMEs sense change?',
  include: 'Empirical study\nSMEs',
  exclude: 'Not in English',
);

void main() {
  test('AI highlights have their own colour, never offered for the person\'s highlights', () {
    for (final k in PassageKind.values) {
      expect(isAiColour(k.colour.color), isTrue);
    }
    for (final c in highlightColors) {
      expect(isAiColour(c.color), isFalse);
    }
  });

  group('research profile', () {
    test('the shared instructions carry the topic and the criteria', () {
      expect(_profile.system, contains('Dynamic capabilities in family SMEs'));
      expect(_profile.system, contains('Inclusion criteria:\nEmpirical study\nSMEs'));
      expect(_profile.criteria, ['Include: Empirical study', 'Include: SMEs', 'Exclude: Not in English']);
      expect(const ResearchProfile().fieldList, contains('Key findings'));
    });
  });

  group('Claude', () {
    test('sends the paper cached, the task after it, and a JSON schema for the answer', () async {
      late Map<String, dynamic> sent;
      late Map<String, String> headers;
      final client = ClaudeClient('sk-test', client: MockClient((r) async {
        sent = jsonDecode(r.body) as Map<String, dynamic>;
        headers = r.headers;
        return http.Response(
            jsonEncode({
              'stop_reason': 'end_turn',
              'content': [
                {'type': 'thinking', 'thinking': ''},
                {'type': 'text', 'text': '{"summary":"S","key_points":["a"],"relevance":"R"}'},
              ],
            }),
            200);
      }));
      final answer = await client.ask(summaryRequest(_profile, 'PAPER TEXT'));
      expect(answer['summary'], 'S');
      expect(headers['x-api-key'], 'sk-test');
      expect(headers['anthropic-version'], '2026-10-21');
      expect(sent['model'], 'claude-opus-5-5');
      expect(sent['fallbacks'], 'default');
      expect(sent.containsKey('thinking'), isFalse);
      expect((sent['output_config'] as Map)['format']['type'], 'json_schema');
      final content = (sent['messages'] as List).single['content'] as List;
      expect(content.first['text'], contains('PAPER TEXT'));
      expect(content.first['cache_control'], {'type': 'ephemeral'});
      expect(content.last['text'], startsWith('Summarise'));
    });

    test('a refusal, a cut-off answer and a wrong key become messages', () {
      expect(() => ClaudeClient.parse(200, '{"stop_reason":"refusal","content":[]}'),
          throwsA(isA<AiException>().having((e) => e.message, 'message', contains('declined'))));
      expect(() => ClaudeClient.parse(200, '{"stop_reason":"max_tokens","content":[]}'),
          throwsA(isA<AiException>().having((e) => e.message, 'message', contains('cut off'))));
      expect(() => ClaudeClient.parse(401, '{"error":{"message":"invalid x-api-key"}}'),
          throwsA(isA<AiException>().having((e) => e.message, 'message', contains('API key'))));
    });
  });

  group('OpenAI', () {
    test('asks with a strict JSON schema and reads the message', () async {
      late Map<String, dynamic> sent;
      final client = OpenAiClient('sk-o', model: 'gpt-test', client: MockClient((r) async {
        sent = jsonDecode(r.body) as Map<String, dynamic>;
        return http.Response(
            jsonEncode({
              'choices': [
                {
                  'finish_reason': 'stop',
                  'message': {'content': '{"decision":"include","reason":"fits","criteria":[]}'},
                },
              ],
            }),
            200);
      }));
      final answer = await client.ask(screeningRequest(_profile, 'P'));
      expect(answer['decision'], 'include');
      expect(sent['model'], 'gpt-test');
      expect((sent['response_format'] as Map)['json_schema']['strict'], isTrue);
    });

    test('a refusal becomes a message', () {
      expect(
          () => OpenAiClient.parse(200, jsonEncode({
                'choices': [
                  {'message': {'refusal': 'no', 'content': null}},
                ],
              })),
          throwsA(isA<AiException>()));
    });
  });

  test('every schema is strict: all properties required, no others allowed', () {
    void check(Object? s) {
      if (s is! Map) return;
      if (s['type'] == 'object') {
        expect(s['additionalProperties'], false);
        expect((s['required'] as List).toSet(), (s['properties'] as Map).keys.toSet());
        for (final v in (s['properties'] as Map).values) {
          check(v);
        }
      }
      if (s['type'] == 'array') check(s['items']);
    }

    for (final r in [
      highlightRequest(_profile, ''),
      screeningRequest(_profile, ''),
      extractionRequest(_profile, ''),
      summaryRequest(_profile, ''),
    ]) {
      check(r.schema);
    }
  });

  test('passages, extraction fields and the summary note are read from the answers', () {
    final p = parsePassages({
      'passages': [
        {'quote': ' Firms adapt. ', 'kind': 'gap', 'why': 'names a gap'},
        {'quote': '', 'kind': 'method', 'why': 'empty: left out'},
        {'quote': 'Odd kind.', 'kind': 'other', 'why': ''},
      ],
    });
    expect(p.map((x) => x.quote), ['Firms adapt.', 'Odd kind.']);
    expect(p.first.kind, PassageKind.gap);
    expect(p.last.kind, PassageKind.finding);

    final e = parseExtraction({
      'fields': [
        {'field': 'method', 'value': 'Case study'},
      ],
    }, ['Method', 'Sample']);
    expect(e, {'Method': 'Case study', 'Sample': ''});

    expect(summaryNote({'summary': 'S.', 'key_points': ['a', 'b'], 'relevance': 'R.'}),
        'AI summary\n\nS.\n\n• a\n• b\n\nFor my research: R.');
  });

  test('screening and extraction export as one CSV table', () async {
    SharedPreferences.setMockInitialValues({});
    final results = AiResults(await SharedPreferences.getInstance());
    await results.put('d1', 'screening', {'decision': 'include', 'reason': 'fits, "well"'}, title: 'Paper A');
    await results.put('d1', 'extraction', {'Method': 'Survey'});
    await results.put('d2', 'summary', {'summary': 'only a summary'}, title: 'Paper B');
    expect(results.csv(['Method']),
        'Title,Screening,Reason,Method\r\nPaper A,include,"fits, ""well""",Survey\r\n');
  });

  test('the AI reason of a highlight is found again by its quote', () {
    final results = {
      'highlights': {
        'passages': [
          {'quote': 'Four distinct value dimensions emerged that were termed emotional, social, quality and price.', 'kind': 'finding', 'why': 'Core result.'},
        ],
      },
    };
    final p = aiPassageFor(results, 'Four distinct, value dimensions emerged that were termed emotional, social,');
    expect(p?.why, 'Core result.');
    expect(aiPassageFor(results, 'Something else entirely that the AI never quoted.'), isNull);
    expect(aiPassageFor(const {}, 'Four distinct value dimensions emerged'), isNull);
  });
}
