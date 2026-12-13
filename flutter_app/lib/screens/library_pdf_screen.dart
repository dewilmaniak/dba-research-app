import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../api/mendeley_client.dart' show isPdf, unwrapPdf;
import '../services/pdf_link_finder.dart';

/// The in-app library view runs where the web view does; Windows and Linux open the browser.
bool get canGetPdfInApp => Platform.isMacOS || Platform.isIOS || Platform.isAndroid;

/// What came of the library view: the PDF, or that the person went on in the normal browser.
typedef LibraryPdfResult = ({Uint8List? pdf, bool openedInBrowser});

/// Opens the library link of one article in a web view. The person signs in there themselves if
/// asked (the app never types or stores credentials; the web view keeps its cookies, so the next
/// paper needs no sign-in). The app then follows the link resolver to the publisher, finds the PDF
/// link and loads it. A PDF the person opens or downloads there is caught the same way.
/// One article per click, a handful of steps at most: no loops over many papers, no retries.
/// Publishers whose "are you a person" check never lets an in-app web view through (seen with
/// Wiley and Sage): their articles go straight to the normal browser, by DOI prefix.
const browserOnlyDoiPrefixes = {
  '10.1002/', // Wiley
  '10.1111/', // Wiley (Blackwell)
  '10.1177/', // Sage
};

bool opensInBrowserOnly(String? doi) =>
    doi != null && browserOnlyDoiPrefixes.any((p) => doi.toLowerCase().trim().startsWith(p));

/// Where the view starts: Elsevier articles go straight to ScienceDirect (as Scopus's PDF button
/// does), where a sign-in through the university gives the PDF; the rest through the library.
Uri pdfStartUrl(Uri libraryUrl, String? doi) {
  final d = doi?.toLowerCase().trim();
  if (d != null && d.startsWith('10.1016/')) return Uri.parse('https://doi.org/$d');
  return libraryUrl;
}

Future<LibraryPdfResult?> getPdfFromLibrary(BuildContext context,
    {required Uri url, required String title, String? doi}) async {
  url = pdfStartUrl(url, doi);
  if (opensInBrowserOnly(doi)) {
    await launchUrl(url, mode: LaunchMode.externalApplication);
    return (pdf: null, openedInBrowser: true);
  }
  return Navigator.of(context).push<LibraryPdfResult>(
    MaterialPageRoute(fullscreenDialog: true, builder: (_) => LibraryPdfScreen(url: url, title: title)),
  );
}

class LibraryPdfScreen extends StatefulWidget {
  const LibraryPdfScreen({super.key, required this.url, required this.title});

  final Uri url;
  final String title;

  @override
  State<LibraryPdfScreen> createState() => _LibraryPdfScreenState();
}

/// Automatic steps (a page load or a file request) the app takes for one click, at most.
const _maxAutoSteps = 8;

/// Hops from the library's own pages on to the publisher, at most.
const _maxResolverHops = 3;

class _LibraryPdfScreenState extends State<LibraryPdfScreen> {
  late final WebViewController _web;
  Timer? _probe;
  Timer? _hintTimer;
  var _loading = true;
  var _done = false;
  var _fetching = false;
  var _signIn = false;
  var _showHint = false;
  DateTime? _checkSince; // when the view came to a publisher's "are you a person" check
  var _blocked = false; // that check stayed: the web view is not let through, the browser is
  var _status = 'Opening the library…';
  var _autoSteps = 0;
  var _resolverHops = 0;
  var _nextFetchId = 0;
  final _tried = <String>{}; // addresses the app has requested itself, each only once
  final _opened = <String>{}; // pages (pageKey) the app has opened itself: never again, so no reload loops
  final _allowOnce = <String>{};
  final _fetches = <int, Completer<Map<String, dynamic>>>{};

