import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'scopus.dart' show Article, cleanAbstract, formatIssn;

const _base = 'https://api.openalex.org';

/// The fields of a work the app uses; asking only for these keeps each answer small.
const _fields =
    'id,doi,title,publication_year,authorships,primary_location,cited_by_count,open_access,abstract_inverted_index';

class OpenAlexException implements Exception {
  const OpenAlexException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A paper as OpenAlex knows it: its id, and the ids of the works in its reference list.
class OpenAlexWork {
  OpenAlexWork({required this.id, required this.title, required this.references, required this.citedBy});

  /// The short id, e.g. W2108183214.
  final String id;
  final String title;
  final List<String> references;
  final int citedBy;
}

/// OpenAlex: the reference lists of papers ("backward") and the papers that cite them ("forward").
/// Free and without an account; an API key (optional) gives the person a daily budget of their own
/// instead of the one shared by everyone on the same network.
class OpenAlex {
  OpenAlex({this.apiKey, http.Client? client}) : _http = client ?? http.Client();

  final String? apiKey;
  final http.Client _http;

  Future<Map<String, dynamic>?> _get(String path, Map<String, String> query) async {
    final uri = Uri.parse('$_base$path').replace(queryParameters: {
      ...query,
      if (apiKey != null && apiKey!.isNotEmpty) 'api_key': apiKey!,
    });
    final http.Response r;
    try {
      r = await _http.get(uri).timeout(const Duration(seconds: 25));
    } on TimeoutException {
      throw const OpenAlexException('OpenAlex did not answer. Try again in a moment.');
    } catch (_) {
      throw const OpenAlexException('No connection to OpenAlex. Are you online?');
    }
    if (r.statusCode == 404) return null;
    if (r.statusCode == 429) {
      throw const OpenAlexException(
          'OpenAlex’s free daily budget is used up for today. A free OpenAlex API key (Settings) gives you your own.');
    }
    if (r.statusCode != 200) throw OpenAlexException('OpenAlex answered with error ${r.statusCode}.');
    return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
  }

  /// The work with [doi], else the one whose title is [title]; null when OpenAlex has neither.
  Future<OpenAlexWork?> find({String? doi, String? title}) async {
    const select = 'id,title,referenced_works,cited_by_count';
    if (doi != null && doi.trim().isNotEmpty) {
      final w = await _get('/works/doi:${cleanDoi(doi)}', {'select': select});
      if (w != null) return _work(w);
    }
    if (title == null || title.trim().length < 12) return null;
    final found = await _get('/works', {'search': title.trim(), 'per_page': '3', 'select': select});
    for (final w in (found?['results'] as List?) ?? const []) {
      if (sameTitle(title, (w as Map)['title'] as String? ?? '')) return _work(w.cast<String, dynamic>());
    }
    return null;
  }

  OpenAlexWork _work(Map<String, dynamic> w) => OpenAlexWork(
        id: shortId(w['id'] as String),
        title: (w['title'] as String?) ?? '',
        references: [for (final r in (w['referenced_works'] as List?) ?? const []) shortId(r as String)],
        citedBy: (w['cited_by_count'] as num?)?.toInt() ?? 0,
      );

  /// The abstracts OpenAlex has for these DOIs, by lower-case DOI (50 DOIs per request). Publishers
  /// such as Elsevier do not give OpenAlex their abstracts, so some stay missing.
  Future<Map<String, String>> abstracts(Iterable<String> dois) async {
    final todo = {for (final d in dois) cleanDoi(d)}.where((d) => d.isNotEmpty && !d.contains(RegExp(r'[|,]'))).toList();
    final out = <String, String>{};
    for (var i = 0; i < todo.length; i += 50) {
      final batch = todo.skip(i).take(50).join('|');
      final page = await _get('/works', {'filter': 'doi:$batch', 'per_page': '50', 'select': 'doi,abstract_inverted_index'});
      for (final w in (page?['results'] as List?) ?? const []) {
        final m = (w as Map).cast<String, dynamic>();
        final text = abstractFromIndex(m['abstract_inverted_index']);
        if (m['doi'] is String && text != null) out[cleanDoi(m['doi'] as String)] = text;
      }
    }
    return out;
  }

