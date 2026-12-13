import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mendeley_auth.dart';
import 'secrets.dart';

/// The demo: the whole app with sample data, without a Mendeley account or any API key (for trying
/// the app, and for App Review). Mendeley, Scopus and Claude are answered inside the app by
/// [DemoServer]; everything else (OpenAlex, publishers) is the real internet. The demo keeps its own
/// database, and the person's settings are put back when they leave it: their data is never touched.
class Demo {
  static const _flag = 'demo_mode';
  static const _backup = 'demo_saved_prefs';

  /// The sample PDF: Kim & Grabbe (2026), North American Journal of Psychology, CC BY 4.0.
  static const pdfAsset = 'assets/demo/kim-grabbe-2026-single-sample-heuristics.pdf';

  static bool on = false;

  /// Set by main: starts the app again (after the demo was switched on or off).
  static Future<void> Function()? restart;

  /// Reads whether the demo is on; called once before the app starts.
  static void load(SharedPreferences prefs) {
    on = prefs.getBool(_flag) ?? false;
    Secrets.demoValues = on ? _keys() : null;
  }

  /// Where the demo keeps its database and files, apart from the person's own.
  static Future<String> dir() async => p.join((await getApplicationSupportDirectory()).path, 'demo');

  /// Switches the demo on or off and starts the app again.
  static Future<void> set(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value == on) return;
    if (value) {
      // keep the person's settings aside; the demo starts clean, with a sample research profile
      final saved = {for (final k in prefs.getKeys()) k: _typed(prefs.get(k))};
      await prefs.clear();
      await prefs.setString(_backup, jsonEncode(saved));
      for (final e in _profile.entries) {
        await prefs.setString(e.key, e.value);
      }
      await prefs.setBool(_flag, true);
      final d = Directory(await dir());
      if (d.existsSync()) d.deleteSync(recursive: true);
    } else {
      final saved = (jsonDecode(prefs.getString(_backup) ?? '{}') as Map).cast<String, dynamic>();
      await prefs.clear();
      for (final e in saved.entries) {
        await _restore(prefs, e.key, e.value as Map);
      }
    }
    load(prefs);
    await restart?.call();
    if (!value) {
      final d = Directory(await dir());
      if (d.existsSync()) d.deleteSync(recursive: true); // the sample library is gone with the demo
    }
  }

  static Map<String, Object?> _typed(Object? v) => switch (v) {
    bool b => {'t': 'b', 'v': b},
    int i => {'t': 'i', 'v': i},
    double d => {'t': 'd', 'v': d},
    List l => {'t': 'l', 'v': l.map((e) => '$e').toList()},
    _ => {'t': 's', 'v': '$v'},
  };

  static Future<void> _restore(SharedPreferences prefs, String key, Map v) => switch (v['t']) {
    'b' => prefs.setBool(key, v['v'] as bool),
    'i' => prefs.setInt(key, v['v'] as int),
    'd' => prefs.setDouble(key, (v['v'] as num).toDouble()),
    'l' => prefs.setStringList(key, (v['v'] as List).cast<String>()),
    _ => prefs.setString(key, v['v'] as String),
  };

  static Map<String, String> _keys() => {
    Secrets.mendeleyClientId: 'demo',
    Secrets.mendeleyClientSecret: 'demo',
    Secrets.mendeleyToken: jsonEncode(
      MendeleyToken('demo-token', 'demo-refresh', DateTime.now().add(const Duration(days: 3650))).toJson(),
    ),
    Secrets.scopusKey: 'demo',
    Secrets.anthropicKey: 'demo',
  };

  static const _profile = {
    'ai_provider': 'claude',
    'research_topic':
        'How managers judge risks from very little evidence, and how cognitive biases shape '
        'strategic decisions under uncertainty.',
    'research_questions':
        'Which heuristics drive judgments when data are scarce?\n'
        'How can organisations make their decision-makers more resilient to manipulated information?',
    'research_inclusion': 'Peer-reviewed journal articles\nAbout judgment or decision-making under uncertainty',
    'research_exclusion': 'Purely technical studies without a decision-making angle',
  };
}