  @override
  void initState() {
    super.initState();
    if (widget.url.host == 'doi.org') _status = 'Opening the article at the publisher…';
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel('DbaPdf', onMessageReceived: (m) => _onMessage(m.message))
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: _onNavigationRequest,
        onPageStarted: (_) => mounted ? setState(() => _loading = true) : null,
        onPageFinished: (_) {
          if (mounted) setState(() => _loading = false);
          _runProbe();
        },
      ))
      ..loadRequest(widget.url);
    // pages that build themselves with JavaScript (library search) are looked at again every 2 s
    _probe = Timer.periodic(const Duration(seconds: 2), (_) => _runProbe());
    _hintTimer = Timer(const Duration(seconds: 30), () {
      if (mounted && !_done) setState(() => _showHint = true);
    });
  }

  @override
  void dispose() {
    _probe?.cancel();
    _hintTimer?.cancel();
    for (final c in _fetches.values) {
      if (!c.isCompleted) c.complete(const {'ok': false});
    }
    super.dispose();
  }

  // Android's web view does not show PDFs: a click on a PDF-like link is fetched in the page first.
  FutureOr<NavigationDecision> _onNavigationRequest(NavigationRequest req) async {
    if (!Platform.isAndroid || !req.isMainFrame || _done) return NavigationDecision.navigate;
    if (_allowOnce.remove(req.url) || !looksLikePdfUrl(req.url) || _tried.contains(req.url)) {
      return NavigationDecision.navigate;
    }
    _tried.add(req.url);
    unawaited(_fetchOrOpen(Uri.parse(req.url), byPerson: true));
    return NavigationDecision.prevent;
  }

  void _runProbe() {
    if (_done || _fetching || !mounted) return;
    _web.runJavaScript(_probeJs).catchError((_) {});
  }

  void _log(String m) {
    if (kDebugMode) debugPrint('library-pdf: $m');
  }

  void _onMessage(String raw) {
    final Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (msg['kind'] == 'fetch') {
      _fetches.remove(msg['id'])?.complete(msg);
    } else if (msg['kind'] == 'page') {
      _onPage(msg);
    } else if (msg['kind'] == 'pdfdata' && msg['data'] is String && !_done) {
      // a PDF the page made itself (a viewer's download button, a blob link): take it
      final bytes = unwrapPdf(base64Decode(msg['data'] as String));
      if (isPdf(bytes)) _finish(bytes);
    }
  }

  Future<void> _onPage(Map<String, dynamic> page) async {
    if (_done || _fetching || !mounted) return;
    final url = Uri.tryParse(page['url'] as String? ?? '');
    if (url == null || !url.isScheme('http') && !url.isScheme('https')) return;
    final type = (page['type'] as String? ?? '').toLowerCase();
    final html = page['html'] as String? ?? '';
    _log('page $url type=$type html=${html.length} steps=$_autoSteps');

    // a PDF shown in the view (opened by the app or by the person): take that file
    if (type.contains('pdf')) {
      final key = 'shown:$url';
      if (_tried.add(key)) {
        setState(() => _status = 'Saving the PDF…');
        if (await _fetchPdf(url)) return;
      }
      return;
    }
    if (html.isEmpty) return;

    if (!isHumanCheck(html, url)) {
      _checkSince = null;
      if (_blocked) setState(() => _blocked = false);
    }
    final signIn = hasSignInForm(html);
    if (signIn != _signIn) setState(() => _signIn = signIn);
    if (signIn) {
      setState(() => _status = 'Please sign in yourself. The app goes on once you are in.');
      return; // never touch a sign-in page
    }
    if (isHumanCheck(html, url)) {
      _checkSince ??= DateTime.now();
      // the check passes in a few seconds if it lets the view through; if not, it never does
      if (!_blocked && DateTime.now().difference(_checkSince!) > const Duration(seconds: 8)) {
        setState(() => _blocked = true);
      }
      if (!_signIn) setState(() => _signIn = true);
      setState(() => _status = 'The publisher checks that a person is there. Please do the check yourself; '
          'if it does not work here, use “Open in browser”.');
      return; // never touch such a check
    }
    if (_autoSteps >= _maxAutoSteps) {
      if (!_showHint) setState(() => _showHint = true);
      return;
    }

    // a PDF shown in a frame of this page: fetched in the background only, and the view never
    // leaves such a page by itself (the person sees the PDF there)
    final framed = findFramedPdfs(html, url);
    if (framed.isNotEmpty) {
      for (final f in framed) {
        if (!_tried.add('framed:$f')) continue;
        setState(() => _status = 'Saving the PDF…');
        if (await _fetchPdf(f)) return;
        if (!mounted || _done) return;
      }
      if (!_showHint || _status != _lookingStatus) {
        setState(() {
          _status = _lookingStatus;
          _showHint = true; // the person can still save it or go on in the browser
        });
      }
      return;
    }

    // links to the page that is open (a viewer pointing at itself) or to a page already opened lead nowhere new
    _opened.add(pageKey(url));
    final pdfLinks = findPdfLinks(html, url)
        .where((u) => !_tried.contains(u.toString()) && pageKey(u) != pageKey(url) && !_opened.contains(pageKey(u)))
        .toList();
    if (pdfLinks.isNotEmpty) {
      final next = pdfLinks.first;
      _tried.add(next.toString());
      setState(() => _status = 'Found a PDF link, loading it…');
      await _fetchOrOpen(next);
      return;
    }
    if (_resolverHops < _maxResolverHops) {
      final on = findFullTextLink(html, url);
      if (on != null && _tried.add(on.toString())) {
        _resolverHops++;
        _autoSteps++;
        setState(() => _status = 'Going on to the full text…');
        _log('follow $on');
        await _web.loadRequest(on);
        return;
      }
    }
    if (_status != _lookingStatus) setState(() => _status = _lookingStatus);
  }

  static const _lookingStatus = 'Looking for the PDF on this page…';

  /// Requests [url] from inside the page (with the page's cookies). A PDF ends the search;
  /// anything else (a reader page, a sign-in or access page) is opened in the view.
  Future<void> _fetchOrOpen(Uri url, {bool byPerson = false}) async {
    _autoSteps++;
    if (await _fetchPdf(url) || !mounted || _done) return;
    // the page may not ask another site (a library search linking to the publisher's file), and a
    // PDF opened in the view gives the app nothing to read on macOS: the app asks once itself.
    // That works for free files; one behind a sign-in still opens in the view.
    if (url.host != (await _currentHost()) && await _fetchDirect(url) || !mounted || _done) return;
    // not a file: a page. The app opens it once at most (the person's own click always)
    if (!_opened.add(pageKey(url)) && !byPerson) {
      if (!_showHint) setState(() => _showHint = true);
      return;
    }
    _autoSteps++;
    _allowOnce.add(url.toString());
    _log('open $url');
    await _web.loadRequest(url);
  }

  Future<bool> _fetchPdf(Uri url) async {
    if (_fetching) return false;
    _fetching = true;
    try {
      final id = _nextFetchId++;
      final reply = Completer<Map<String, dynamic>>();
      _fetches[id] = reply;
      await _web.runJavaScript(_fetchJs(id, url.toString()));
      final r = await reply.future.timeout(const Duration(seconds: 90), onTimeout: () => const {'ok': false});
      _fetches.remove(id);
      _log('fetch $url -> ok=${r['ok']} status=${r['status']} type=${r['type']} error=${r['error']}');
      if (r['ok'] != true || r['data'] is! String) return false;
      final bytes = unwrapPdf(base64Decode(r['data'] as String));
      if (!isPdf(bytes)) return false;
      _finish(bytes);
      return true;
    } catch (_) {
      return false; // a request the page may not make (another site): the view opens it instead
    } finally {
      _fetching = false;
    }
  }

  Future<String?> _currentHost() async => Uri.tryParse(await _web.currentUrl() ?? '')?.host;

  /// The file at [url], asked for by the app itself (no cookies of the view), if it is a PDF.
  Future<bool> _fetchDirect(Uri url) async {
    if (_fetching) return false;
    setState(() => _fetching = true);
    final client = http.Client();
    try {
      final r = await client
          .send(http.Request('GET', url)..headers['Accept'] = 'application/pdf,*/*')
          .timeout(const Duration(seconds: 30));
      final type = r.headers['content-type'] ?? '';
      if (r.statusCode != 200 || type.contains('html')) return false;
      if ((r.contentLength ?? 0) > 150000000) return false;
      final bytes = unwrapPdf(await r.stream.toBytes().timeout(const Duration(seconds: 90)));
      _log('direct $url -> ${r.statusCode} $type ${bytes.length}');
      if (!isPdf(bytes)) return false;
      _finish(bytes);
      return true;
    } catch (e) {
      _log('direct $url failed: $e');
      return false;
    } finally {
      client.close();
      if (mounted) setState(() => _fetching = false);
    }
  }

  void _finish(Uint8List pdf) {
    if (_done || !mounted) return;
    _done = true;
    _probe?.cancel();
    Navigator.of(context).pop<LibraryPdfResult>((pdf: pdf, openedInBrowser: false));
  }

  Future<void> _openInBrowser() async {
    final current = await _web.currentUrl();
    var url = Uri.tryParse(current ?? '') ?? widget.url;
    if (url.queryParameters.keys.any((k) => k.startsWith('__cf_chl'))) {
      url = url.replace(
          queryParameters: {...url.queryParameters}..removeWhere((k, _) => k.startsWith('__cf_chl')));
    }
    await launchUrl(url, mode: LaunchMode.externalApplication);
    if (!mounted) return;
    _done = true;
    Navigator.of(context).pop<LibraryPdfResult>((pdf: null, openedInBrowser: true));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back),
            onPressed: () async {
              if (await _web.canGoBack()) await _web.goBack();
            },
          ),
          TextButton.icon(
            onPressed: _openInBrowser,
            icon: const Icon(Icons.open_in_new),
            label: const Text('Open in browser'),
          ),
        ],
        bottom: _loading || _fetching
            ? const PreferredSize(preferredSize: Size.fromHeight(2), child: LinearProgressIndicator())
            : null,
      ),
      body: Column(children: [
        Material(
          color: _blocked
              ? Theme.of(context).colorScheme.errorContainer
              : _showHint || _signIn
                  ? Theme.of(context).colorScheme.secondaryContainer
                  : Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(children: [
              Icon(_blocked ? Icons.block : (_signIn ? Icons.login : (_showHint ? Icons.touch_app : Icons.search)),
                  size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _blocked
                      ? 'This publisher does not let the app’s view through its check. Continue in your browser '
                          'and download the PDF there.'
                      : _showHint && !_signIn
                          ? 'No PDF found automatically. Click the PDF or download button yourself: '
                              'the app takes the file from there. Or continue in your browser.'
                          : _status,
                  style: t.bodyMedium,
                ),
              ),
              if (_blocked || _showHint) ...[
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: _openInBrowser,
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Continue in browser'),
                ),
              ],
            ]),
          ),
        ),
        Expanded(child: WebViewWidget(controller: _web)),
      ]),
    );
  }
}