  /// The works in [work]'s reference list that OpenAlex knows (50 per request).
  Future<List<Article>> references(OpenAlexWork work) async {
    final out = <Article>[];
    for (var i = 0; i < work.references.length; i += 50) {
      final ids = work.references.skip(i).take(50).join('|');
      final page = await _get('/works', {'filter': 'openalex:$ids', 'per_page': '50', 'select': _fields});
      for (final w in (page?['results'] as List?) ?? const []) {
        out.add(articleFromOpenAlex((w as Map).cast<String, dynamic>()));
      }
    }
    return out;
  }

  /// The works that cite [work], most cited first, at most [max] of them.
  Future<List<Article>> citing(OpenAlexWork work, {int max = 100}) async {
    final page = await _get('/works', {
      'filter': 'cites:${work.id}',
      'sort': 'cited_by_count:desc',
      'per_page': '${max.clamp(1, 200)}',
      'select': _fields,
    });
    return [
      for (final w in (page?['results'] as List?) ?? const []) articleFromOpenAlex((w as Map).cast<String, dynamic>()),
    ];
  }
}

/// An OpenAlex work as an [Article], so it shows and is added like a search result. Its eid is
/// "openalex:W…" (it has no Scopus id).
Article articleFromOpenAlex(Map<String, dynamic> w) {
  final location = (w['primary_location'] as Map?)?.cast<String, dynamic>();
  final source = (location?['source'] as Map?)?.cast<String, dynamic>();
  final issns = [for (final i in (source?['issn'] as List?) ?? const []) '$i'];
  final doi = w['doi'] as String?;
  return Article(
    eid: 'openalex:${shortId(w['id'] as String)}',
    doi: doi == null ? null : cleanDoi(doi),
    title: (w['title'] as String?)?.trim().isNotEmpty == true ? (w['title'] as String).trim() : 'Untitled',
    authors: [
      for (final a in (w['authorships'] as List?) ?? const [])
        if (((a as Map)['author'] as Map?)?['display_name'] case final String name) name,
    ],
    year: (w['publication_year'] as num?)?.toInt(),
    journal: source?['display_name'] as String?,
    issn: formatIssn(issns.firstOrNull ?? source?['issn_l'] as String?),
    eissn: formatIssn(issns.length > 1 ? issns[1] : null),
    citedBy: (w['cited_by_count'] as num?)?.toInt() ?? 0,
    openAccess: ((w['open_access'] as Map?)?['is_oa']) == true,
    abstract: abstractFromIndex(w['abstract_inverted_index']),
  );
}

/// OpenAlex keeps an abstract as an inverted index (each word with its positions); this puts the
/// words back in order.
String? abstractFromIndex(Object? index) {
  if (index is! Map || index.isEmpty) return null;
  final words = <int, String>{};
  index.forEach((word, positions) {
    for (final p in (positions as List?) ?? const []) {
      if (p is num) words[p.toInt()] = '$word';
    }
  });
  final text = ([...words.keys]..sort()).map((p) => words[p]).join(' ');
  final cleaned = cleanAbstract(text);
  return cleaned == null || cleaned.length < 80 ? null : cleaned; // a few words are no abstract
}

/// "https://openalex.org/W123" → "W123".
String shortId(String id) => id.split('/').last;

/// "https://doi.org/10.1/ABC" → "10.1/abc".
String cleanDoi(String doi) => doi.trim().replaceFirst(RegExp(r'^(https?://(dx\.)?doi\.org/|doi:)', caseSensitive: false), '').toLowerCase();

/// Whether two titles are the same paper's, whatever their case, punctuation and spacing.
bool sameTitle(String a, String b) {
  String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');
  final x = norm(a), y = norm(b);
  return x.isNotEmpty && (x == y || (x.length > 30 && (x.startsWith(y) || y.startsWith(x)) && (x.length - y.length).abs() < 40));
}
