import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Which AI the person uses, with their own API key.
enum AiProvider {
  claude('Claude (Anthropic)'),
  openai('ChatGPT (OpenAI)');

  const AiProvider(this.label);
  final String label;
}

class AiException implements Exception {
  const AiException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One question to the AI about one paper. The answer is JSON in the shape of [schema].
///
/// [system] (the person's research profile) and [paper] stay the same across the tasks on one paper,
/// so Claude reads them from its cache after the first task: later tasks cost less and answer sooner.
class AiRequest {
  const AiRequest({
    required this.system,
    required this.paper,
    required this.task,
    required this.schema,
    this.thorough = false,
  });

  final String system;
  final String paper;
  final String task;
  final Map<String, dynamic> schema;

  /// Weighs the paper more carefully (screening decisions); slower.
  final bool thorough;
}

abstract class AiClient {
  Future<Map<String, dynamic>> ask(AiRequest r);
}

const _timeout = Duration(minutes: 4);

Map<String, dynamic> _decode(String text) {
  try {
    final v = jsonDecode(text);
    if (v is Map<String, dynamic>) return v;
  } on FormatException {
    // below
  }
  throw const AiException('The AI gave an answer the app could not read. Try again.');
}

AiException _offline() => const AiException('No connection to the AI. Check the internet connection.');

/// Claude through the Anthropic Messages API (there is no official Dart SDK, so plain HTTPS).
class ClaudeClient implements AiClient {
  ClaudeClient(this.apiKey, {http.Client? client}) : _http = client ?? http.Client();

  final String apiKey;
  final http.Client _http;

  static const model = 'claude-opus-5-5';

  Map<String, dynamic> body(AiRequest r) => {
        'model': model,
        'max_tokens': 16000,
        'system': r.system,
        'output_config': {
          'effort': r.thorough ? 'high' : 'medium',
          'format': {'type': 'json_schema', 'schema': r.schema},
        },
        // a declined request is answered by another Claude model instead of failing
        'fallbacks': 'default',
        'messages': [
          {
            'role': 'user',
            'content': [
              {
                'type': 'text',
                'text': '<paper>\n${r.paper}\n</paper>',
                'cache_control': {'type': 'ephemeral'},
              },
              {'type': 'text', 'text': r.task},
            ],
          },
        ],
      };

  @override
  Future<Map<String, dynamic>> ask(AiRequest r) async {
    final http.Response res;
    try {
      res = await _http
          .post(
            Uri.parse('https://api.anthropic.com/v1/messages'),
            headers: {
              'content-type': 'application/json',
              'x-api-key': apiKey,
              'anthropic-version': '2026-10-21',
              'anthropic-beta': 'server-side-fallback-2026-07-01',
            },
            body: jsonEncode(body(r)),
          )
          .timeout(_timeout);
    } on SocketException {
      throw _offline();
    } on TimeoutException {
      throw const AiException('Claude took too long to answer. Try again.');
    } on http.ClientException {
      throw _offline();
    }
    return parse(res.statusCode, utf8.decode(res.bodyBytes, allowMalformed: true));
  }

  static Map<String, dynamic> parse(int status, String raw) {
    Map<String, dynamic>? j;
    try {
      j = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      j = null;
    }
    if (status != 200) {
      final msg = (j?['error'] as Map?)?['message'] as String?;
      throw AiException(switch (status) {
        401 || 403 => 'Claude did not accept the API key. Check it in Settings.',
        429 => 'Claude is busy or the account has reached its limit. Try again in a minute.',
        529 => 'Claude is overloaded just now. Try again in a minute.',
        _ => 'Claude answered with an error ($status)${msg == null ? '' : ': $msg'}',
      });
    }
    final stop = j?['stop_reason'];
    if (stop == 'refusal') throw const AiException('Claude declined to answer this request.');
    if (stop == 'max_tokens') throw const AiException('The answer was too long and got cut off. Try again.');
    final text = [
      for (final b in (j?['content'] as List?) ?? const [])
        if (b is Map && b['type'] == 'text') b['text'] as String,
    ].join();
    return _decode(text);
  }
}

/// ChatGPT through the OpenAI Chat Completions API, with a JSON schema for the answer.
class OpenAiClient implements AiClient {
  OpenAiClient(this.apiKey, {required this.model, http.Client? client}) : _http = client ?? http.Client();

  final String apiKey;
  final String model;
  final http.Client _http;

  static const defaultModel = 'gpt-5';

  Map<String, dynamic> body(AiRequest r) => {
        'model': model,
        'messages': [
          {'role': 'system', 'content': r.system},
          {'role': 'user', 'content': '<paper>\n${r.paper}\n</paper>\n\n${r.task}'},
        ],
        'response_format': {
          'type': 'json_schema',
          'json_schema': {'name': 'answer', 'strict': true, 'schema': r.schema},
        },
      };

  @override
  Future<Map<String, dynamic>> ask(AiRequest r) async {
    final http.Response res;
    try {
      res = await _http
          .post(
            Uri.parse('https://api.openai.com/v1/chat/completions'),
            headers: {'content-type': 'application/json', 'authorization': 'Bearer $apiKey'},
            body: jsonEncode(body(r)),
          )
          .timeout(_timeout);
    } on SocketException {
      throw _offline();
    } on TimeoutException {
      throw const AiException('ChatGPT took too long to answer. Try again.');
    } on http.ClientException {
      throw _offline();
    }
    return parse(res.statusCode, utf8.decode(res.bodyBytes, allowMalformed: true));
  }

  static Map<String, dynamic> parse(int status, String raw) {
    Map<String, dynamic>? j;
    try {
      j = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      j = null;
    }
    if (status != 200) {
      final msg = (j?['error'] as Map?)?['message'] as String?;
      throw AiException(switch (status) {
        401 || 403 => 'OpenAI did not accept the API key. Check it in Settings.',
        404 => 'OpenAI does not know the model set in Settings${msg == null ? '' : ': $msg'}',
        429 => 'OpenAI is busy or the account has reached its limit. Try again in a minute.',
        _ => 'OpenAI answered with an error ($status)${msg == null ? '' : ': $msg'}',
      });
    }
    final message = (((j?['choices'] as List?)?.firstOrNull as Map?)?['message'] as Map?) ?? const {};
    if (message['refusal'] is String) throw const AiException('ChatGPT declined to answer this request.');
    final finish = (((j?['choices'] as List?)?.firstOrNull as Map?)?['finish_reason']);
    if (finish == 'length') throw const AiException('The answer was too long and got cut off. Try again.');
    return _decode((message['content'] as String?) ?? '');
  }
}
