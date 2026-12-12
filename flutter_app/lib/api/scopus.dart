import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

const _base = 'https://api.elsevier.com/content';

class ScopusException implements Exception {
  const ScopusException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One search result, with the journal ratings and metrics added after the search.
class Article {
  Article({
    required this.eid,
    this.doi,
    required this.title,
    this.authors = const [],
    this.year,
    this.journal,
    this.issn,
    this.eissn,
    this.citedBy = 0,
    this.openAccess = false,
  });

  final String eid;
  final String? doi;
  final String title;
  final List<String> authors;
  final int? year;
  final String? journal;
  final String? issn;
  final String? eissn;
  final int citedBy;
  final bool openAccess;

  String? ajg;
  String? vhb;
  double? citescore;

  /// Whether the article came from Scopus (and so has a Scopus page); else it came from OpenAlex.
  bool get inScopus => !eid.startsWith('openalex:');

  /// Scopus record page and the list of citing articles.
  String get scopusUrl => 'https://www.scopus.com/inward/record.uri?partnerID=HzOxMe3b&scp=$_scp&origin=inward';
  String get citedByUrl => 'https://www.scopus.com/inward/citedby.uri?partnerID=HzOxMe3b&scp=$_scp&origin=inward';
  String get _scp => eid.split('-').last;
  String get scholarUrl => 'https://scholar.google.com/scholar?q=${Uri.encodeQueryComponent(doi ?? title)}';

  factory Article.fromEntry(Map<String, dynamic> e) {
    final doi = e['prism:doi'] as String?;
    final date = e['prism:coverDate'] as String?;
    return Article(
      eid: e['eid'] as String,
      doi: doi?.toLowerCase(),
      title: (e['dc:title'] as String?) ?? 'Untitled',
      authors: [if (e['dc:creator'] != null) e['dc:creator'] as String],
      year: date != null && date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null,
      journal: e['prism:publicationName'] as String?,
      issn: formatIssn(e['prism:issn'] as String?),
      eissn: formatIssn(e['prism:eIssn'] as String?),
      citedBy: int.tryParse('${e['citedby-count'] ?? 0}') ?? 0,
      openAccess: ['1', 'true'].contains('${e['openaccess'] ?? '0'}'),
    );
  }
}

String? formatIssn(String? v) {
  if (v == null || v.trim().isEmpty) return null;
  final s = v.replaceAll('-', '').trim().toUpperCase();
  return s.length == 8 ? '${s.substring(0, 4)}-${s.substring(4)}' : s;
}

/// A Scopus advanced-search query. With [raw], [keywords] is used as a full Scopus query.
String buildQuery(String keywords,
    {int? yearFrom, int? yearTo, List<String> subjectAreas = const [], List<String> docTypes = const [], bool raw = false}) {
  final parts = [raw ? keywords.trim() : 'TITLE-ABS-KEY(${keywords.trim()})'];
  if (yearFrom != null) parts.add('PUBYEAR > ${yearFrom - 1}');
  if (yearTo != null) parts.add('PUBYEAR < ${yearTo + 1}');
  if (subjectAreas.isNotEmpty) parts.add('(${subjectAreas.map((s) => 'SUBJAREA($s)').join(' OR ')})');
  if (docTypes.isNotEmpty) parts.add('(${docTypes.map((d) => 'DOCTYPE($d)').join(' OR ')})');
  parts.add('SRCTYPE(j)'); // journals only
  return parts.join(' AND ');
}

class SearchResult {
  SearchResult(this.query, this.total, this.articles);
  final String query;
  final int total;
  final List<Article> articles;
}

/// Scopus Search API and Serial Title API (CiteScore), with the person's own Elsevier key.
class ScopusClient {
  ScopusClient({required this.apiKey, this.instToken, http.Client? client}) : _http = client ?? http.Client();

  final String apiKey;
  final String? instToken;
  final http.Client _http;

  Map<String, String> get _headers =>
      {'X-ELS-APIKey': apiKey, 'Accept': 'application/json', 'X-ELS-Insttoken': ?instToken};

  Future<http.Response> _get(Uri url) async {
    try {
      return await _http.get(url, headers: _headers).timeout(const Duration(seconds: 30));
    } on SocketException {
      throw const ScopusException('Could not reach Scopus. Are you online?');
    } on TimeoutException {
      throw const ScopusException('Scopus did not answer in time. Please try again.');
    } on http.ClientException {
      throw const ScopusException('Could not reach Scopus. Are you online?');
    }
  }

  /// Most cited first, 25 per request (the maximum of the STANDARD view).
  Future<SearchResult> search(String query, {int maxResults = 100}) async {
    final articles = <Article>[];
    var total = 0;
    var start = 0;
    while (start < maxResults) {
      final r = await _get(Uri.parse('$_base/search/scopus').replace(queryParameters: {
        'query': query,
        'start': '$start',
        'count': '${(maxResults - start).clamp(1, 25)}',
        'sort': '-citedby-count',
        'view': 'STANDARD',
      }));
      if (r.statusCode == 401 || r.statusCode == 403) {
        throw const ScopusException('Scopus did not accept the API key. Check it in Settings.');
      }
      if (r.statusCode == 429) throw const ScopusException('Scopus quota reached. Please try again later.');
      if (r.statusCode != 200) throw ScopusException('Scopus returned an error (${r.statusCode}). Check the query.');
      final sr = (jsonDecode(r.body) as Map)['search-results'] as Map? ?? const {};
      total = int.tryParse('${sr['opensearch:totalResults'] ?? 0}') ?? 0;
      final entries = (sr['entry'] as List?) ?? const [];
      if (entries.isEmpty || (entries.first as Map).containsKey('error')) break;
      articles.addAll(entries.map((e) => Article.fromEntry((e as Map).cast<String, dynamic>())));
      start += entries.length;
      if (start >= total) break;
    }
    return SearchResult(query, total, articles);
  }

  /// CiteScore of a journal, or null; retried a few times when Scopus throttles.
  Future<double?> citeScore(String issn) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final http.Response r;
      try {
        r = await _get(Uri.parse('$_base/serial/title/issn/$issn').replace(queryParameters: {'view': 'STANDARD'}));
      } on ScopusException {
        return null;
      }
      if (r.statusCode == 429) {
        await Future<void>.delayed(Duration(milliseconds: 1500 * (attempt + 1)));
        continue;
      }
      if (r.statusCode != 200) return null;
      try {
        final entry = ((jsonDecode(r.body) as Map)['serial-metadata-response']['entry'] as List).first as Map;
        return double.tryParse('${(entry['citeScoreYearInfoList'] as Map?)?['citeScoreCurrentMetric']}');
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}