/// Hands each request to the demo while it is on, otherwise (and for every other site) to the internet.
class SwitchingClient extends http.BaseClient {
  SwitchingClient();

  final _real = IOClient();
  static final demo = DemoServer();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      Demo.on && DemoServer.handles(request.url) ? demo.send(request) : _real.send(request);
}

/// Mendeley, Scopus and Claude with sample data, inside the app.
class DemoServer extends http.BaseClient {
  static bool handles(Uri u) =>
      u.host == 'api.mendeley.com' || u.host == 'api.elsevier.com' || u.host == 'api.anthropic.com';

  final _docs = <Map<String, dynamic>>[for (final d in _sampleLibrary) Map.of(d)];
  final _folders = <Map<String, dynamic>>[
    {'id': 'demo-f-dba', 'name': 'DBA Research'},
    {'id': 'demo-f-thesis', 'name': 'Thesis'},
    {'id': 'demo-f-review', 'name': 'Literature review', 'parent_id': 'demo-f-thesis'},
  ];
  final _inFolder = <String, Set<String>>{
    'demo-f-dba': {'demo-kim', 'demo-teece2007', 'demo-gigerenzer'},
    'demo-f-thesis': {'demo-vial'},
    'demo-f-review': {'demo-cohen', 'demo-warner', 'demo-kim'},
  };
  final _files = <Map<String, dynamic>>[
    {
      'id': 'demo-file-kim',
      'document_id': 'demo-kim',
      'file_name': 'Kim_2026_Single_Sample_Heuristics.pdf',
      'filehash': '23d801d853d74ce60b0eee9ae188dee6be47f18a',
      'size': 255030,
      'created': '2026-12-01T09:00:00Z',
    },
  ];
  final _bytes = <String, List<int>>{};
  final _annotations = <String, Map<String, dynamic>>{};
  var _next = 1;

