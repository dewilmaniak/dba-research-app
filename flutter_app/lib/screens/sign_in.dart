import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../api/mendeley_auth.dart';
import '../api/mendeley_errors.dart';

/// Signs in to Mendeley. Phones and tablets show Mendeley's page inside the app and catch the
/// redirect there; computers open the normal browser (where password managers live) and catch the
/// redirect with a small server on localhost.
Future<void> signInToMendeley(BuildContext context, MendeleyAuth auth) async {
  final url = await auth.authorizeUrl();
  if (Platform.isIOS || Platform.isAndroid) {
    if (!context.mounted) return;
    final redirect = await Navigator.of(context).push<Uri>(
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => _SignInWebView(url)),
    );
    if (redirect == null) throw const MendeleyException('Sign-in was cancelled.');
    await auth.finishSignIn(redirect);
  } else {
    await auth.finishSignIn(await _signInWithBrowser(url));
  }
}

class _SignInWebView extends StatefulWidget {
  const _SignInWebView(this.url);
  final Uri url;

  @override
  State<_SignInWebView> createState() => _SignInWebViewState();
}

class _SignInWebViewState extends State<_SignInWebView> {
  late final WebViewController _web;
  var _loading = true;

  @override
  void initState() {
    super.initState();
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (req) {
          final u = Uri.parse(req.url);
          if (MendeleyAuth.isRedirect(u)) {
            Navigator.of(context).pop(u); // nothing listens on localhost here: catch it before loading
            return NavigationDecision.prevent;
          }
          return NavigationDecision.navigate;
        },
        onPageFinished: (_) => mounted ? setState(() => _loading = false) : null,
      ))
      ..loadRequest(widget.url);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Sign in to Mendeley'),
          bottom: _loading ? const PreferredSize(preferredSize: Size.fromHeight(2), child: LinearProgressIndicator()) : null,
        ),
        body: WebViewWidget(controller: _web),
      );
}

Future<Uri> _signInWithBrowser(Uri url) async {
  final servers = <HttpServer>[];
  // "localhost" may resolve to IPv4 or IPv6 in the browser: listen on both loopback addresses
  for (final address in [InternetAddress.loopbackIPv4, InternetAddress.loopbackIPv6]) {
    try {
      servers.add(await HttpServer.bind(address, redirectPort));
    } on SocketException {
      // IPv6 may be unavailable; the port may be taken (see below)
    }
  }
  if (servers.isEmpty) {
    throw const MendeleyException(
        'Port $redirectPort is in use (is the older DBA Research app open?). Close it and try again.');
  }
  final done = Completer<Uri>();
  for (final server in servers) {
    server.listen((req) async {
      final full = Uri.parse('http://localhost:$redirectPort${req.uri}');
      req.response.headers.contentType = ContentType.html;
      if (MendeleyAuth.isRedirect(full)) {
        req.response.write('<html><body style="font-family:-apple-system,Segoe UI,sans-serif;padding:40px">'
            '<h2>Signed in to Mendeley</h2><p>You can close this window and go back to DBA Companion.</p></body></html>');
        if (!done.isCompleted) done.complete(full);
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
  }
  try {
    if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
      throw const MendeleyException('Could not open the browser for signing in.');
    }
    return await done.future.timeout(const Duration(minutes: 10),
        onTimeout: () => throw const MendeleyException('Sign-in took too long. Please try again.'));
  } finally {
    for (final s in servers) {
      await s.close(force: true);
    }
  }
}
