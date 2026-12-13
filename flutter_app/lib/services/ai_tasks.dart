import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../api/ai.dart';
import '../data/annotations.dart';

/// What the person researches, from Settings: every AI task reads the paper against it.
class ResearchProfile {
  const ResearchProfile({
    this.topic = '',
    this.questions = '',
    this.include = '',
    this.exclude = '',
    this.fields = defaultFields,
  });

  final String topic, questions, include, exclude;

  /// The data extraction form: one field per line.
  final String fields;

  static const defaultFields = 'Research question\nTheory or framework\nMethod\nSample and context\n'
      'Key findings\nContribution\nLimitations';

  bool get isEmpty => topic.trim().isEmpty && questions.trim().isEmpty;

  List<String> get fieldList =>
      [for (final l in fields.split('\n')) if (l.trim().isNotEmpty) l.trim()];

  List<String> get criteria => [
        for (final l in include.split('\n')) if (l.trim().isNotEmpty) 'Include: ${l.trim()}',
        for (final l in exclude.split('\n')) if (l.trim().isNotEmpty) 'Exclude: ${l.trim()}',
      ];

  /// The instructions every task shares (kept the same, so Claude caches them with the paper).
  String get system {
    String part(String title, String text) => text.trim().isEmpty ? '' : '\n\n$title:\n${text.trim()}';
    return 'You help a doctoral researcher (DBA) with a systematic literature review. '
        'You read the academic paper they give you and answer only from its text. '
        'Never add facts that are not in the paper; say "not reported" when the paper does not say.'
        '${part('Their research topic', topic)}'
        '${part('Their research questions', questions)}'
        '${part('Inclusion criteria', include)}'
        '${part('Exclusion criteria', exclude)}';
  }
}

// ---- auto-highlight ----

/// What a highlighted passage is. Every kind gets the AI's own colour, so AI highlights stand apart
/// from the person's; the kind is shown when the highlight is opened.
enum PassageKind {
  finding('Finding'),
  method('Method'),
  definition('Definition'),
  gap('Research gap'),
  limitation('Limitation');

  const PassageKind(this.label);
  final String label;
  HighlightColor get colour => aiHighlightColor;
}

class AiPassage {
  AiPassage(this.quote, this.kind, this.why);
  final String quote;
  final PassageKind kind;
  final String why;
}

/// The AI's passage behind a highlight (by its quoted text), from the paper's saved AI results.
/// Mendeley turns a highlight that carries text into a note, so the AI's reason is not stored on
/// the highlight but found here again.
AiPassage? aiPassageFor(Map<String, dynamic> results, String quote) {
  final h = results['highlights'];
  if (h is! Map || quote.trim().isEmpty) return null;
  String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');
  final q = norm(quote);
  if (q.length < 20) return null;
  for (final p in parsePassages(h.cast<String, dynamic>())) {
    final n = norm(p.quote);
    if (n.contains(q.substring(0, q.length.clamp(0, 60))) || q.contains(n.substring(0, n.length.clamp(0, 60)))) return p;
  }
  return null;
}

AiRequest highlightRequest(ResearchProfile p, String paper) => AiRequest(
      system: p.system,
      paper: paper,
      task: 'Choose the 8 to 15 passages of this paper that matter most for my review: key findings, '
          'how the study was done, definitions of central concepts, research gaps it names, and its '
          'limitations. Quote each passage exactly as it appears in the paper, character for character: '
          'one to three whole consecutive sentences, no ellipses, no changes, nothing from the reference '
          'list. For each, say in one short sentence why it matters for my research.',
      schema: {
        'type': 'object',
        'properties': {
          'passages': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'quote': {'type': 'string'},
                'kind': {
                  'type': 'string',
                  'enum': [for (final k in PassageKind.values) k.name],
                },
                'why': {'type': 'string'},
              },
              'required': ['quote', 'kind', 'why'],
              'additionalProperties': false,
            },
          },
        },
        'required': ['passages'],
        'additionalProperties': false,
      },
    );

List<AiPassage> parsePassages(Map<String, dynamic> j) => [
      for (final p in (j['passages'] as List?) ?? const [])
        if (p is Map && (p['quote'] as String? ?? '').trim().isNotEmpty)
          AiPassage(
            (p['quote'] as String).trim(),
            PassageKind.values.firstWhere((k) => k.name == p['kind'], orElse: () => PassageKind.finding),
            (p['why'] as String? ?? '').trim(),
          ),
    ];

// ---- screening ----

enum ScreenDecision { include, exclude, unclear }