  String _id(String kind) => 'demo-$kind-${_next++}';
  String get _now => DateTime.now().toUtc().toIso8601String();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = request is http.Request ? request.bodyBytes : await request.finalize().toBytes();
    await Future<void>.delayed(const Duration(milliseconds: 150)); // a little like a network
    return switch (request.url.host) {
      'api.elsevier.com' => _scopus(request.url),
      'api.anthropic.com' => _claude(body),
      _ => _mendeley(request, body),
    };
  }

  http.StreamedResponse _json(Object body, {int status = 200}) => http.StreamedResponse(
    Stream.value(utf8.encode(jsonEncode(body))),
    status,
    headers: {'content-type': 'application/json'},
  );
  http.StreamedResponse _empty(int status) => http.StreamedResponse(const Stream.empty(), status);
  Map<String, dynamic> _body(List<int> b) =>
      b.isEmpty ? {} : (jsonDecode(utf8.decode(b)) as Map).cast<String, dynamic>();

  // ---- Mendeley ----

  Future<http.StreamedResponse> _mendeley(http.BaseRequest r, List<int> raw) async {
    final u = r.url;
    final s = u.pathSegments;
    final m = r.method;
    if (u.path == '/oauth/token') {
      return _json({'access_token': 'demo-token', 'refresh_token': 'demo-refresh', 'expires_in': 315360000});
    }
    if (u.path == '/profiles/me') return _json({'display_name': 'Demo Researcher', 'email': 'demo@example.com'});
    if (u.path == '/catalog') return _json(const []);
    if (u.path == '/documents') {
      if (m == 'POST') {
        final d = {..._body(raw), 'id': _id('doc'), 'created': _now, 'last_modified': _now};
        _docs.add(d);
        return _json(d, status: 201);
      }
      return _json(_docs);
    }
    if (s.length == 2 && s[0] == 'documents' && m == 'PATCH') {
      final i = _docs.indexWhere((d) => d['id'] == s[1]);
      if (i < 0) return _json({'message': 'not found'}, status: 404);
      _docs[i] = {..._docs[i], ..._body(raw), 'last_modified': _now};
      return _json(_docs[i]);
    }
    if (s.length == 3 && s[0] == 'documents' && s[2] == 'trash') {
      _docs.removeWhere((d) => d['id'] == s[1]);
      return _empty(204);
    }
    if (u.path == '/folders') {
      if (m == 'POST') {
        final f = {..._body(raw), 'id': _id('folder')}..removeWhere((_, v) => v == null);
        _folders.add(f);
        return _json(f, status: 201);
      }
      return _json(_folders);
    }
    if (s.length == 3 && s[0] == 'folders' && s[2] == 'documents') {
      final set = _inFolder.putIfAbsent(s[1], () => {});
      if (m == 'POST') {
        set.add(_body(raw)['id'] as String);
        return _empty(201);
      }
      return _json([
        for (final id in set) {'id': id},
      ]);
    }
    if (s.length == 4 && s[0] == 'folders' && m == 'DELETE') {
      _inFolder[s[1]]?.remove(s[3]);
      return _empty(204);
    }
    if (u.path == '/files') {
      if (m == 'POST') {
        final doc = RegExp(r'/documents/([^>]+)>').firstMatch(r.headers['Link'] ?? '')?[1] ?? '';
        final name =
            RegExp(r'filename="([^"]*)"').firstMatch(r.headers['Content-Disposition'] ?? '')?[1] ?? 'paper.pdf';
        final f = {
          'id': _id('file'),
          'document_id': doc,
          'file_name': name,
          'filehash': _id('hash'),
          'size': raw.length,
          'created': _now,
        };
        _files.add(f);
        _bytes[f['id'] as String] = raw;
        return _json(f, status: 201);
      }
      return _json(_files);
    }
    if (s.length == 2 && s[0] == 'files') {
      if (m == 'DELETE') {
        _files.removeWhere((f) => f['id'] == s[1]);
        return _empty(204);
      }
      final bytes =
          _bytes[s[1]] ??
          (s[1] == 'demo-file-kim' ? (await rootBundle.load(Demo.pdfAsset)).buffer.asUint8List() : null);
      if (bytes == null) return _empty(404);
      return http.StreamedResponse(
        Stream.value(bytes),
        200,
        headers: {'content-type': 'application/pdf', 'content-length': '${bytes.length}'},
      );
    }
    if (u.path == '/annotations') {
      if (m == 'POST') {
        final a = {..._body(raw), 'id': _id('note'), 'last_modified': _now, 'profile_id': 'demo'};
        _annotations[a['id'] as String] = a;
        return _json(a, status: 201);
      }
      final doc = u.queryParameters['document_id'];
      return _json([
        for (final a in _annotations.values)
          if (doc == null || a['document_id'] == doc) a,
      ]);
    }
    if (s.length == 2 && s[0] == 'annotations') {
      final a = _annotations[s[1]];
      if (a == null) return _json({'message': 'not found'}, status: 404);
      if (m == 'DELETE') {
        _annotations.remove(s[1]);
        return _empty(204);
      }
      if (m == 'PATCH') _annotations[s[1]] = {...a, ..._body(raw), 'last_modified': _now};
      return _json(_annotations[s[1]]!);
    }
    return _json({'message': 'not in the demo'}, status: 404);
  }

  // ---- Scopus ----

  http.StreamedResponse _scopus(Uri u) {
    if (!u.path.endsWith('/search/scopus')) return _empty(404); // CiteScores: none in the demo
    // only the search terms, not the filters (SUBJAREA(PSYC) would match "psychological")
    final query = u.queryParameters['query'] ?? '';
    final terms = RegExp(r'TITLE-ABS-KEY\(([^)]*)\)').firstMatch(query)?[1] ?? query;
    final words = RegExp(r'[a-z]{4,}').allMatches(terms.toLowerCase()).map((m) => m[0]!).toSet();
    bool hit(Map<String, String> e) {
      final text = '${e['dc:title']} ${e['dc:description']}'.toLowerCase();
      return words.any(text.contains);
    }

    var found = _sampleSearch.where(hit).toList();
    if (found.isEmpty) found = _sampleSearch;
    final start = int.tryParse(u.queryParameters['start'] ?? '0') ?? 0;
    final page = found.skip(start).take(25).toList();
    return _json({
      'search-results': {
        'opensearch:totalResults': '${found.length}',
        'entry': [
          for (final e in page)
            {...e, if (u.queryParameters['view'] != 'COMPLETE') 'dc:description': null}
              ..removeWhere((_, v) => v == null),
        ],
      },
    });
  }

  // ---- Claude ----

  Future<http.StreamedResponse> _claude(List<int> raw) async {
    await Future<void>.delayed(const Duration(seconds: 2)); // the AI "reads"
    final req = _body(raw);
    final content = ((req['messages'] as List).first as Map)['content'] as List;
    final paper = '${(content.first as Map)['text']}';
    final task = '${(content.last as Map)['text']}';
    final sample = paper.contains('Single Sample Heuristics');
    final Map<String, dynamic> answer;
    if (task.startsWith('Choose the')) {
      answer = {'passages': sample ? _passages : const []};
    } else if (task.startsWith('Screen')) {
      answer = sample ? _screening : _notSample('reason');
    } else if (task.startsWith('Fill in')) {
      final fields = [
        for (final l in task.split('\n'))
          if (l.startsWith('- ')) l.substring(2),
      ];
      answer = {
        'fields': [
          for (final f in fields)
            {
              'field': f,
              'value': sample ? (_extraction[f] ?? 'not reported') : 'In the demo, only the sample paper is read.',
            },
        ],
      };
    } else {
      answer = sample ? _summary : {..._notSample('summary'), 'key_points': const [], 'relevance': ''};
    }
    return _json({
      'content': [
        {'type': 'text', 'text': jsonEncode(answer)},
      ],
      'stop_reason': 'end_turn',
    });
  }

  Map<String, dynamic> _notSample(String key) => {
    if (key == 'reason') ...{'decision': 'unclear', 'criteria': const []},
    key:
        'In the demo, the AI answers only for the sample paper “Single Sample Heuristics under Uncertainty”. '
        'With your own Claude or OpenAI key, it reads any paper.',
  };
}