const _probeJs = r'''
(function () {
  // once per page: PDFs a viewer builds in the page (download buttons, blob: links) are sent to the app
  if (!window.__dbaPdfHook) {
    window.__dbaPdfHook = true;
    var sent = false;
    function sendBlob(blob) {
      if (sent || !(blob instanceof Blob) || blob.size < 1000 || blob.size > 150000000) return;
      blob.arrayBuffer().then(function (buf) {
        var b = new Uint8Array(buf);
        if (sent || String.fromCharCode.apply(null, b.subarray(0, 5)) !== '%PDF-') return;
        sent = true;
        var s = '';
        for (var i = 0; i < b.length; i += 0x8000) s += String.fromCharCode.apply(null, b.subarray(i, i + 0x8000));
        DbaPdf.postMessage(JSON.stringify({kind: 'pdfdata', data: btoa(s)}));
      }).catch(function () {});
    }
    var makeUrl = URL.createObjectURL;
    var blobs = {};
    URL.createObjectURL = function (o) {
      var u = makeUrl.apply(this, arguments);
      try { if (o instanceof Blob) blobs[u] = o; } catch (e) {}
      return u;
    };
    document.addEventListener('click', function (e) {
      try {
        var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
        if (a && a.href.indexOf('blob:') === 0) {
          if (blobs[a.href]) sendBlob(blobs[a.href]);
          else fetch(a.href).then(function (r) { return r.blob(); }).then(sendBlob).catch(function () {});
        }
      } catch (err) {}
    }, true);
  }
  try {
    var t = document.contentType || '';
    var h = t.indexOf('html') >= 0 && document.documentElement ? document.documentElement.outerHTML : '';
    if (h.length > 3000000) h = h.substring(0, 3000000);
    DbaPdf.postMessage(JSON.stringify({kind: 'page', url: location.href, type: t, html: h}));
  } catch (e) {}
})();
''';

String _fetchJs(int id, String url) => '''
(async function () {
  var id = $id;
  function send(o) { o.kind = 'fetch'; o.id = id; DbaPdf.postMessage(JSON.stringify(o)); }
  try {
    var r = await fetch(${jsonEncode(url)}, {credentials: 'include', redirect: 'follow'});
    var b = new Uint8Array(await r.arrayBuffer());
    var start = String.fromCharCode.apply(null, b.subarray(0, 5));
    if (start !== '%PDF-' && start.substring(0, 2) !== '--') {
      send({ok: false, status: r.status, type: r.headers.get('content-type') || ''});
      return;
    }
    if (b.length > 150000000) { send({ok: false, error: 'too large'}); return; }
    var s = '';
    for (var i = 0; i < b.length; i += 0x8000) s += String.fromCharCode.apply(null, b.subarray(i, i + 0x8000));
    send({ok: true, data: btoa(s)});
  } catch (e) {
    send({ok: false, error: String(e)});
  }
})();
''';
