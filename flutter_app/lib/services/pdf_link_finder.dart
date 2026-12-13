import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

/// Finds where a publisher page keeps the article's PDF, and where a library link resolver page
/// links on to the publisher. Pure functions on the page's HTML, so they can be tested without a
/// web view. Used for one article at a time, after the person's own click.

/// Meta tags publishers use for the PDF (Google Scholar's tags and their relatives).
const _pdfMetaNames = {
  'citation_pdf_url',
  'bepress_citation_pdf_url',
  'eprints.document_url',
  'wkhealth_pdf_url',
};

final _pdfUrlPattern = RegExp(
  r'(\.pdf($|[?#])|/pdf/|/epdf/|/pdfdirect/|/pdfft|/content/pdf/|/stable/pdf/|/full/pdf|/doi/pdf|/stamppdf/|getpdf\.jsp|[?&]download=true)',
  caseSensitive: false,
);
final _pdfLabel = RegExp(r'\b(download\s+(the\s+)?(article\s+)?pdf|view\s+pdf|pdf\s+download|full\s*text\s+pdf|get\s+pdf|pdf)\b',
    caseSensitive: false);
final _notTheArticle = RegExp(
  r'supplement|appendix|guideline|guide\s+for\s+authors|author\s+guide|terms|policy|licen[cs]e|permission|reprint|'
  r'citation|references|catalog|brochure|poster|advert|flyer|instructions|sample\s+issue|cover\s+image|erratum',
  caseSensitive: false,
);

/// Links on a link-resolver or library search page that lead on to the full text at the publisher.
final _fullTextLabel = RegExp(
  r'(full[\s-]*text|view\s+online|online\s+access|access\s+(online|article|full)|go\s+to\s+(the\s+)?article|'
  r'view\s+article|read\s+(the\s+)?article|article\s+link|publisher|view\s+now|get\s+it\s+online)',
  caseSensitive: false,
);

/// The page an address shows, without its query and fragment: a viewer linking to itself with
/// other parameters (as EBSCO's PDF viewer does) is still the same page.
String pageKey(Uri u) => '${u.host.toLowerCase()}${u.path.replaceFirst(RegExp(r'/+$'), '')}';

/// True if [url] looks like it could serve a PDF (so a click on it is worth checking).
bool looksLikePdfUrl(String url) => _pdfUrlPattern.hasMatch(url);

/// Candidate PDF addresses on a publisher page, best first: the page's `citation_pdf_url` and
/// similar tags, `<link type="application/pdf">`, then links and buttons that look like the PDF
/// (by address or by their label). Supplementary files, author guidelines and the like are left out.
List<Uri> findPdfLinks(String html, Uri base) {
  final doc = html_parser.parse(html);
  final scored = <String, int>{};

  void add(String? raw, int score) {
    final u = _resolve(raw, base, doc);
    if (u == null) return;
    final key = u.toString();
    if ((scored[key] ?? -1) < score) scored[key] = score;
    // Wiley's /epdf/ is a reader page; /pdfdirect/ next to it is the file itself
    if (u.path.contains('/epdf/')) {
      final direct = u.replace(path: u.path.replaceFirst('/epdf/', '/pdfdirect/'));
      final dKey = direct.toString();
      if ((scored[dKey] ?? -1) < score + 1) scored[dKey] = score + 1;
    }
  }

  for (final m in doc.querySelectorAll('meta')) {
    final name = (m.attributes['name'] ?? m.attributes['property'] ?? '').toLowerCase();
    if (_pdfMetaNames.contains(name)) add(m.attributes['content'], 100);
  }
  for (final l in doc.querySelectorAll('link')) {
    if ((l.attributes['type'] ?? '').toLowerCase() == 'application/pdf') add(l.attributes['href'], 90);
  }
  for (final e in doc.querySelectorAll('a, button, [data-href], [data-url]')) {
    final href = e.attributes['href'] ?? e.attributes['data-href'] ?? e.attributes['data-url'] ?? e.attributes['data-pdf-url'];
    if (href == null || href.isEmpty || href.startsWith('#') || href.toLowerCase().startsWith('javascript:')) continue;
    final label = _label(e);
    if (_notTheArticle.hasMatch(label) || _notTheArticle.hasMatch(href)) continue;
    final byUrl = looksLikePdfUrl(href);
    final byLabel = _pdfLabel.hasMatch(label);
    if (!byUrl && !byLabel) continue;
    var score = 0;
    if (byUrl) score += 40;
    if (byLabel) score += 30;
    if ((e.attributes['type'] ?? '').toLowerCase() == 'application/pdf') score += 10;
    if (e.attributes.containsKey('download')) score += 5;
    add(href, score);
  }

  final list = scored.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  return [for (final e in list) Uri.parse(e.key)];
}