// ---- sample data ----

Map<String, dynamic> _doc(
  String id,
  String title,
  List<String> authors,
  int year,
  String source,
  String doi,
  String abstract,
  String created, {
  bool read = false,
  bool starred = false,
  List<String> tags = const [],
}) => {
  'id': id,
  'title': title,
  'type': 'journal',
  'authors': [
    for (final a in authors)
      {'first_name': a.substring(0, a.lastIndexOf(' ')), 'last_name': a.substring(a.lastIndexOf(' ') + 1)},
  ],
  'year': year,
  'source': source,
  'identifiers': {'doi': doi},
  'abstract': abstract,
  'created': created,
  'last_modified': created,
  'read': read,
  'starred': starred,
  'tags': tags,
};

final _sampleLibrary = [
  _doc(
    'demo-kim',
    'Single Sample Heuristics under Uncertainty: From the Fermi Paradox to Cognitive Warfare',
    ['Daeeun Kim', 'Jeremy W. Grabbe'],
    2026,
    'North American Journal of Psychology',
    '10.65696/001c.160751',
    'A narrative review of the single sample heuristic: drawing conclusions about a whole domain from one '
        'event, or from the absence of events. It compares the Fermi Paradox, where the bias arises naturally, '
        'with cognitive warfare, where adversaries engineer it, and proposes ways to build cognitive resilience.',
    '2026-12-10T09:00:00Z',
    starred: true,
    tags: ['heuristics', 'decision-making'],
  ),
  _doc(
    'demo-teece2007',
    'Explicating dynamic capabilities: the nature and microfoundations of (sustainable) enterprise performance',
    ['David J. Teece'],
    2007,
    'Strategic Management Journal',
    '10.1002/smj.640',
    'Sets out the sensing, seizing and reconfiguring capabilities that let firms keep competitive advantage in '
        'fast-changing markets.',
    '2026-12-08T09:00:00Z',
    read: true,
    tags: ['dynamic capabilities'],
  ),
  _doc(
    'demo-cohen',
    'Absorptive capacity: A new perspective on learning and innovation',
    ['Wesley M. Cohen', 'Daniel A. Levinthal'],
    1990,
    'Administrative Science Quarterly',
    '10.2307/2393553',
    'Argues that a firm\'s ability to recognise, take in and apply outside knowledge depends on what it '
        'already knows.',
    '2026-12-06T09:00:00Z',
    read: true,
  ),
  _doc(
    'demo-vial',
    'Understanding digital transformation: A review and a research agenda',
    ['Gregory Vial'],
    2019,
    'Journal of Strategic Information Systems',
    '10.1016/j.jsis.2019.01.003',
    'Reviews research on digital transformation and builds a framework of its drivers, responses and '
        'outcomes.',
    '2026-12-04T09:00:00Z',
  ),
  _doc(
    'demo-warner',
    'Building dynamic capabilities for digital transformation: An ongoing process of strategic renewal',
    ['Karl S. R. Warner', 'Maximilian Wäger'],
    2019,
    'Long Range Planning',
    '10.1016/j.lrp.2018.12.001',
    'A case study of how established firms build the capabilities that digital transformation needs.',
    '2026-12-02T09:00:00Z',
  ),
  _doc(
    'demo-gigerenzer',
    'Heuristic decision making',
    ['Gerd Gigerenzer', 'Wolfgang Gaissmaier'],
    2011,
    'Annual Review of Psychology',
    '10.1146/annurev-psych-120709-145346',
    'Reviews when simple rules of thumb make better decisions than complex strategies.',
    '2026-11-30T09:00:00Z',
  ),
];

