import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'mendeley_client.dart' show isPdf;
import 'scopus.dart';

/// Free open-access copies via Unpaywall (only a contact e-mail is needed, no account).
class OpenAccess {
  OpenAccess(this.email, {http.Client? client}) : _http = client ?? http.Client();

  final String email;
  final http.Client _http;

  Future<String?> pdfUrl(String doi) async {
    try {
      final r = await _http
          .get(Uri.parse('https://api.unpaywall.org/v2/${Uri.encodeComponent(doi)}').replace(queryParameters: {'email': email}))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) return null;
      final data = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
      final best = data['best_oa_location'] as Map?;
      if (best?['url_for_pdf'] != null) return best!['url_for_pdf'] as String;
      for (final loc in (data['oa_locations'] as List?) ?? const []) {
        if ((loc as Map)['url_for_pdf'] != null) return loc['url_for_pdf'] as String;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// The open-access PDF of [doi], or null if there is none (or the link gives no real PDF).
  Future<Uint8List?> download(String doi) async {
    final url = await pdfUrl(doi);
    if (url == null) return null;
    try {
      final r = await _http
          .get(Uri.parse(url), headers: {'User-Agent': 'DBA-Research/2.0'}).timeout(const Duration(minutes: 2));
      return r.statusCode == 200 && isPdf(r.bodyBytes) ? r.bodyBytes : null;
    } catch (_) {
      return null;
    }
  }
}

/// The library link for one article, from the user's [template] ({doi} and {doi_url} are filled in).
/// Without a DOI, a search link (one with {doi}) searches for the exact [title] instead; a link that
/// needs the DOI itself ({doi_url} only) gives null. Without a template: the publisher's page via the
/// DOI, where a university login often gives access too.
String? libraryLink(String template, String? doi, {String? title}) {
  final t = template.trim();
  if (t.isEmpty) return doi == null ? null : 'https://doi.org/$doi';
  if (doi != null) {
    return t
        .replaceAll('{doi}', Uri.encodeComponent(doi))
        .replaceAll('{doi_url}', Uri.encodeComponent('https://doi.org/$doi'));
  }
  final name = title?.replaceAll('"', ' ').replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
  if (name.isEmpty || !t.contains('{doi}') || t.contains('{doi_url}')) return null;
  return t.replaceAll('{doi}', Uri.encodeComponent('"$name"'));
}

/// Author_Year_Title.pdf, e.g. Teece_2007_Explicating_dynamic_capabilities.pdf
String pdfFileName({required String? firstAuthor, required int? year, required String title}) {
  String slug(String s, int max) {
    final ascii = s
        .replaceAllMapped(RegExp('[äöüÄÖÜéèêáàâíìóòôúùçñß]'), (m) => const {
              'ä': 'a', 'ö': 'o', 'ü': 'u', 'Ä': 'A', 'Ö': 'O', 'Ü': 'U', 'é': 'e', 'è': 'e', 'ê': 'e', 'á': 'a',
              'à': 'a', 'â': 'a', 'í': 'i', 'ì': 'i', 'ó': 'o', 'ò': 'o', 'ô': 'o', 'ú': 'u', 'ù': 'u', 'ç': 'c',
              'ñ': 'n', 'ß': 'ss',
            }[m[0]]!)
        .replaceAll(RegExp('[^A-Za-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return (ascii.length > max ? ascii.substring(0, max) : ascii).replaceAll(RegExp(r'_+$'), '');
  }

  var surname = 'Unknown';
  final a = (firstAuthor ?? '').trim();
  if (a.contains(',')) {
    surname = a.split(',').first;
  } else if (a.isNotEmpty) {
    // Scopus gives "Smith J." or "van der Berg A.": drop the initials
    final tokens = a.split(RegExp(r'\s+'));
    final kept = tokens.where((t) => !RegExp(r'^(?:[A-Z]\.-?)+$').hasMatch(t)).join(' ');
    surname = kept.isEmpty ? tokens.first : kept;
  }
  return '${slug(surname, 30)}_${year ?? 'nd'}_${slug(title.isEmpty ? 'untitled' : title, 60)}.pdf';
}

/// The Mendeley document for a search result, filled from the Mendeley catalogue when it knows
/// the DOI, and tagged with the journal ratings.
Map<String, dynamic> documentBody(Article a, Map<String, dynamic>? catalog) {
  Map<String, String> splitAuthor(String name) {
    if (name.contains(',')) {
      final parts = name.split(',');
      return {'last_name': parts.first.trim(), 'first_name': parts.sublist(1).join(',').trim()};
    }
    final parts = name.trim().split(RegExp(r'\s+'));
    final initials = parts.where((p) => p.endsWith('.')).toList();
    final last = parts.where((p) => !initials.contains(p)).join(' ');
    return {'last_name': last.isEmpty ? parts.first : last, 'first_name': initials.join(' ')};
  }

  final body = <String, dynamic>{
    'type': 'journal',
    'title': a.title,
    'source': a.journal,
    'year': a.year,
    'abstract': a.abstract,
    'authors': [for (final n in a.authors) splitAuthor(n)],
    'identifiers': {'doi': ?a.doi, if (a.inScopus) 'scopus': a.eid, 'issn': ?a.issn},
    'tags': [if (a.ajg != null) 'AJG ${a.ajg}', if (a.vhb != null) 'VHB ${a.vhb}', 'dba-research-app'],
  };
  if (catalog != null) {
    for (final k in ['title', 'source', 'year', 'authors', 'abstract', 'volume', 'issue', 'pages', 'keywords']) {
      final v = catalog[k];
      if (v != null && !(v is List && v.isEmpty) && !(v is String && v.isEmpty)) body[k] = v;
    }
  }
  body.removeWhere((_, v) => v == null || (v is List && v.isEmpty) || (v is Map && v.isEmpty));
  return body;
}