/// PDFs a viewer page shows in a frame (IEEE's stamp page) or embeds. Only to be fetched in the
/// background: opened as a page of its own, such an address leads elsewhere (IEEE: the home page).
List<Uri> findFramedPdfs(String html, Uri base) {
  final doc = html_parser.parse(html);
  final found = <Uri>[];
  for (final f in doc.querySelectorAll('iframe[src], frame[src], embed[src], object[data]')) {
    final src = f.attributes['src'] ?? f.attributes['data'];
    if (src == null || src.isEmpty || src.startsWith('about:') || src.toLowerCase().startsWith('javascript:')) continue;
    final typed = (f.attributes['type'] ?? '').toLowerCase() == 'application/pdf';
    if (!typed && !looksLikePdfUrl(src)) continue;
    final u = _resolve(src, base, doc);
    if (u != null && !found.contains(u)) found.add(u);
  }
  return found;
}

/// The link from a library search or link-resolver page on to the full text (the publisher),
/// or null. Only the first, best one: one article, one way through.
Uri? findFullTextLink(String html, Uri base) {
  final doc = html_parser.parse(html);
  Uri? best;
  var bestScore = 0;
  for (final a in doc.querySelectorAll('a[href]')) {
    final href = a.attributes['href']!;
    if (href.isEmpty || href.startsWith('#') || href.toLowerCase().startsWith('javascript:')) continue;
    final label = _label(a);
    if (!_fullTextLabel.hasMatch(label) || _notTheArticle.hasMatch(label)) continue;
    final u = _resolve(href, base, doc);
    if (u == null || u == base) continue;
    var score = 10;
    if (RegExp(r'full[\s-]*text', caseSensitive: false).hasMatch(label)) score += 10;
    if (u.host != base.host) score += 5; // leads away from the search page
    if (score > bestScore) {
      best = u;
      bestScore = score;
    }
  }
  return best;
}

/// True if the page is a publisher's "are you a person" check (Cloudflare and the like). The app
/// takes no step there: the person does the check, or opens the page in the browser.
bool isHumanCheck(String html, Uri url) =>
    url.query.contains('__cf_chl') ||
    RegExp(r'<title>\s*(Just a moment|Attention Required|Verify you are human|Are you a robot)', caseSensitive: false)
        .hasMatch(html) ||
    RegExp(r'class="[^"]*cf-turnstile', caseSensitive: false).hasMatch(html);
// Not every reCAPTCHA: many ordinary pages (the library search too) carry an invisible one.

/// True if the page asks for a password (a sign-in form): then the app waits for the person.
bool hasSignInForm(String html) => html_parser.parse(html).querySelector('input[type=password]') != null;

String _label(Element e) => [
      e.text,
      e.attributes['title'],
      e.attributes['aria-label'],
      e.attributes['data-title'],
      for (final img in e.querySelectorAll('img')) img.attributes['alt'],
    ].whereType<String>().join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();

Uri? _resolve(String? raw, Uri base, Document doc) {
  if (raw == null) return null;
  final s = raw.trim().replaceAll('&amp;', '&');
  if (s.isEmpty) return null;
  final baseHref = doc.querySelector('base[href]')?.attributes['href'];
  final effective = baseHref == null ? base : (Uri.tryParse(baseHref) == null ? base : base.resolve(baseHref));
  final u = Uri.tryParse(s);
  if (u == null) return null;
  final r = effective.resolveUri(u);
  if (r.scheme != 'http' && r.scheme != 'https') return null;
  return r.removeFragment();
}