AiRequest screeningRequest(ResearchProfile p, String paper) => AiRequest(
      system: p.system,
      paper: paper,
      thorough: true,
      task: 'Screen this paper for my systematic review against my inclusion and exclusion criteria. '
          'Check each criterion on its own and give the evidence from the paper. Then decide: include, '
          'exclude, or unclear when the paper does not say enough. Give the main reason in one or two sentences.',
      schema: {
        'type': 'object',
        'properties': {
          'decision': {
            'type': 'string',
            'enum': [for (final d in ScreenDecision.values) d.name],
          },
          'reason': {'type': 'string'},
          'criteria': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'criterion': {'type': 'string'},
                'met': {
                  'type': 'string',
                  'enum': ['yes', 'no', 'unclear'],
                },
                'evidence': {'type': 'string'},
              },
              'required': ['criterion', 'met', 'evidence'],
              'additionalProperties': false,
            },
          },
        },
        'required': ['decision', 'reason', 'criteria'],
        'additionalProperties': false,
      },
    );

// ---- data extraction ----

AiRequest extractionRequest(ResearchProfile p, String paper) => AiRequest(
      system: p.system,
      paper: paper,
      task: 'Fill in my data extraction form for this paper. The fields, in this order:\n'
          '${p.fieldList.map((f) => '- $f').join('\n')}\n'
          'Answer each field in one to three sentences from the paper; write "not reported" when it says nothing.',
      schema: {
        'type': 'object',
        'properties': {
          'fields': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'field': {'type': 'string'},
                'value': {'type': 'string'},
              },
              'required': ['field', 'value'],
              'additionalProperties': false,
            },
          },
        },
        'required': ['fields'],
        'additionalProperties': false,
      },
    );

/// The answers by field name, in the order of the form; fields the AI left out are empty.
Map<String, String> parseExtraction(Map<String, dynamic> j, List<String> fields) {
  final got = <String, String>{
    for (final f in (j['fields'] as List?) ?? const [])
      if (f is Map) '${f['field']}'.trim().toLowerCase(): '${f['value'] ?? ''}'.trim(),
  };
  return {for (final f in fields) f: got[f.toLowerCase()] ?? ''};
}

// ---- summary ----

AiRequest summaryRequest(ResearchProfile p, String paper) => AiRequest(
      system: p.system,
      paper: paper,
      task: 'Summarise this paper for my literature review in about 150 words: its question, how it was '
          'studied, what it found and what it adds. Then list three to six key points, and say in one or '
          'two sentences how it relates to my research.',
      schema: {
        'type': 'object',
        'properties': {
          'summary': {'type': 'string'},
          'key_points': {
            'type': 'array',
            'items': {'type': 'string'},
          },
          'relevance': {'type': 'string'},
        },
        'required': ['summary', 'key_points', 'relevance'],
        'additionalProperties': false,
      },
    );

/// The summary as the text of the paper's note.
String summaryNote(Map<String, dynamic> j) {
  final points = [for (final k in (j['key_points'] as List?) ?? const []) '• $k'];
  return [
    'AI summary',
    '${j['summary'] ?? ''}'.trim(),
    if (points.isNotEmpty) points.join('\n'),
    if ('${j['relevance'] ?? ''}'.trim().isNotEmpty) 'For my research: ${'${j['relevance']}'.trim()}',
  ].join('\n\n');
}

// ---- results kept on this device ----

/// The screening, extraction and summary of each paper, kept on this device (not in Mendeley).
class AiResults {
  AiResults(this._prefs);
  final SharedPreferences _prefs;

  static const _prefix = 'ai_result:';

  Map<String, dynamic> of(String paperId) {
    final raw = _prefs.getString('$_prefix$paperId');
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, dynamic>();
    } catch (_) {
      return {};
    }
  }

  Future<void> put(String paperId, String task, Map<String, dynamic> value, {String? title}) async {
    final all = of(paperId)
      ..[task] = value
      ..['at_$task'] = DateTime.now().toIso8601String();
    if (title != null) all['title'] = title;
    await _prefs.setString('$_prefix$paperId', jsonEncode(all));
  }

  Iterable<(String, Map<String, dynamic>)> get all sync* {
    for (final k in _prefs.getKeys()) {
      if (k.startsWith(_prefix)) yield (k.substring(_prefix.length), of(k.substring(_prefix.length)));
    }
  }

  /// One row per screened or extracted paper: title, decision, reason, then the extraction fields.
  String csv(List<String> fields) {
    String cell(Object? v) {
      final s = '${v ?? ''}';
      return s.contains(RegExp(r'[",\n\r]')) ? '"${s.replaceAll('"', '""')}"' : s;
    }

    final rows = <List<Object?>>[
      ['Title', 'Screening', 'Reason', ...fields],
    ];
    for (final (_, r) in all) {
      final s = (r['screening'] as Map?) ?? const {};
      final e = (r['extraction'] as Map?) ?? const {};
      if (s.isEmpty && e.isEmpty) continue;
      rows.add([r['title'], s['decision'], s['reason'], for (final f in fields) e[f]]);
    }
    return '${rows.map((r) => r.map(cell).join(',')).join('\r\n')}\r\n';
  }
}