Map<String, String> _hit(
  String eid,
  String doi,
  String title,
  String creator,
  String date,
  String journal,
  String issn,
  int cited,
  String about,
) => {
  'eid': eid,
  'prism:doi': doi,
  'dc:title': title,
  'dc:creator': creator,
  'prism:coverDate': date,
  'prism:publicationName': journal,
  'prism:issn': issn,
  'citedby-count': '$cited',
  'dc:description': about,
};

/// Search results of the demo: well-known articles, most cited first. The citation counts are
/// rounded examples, not live Scopus numbers.
final _sampleSearch = [
  _hit(
    '2-s2.0-demo01',
    '10.1126/science.185.4157.1124',
    'Judgment under uncertainty: Heuristics and biases',
    'Tversky A.',
    '1974-09-27',
    'Science',
    '00368075',
    40000,
    'Describes representativeness, availability and anchoring, the heuristics people use to judge probabilities under uncertainty.',
  ),
  _hit(
    '2-s2.0-demo02',
    '10.1177/014920639101700108',
    'Firm resources and sustained competitive advantage',
    'Barney J.',
    '1991-03-01',
    'Journal of Management',
    '01492063',
    35000,
    'Shows which resources give a firm lasting competitive advantage: valuable, rare, inimitable and non-substitutable ones.',
  ),
  _hit(
    '2-s2.0-demo03',
    '10.1002/(SICI)1097-0266(199708)18:7<509::AID-SMJ882>3.0.CO;2-Z',
    'Dynamic capabilities and strategic management',
    'Teece D.J.',
    '1997-08-01',
    'Strategic Management Journal',
    '01432095',
    30000,
    'Introduces dynamic capabilities: how firms integrate, build and reconfigure competences in rapidly changing environments.',
  ),
  _hit(
    '2-s2.0-demo04',
    '10.2307/2393553',
    'Absorptive capacity: A new perspective on learning and innovation',
    'Cohen W.M.',
    '1990-03-01',
    'Administrative Science Quarterly',
    '00018392',
    28000,
    'Explains how prior related knowledge lets firms recognise, absorb and apply new external knowledge.',
  ),
  _hit(
    '2-s2.0-demo05',
    '10.1037/0021-9010.88.5.879',
    'Common method biases in behavioral research: A critical review of the literature and recommended remedies',
    'Podsakoff P.M.',
    '2003-10-01',
    'Journal of Applied Psychology',
    '00219010',
    27000,
    'Reviews where common method bias comes from in survey research and how to control it.',
  ),
  _hit(
    '2-s2.0-demo06',
    '10.1002/smj.640',
    'Explicating dynamic capabilities: the nature and microfoundations of (sustainable) enterprise performance',
    'Teece D.J.',
    '2007-12-01',
    'Strategic Management Journal',
    '01432095',
    12000,
    'Breaks dynamic capabilities down into sensing, seizing and reconfiguring, with their microfoundations.',
  ),
  _hit(
    '2-s2.0-demo07',
    '10.2307/2666999',
    'Psychological safety and learning behavior in work teams',
    'Edmondson A.',
    '1999-06-01',
    'Administrative Science Quarterly',
    '00018392',
    11000,
    'Finds that team psychological safety supports learning behaviour, which in turn supports team performance.',
  ),
  _hit(
    '2-s2.0-demo08',
    '10.1002/1097-0266(200010/11)21:10/11<1105::AID-SMJ133>3.0.CO;2-E',
    'Dynamic capabilities: what are they?',
    'Eisenhardt K.M.',
    '2000-10-01',
    'Strategic Management Journal',
    '01432095',
    11000,
    'Argues that dynamic capabilities are identifiable processes whose form depends on how dynamic the market is.',
  ),
  _hit(
    '2-s2.0-demo09',
    '10.1146/annurev-psych-120709-145346',
    'Heuristic decision making',
    'Gigerenzer G.',
    '2011-01-01',
    'Annual Review of Psychology',
    '00664308',
    3500,
    'Reviews when ignoring information leads to better decisions, and which simple heuristics people use.',
  ),
  _hit(
    '2-s2.0-demo10',
    '10.1016/j.jsis.2019.01.003',
    'Understanding digital transformation: A review and a research agenda',
    'Vial G.',
    '2019-06-01',
    'Journal of Strategic Information Systems',
    '09638687',
    3000,
    'Builds a framework of how digital technologies trigger strategic responses and change in organisations.',
  ),
  _hit(
    '2-s2.0-demo11',
    '10.1016/j.jbusres.2019.09.022',
    'Digital transformation: A multidisciplinary reflection and research agenda',
    'Verhoef P.C.',
    '2021-01-01',
    'Journal of Business Research',
    '01482963',
    2800,
    'Describes three phases of digital transformation and the resources and strategies each needs.',
  ),
  _hit(
    '2-s2.0-demo12',
    '10.1016/j.lrp.2018.12.001',
    'Building dynamic capabilities for digital transformation: An ongoing process of strategic renewal',
    'Warner K.S.R.',
    '2019-06-01',
    'Long Range Planning',
    '00246301',
    2000,
    'Shows how incumbent firms build sensing, seizing and transforming capabilities for digital transformation.',
  ),
];

// What the demo's AI says about the sample paper. The quotes are the paper's own words (CC BY 4.0).
const _passages = [
  {
    'quote':
        'The SSH refers to the cognitive tendency to generalize from a single observation—or even the absence of '
        'an observation—to an entire population.',
    'kind': 'definition',
    'why': 'The core definition of the heuristic your research question is about.',
  },
  {
    'quote': 'This article is intended as a narrative and conceptual review rather than a systematic review.',
    'kind': 'method',
    'why': 'Tells you how much weight its claims can carry: it is not a systematic review.',
  },
  {
    'quote': 'The bias is most pronounced under conditions of information scarcity.',
    'kind': 'finding',
    'why': 'Links the bias to scarce data, the setting of your managerial decisions.',
  },
  {
    'quote':
        'In such environments, single events acquire explanatory force far beyond their statistical relevance '
        '(Kahneman, 2011; Gigerenzer, 2008).',
    'kind': 'finding',
    'why': 'Explains why one vivid incident can dominate a strategic judgment.',
  },
  {
    'quote':
        'Therefore, further research is warranted to examine the role of impulsivity in decision-making processes '
        'involving SSH.',
    'kind': 'gap',
    'why': 'A research gap you could take up in your own study.',
  },
  {
    'quote': 'This absence of evidence has often been taken—implicitly or explicitly—as evidence of absence.',
    'kind': 'finding',
    'why': 'The same error as reading "no incidents" as "no risk" in organisations.',
  },
  {
    'quote': 'SSH should not be understood as a definitive solution to the Fermi Paradox.',
    'kind': 'limitation',
    'why': 'The authors limit their own claim; cite it with that caveat.',
  },
  {
    'quote':
        'CW refers to the systematic targeting of human cognition, perception, and decision-making, often '
        'leveraging psychological biases to achieve advantage without direct kinetic force (Claverie & Du Cluzel, '
        '2022; Masakowski & Blatny, 2023).',
    'kind': 'definition',
    'why': 'A citable definition of cognitive warfare for manipulated information.',
  },
];

const _screening = {
  'decision': 'include',
  'reason':
      'A peer-reviewed journal article about judgment under uncertainty; it bears directly on how scarce '
      'evidence shapes decisions.',
  'criteria': [
    {
      'criterion': 'Include: Peer-reviewed journal articles',
      'met': 'yes',
      'evidence': 'Published in the North American Journal of Psychology (2026, Vol. 28, No. 2).',
    },
    {
      'criterion': 'Include: About judgment or decision-making under uncertainty',
      'met': 'yes',
      'evidence': 'It reviews how people generalise from a single event when information is scarce.',
    },
    {
      'criterion': 'Exclude: Purely technical studies without a decision-making angle',
      'met': 'no',
      'evidence': 'It is a conceptual review centred on decision-making biases.',
    },
  ],
};

const _extraction = {
  'Research question':
      'How does single-sample reasoning appear naturally (the Fermi Paradox) and how is it exploited '
      'deliberately (cognitive warfare)?',
  'Theory or framework': 'Heuristics and biases (Tversky & Kahneman), ecological rationality (Gigerenzer).',
  'Method': 'Narrative and conceptual review, not a systematic review.',
  'Sample and context': 'Literature from cognitive psychology, decision science, neuroscience and military studies.',
  'Key findings':
      'The bias is strongest when information is scarce, under time pressure and with vivid single events; '
      'adversaries can engineer it.',
  'Contribution': 'Links a scientific puzzle and a military threat under one cognitive mechanism.',
  'Limitations': 'Conceptual only; the authors do not offer SSH as a definitive solution to the Fermi Paradox.',
};

const _summary = {
  'summary':
      'Kim and Grabbe review the single sample heuristic: judging a whole domain from one event, or from the '
      'absence of events. They show it at work naturally in the Fermi Paradox, where no signal from aliens is read '
      'as no aliens, and deliberately in cognitive warfare, where adversaries curate vivid incidents to steer '
      'threat judgments. Drawing on cognitive psychology and neuroscience, they argue that information scarcity, '
      'time pressure and emotional salience strengthen the bias, and they propose training and resilience '
      'measures. The paper is a conceptual review rather than an empirical study.',
  'key_points': [
    'Defines the single sample heuristic and separates it from availability and representativeness.',
    'Information scarcity, time pressure and vivid events make the bias stronger.',
    'The same mechanism can arise naturally or be engineered by an adversary.',
    'Calls for research on impulsivity in single-sample decisions.',
  ],
  'relevance':
      'It offers a mechanism for how managers over-generalise from one incident, and a vocabulary for '
      'resilience against manipulated information.',
};
