import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../services/secrets.dart';
import 'mendeley_errors.dart';

const mendeleyApi = 'https://api.mendeley.com';

/// The redirect registered for the DBA Research app on dev.mendeley.com. On phones and tablets
/// the sign-in web view catches it; on computers a small local server listens on the port.
const redirectPort = 8765;
const redirectUri = 'http://localhost:$redirectPort/auth/mendeley/callback';

/// Every request carries a User-Agent: Cloudflare in front of Mendeley blocks requests without one.
const userAgent = 'DBA-Research/2.0 (+https://github.com/dewilmaniak/dba-research-app)';

class MendeleyToken {
  MendeleyToken(this.accessToken, this.refreshToken, this.expiresAt);

  final String accessToken;
  final String? refreshToken;
  final DateTime expiresAt;

  factory MendeleyToken.fromResponse(Map<String, dynamic> j, {String? keepRefresh}) => MendeleyToken(
        j['access_token'] as String,
        (j['refresh_token'] as String?) ?? keepRefresh,
        // one minute early, so a token never expires in the middle of a request
        DateTime.now().add(Duration(seconds: ((j['expires_in'] as num?) ?? 3600).toInt() - 60)),
      );

  factory MendeleyToken.fromJson(Map<String, dynamic> j) => MendeleyToken(
      j['access_token'] as String, j['refresh_token'] as String?, DateTime.parse(j['expires_at'] as String));

  Map<String, dynamic> toJson() =>
      {'access_token': accessToken, 'refresh_token': refreshToken, 'expires_at': expiresAt.toIso8601String()};
}

/// OAuth 2 (authorization code) against Mendeley, with the token kept in [Secrets].
class MendeleyAuth {
  MendeleyAuth(this.secrets, {http.Client? client}) : _http = client ?? http.Client();

  final Secrets secrets;
  final http.Client _http;
  String? _state;
  MendeleyToken? _cached;

  Future<bool> get configured async =>
      await secrets.read(Secrets.mendeleyClientId) != null &&
      await secrets.read(Secrets.mendeleyClientSecret) != null;

  Future<bool> get signedIn async => await _token() != null;

  /// The address to open for signing in; remember to pass the redirect to [finishSignIn].
  Future<Uri> authorizeUrl() async {
    final id = await secrets.read(Secrets.mendeleyClientId);
    if (id == null) throw const NotConfigured();
    _state = base64Url.encode(List.generate(16, (_) => Random.secure().nextInt(256))).replaceAll('=', '');
    return Uri.parse('$mendeleyApi/oauth/authorize').replace(queryParameters: {
      'client_id': id,
      'redirect_uri': redirectUri,
      'response_type': 'code',
      'scope': 'all',
      'state': _state!,
    });
  }

  /// True if [url] is the redirect Mendeley sends the browser to after signing in.
  static bool isRedirect(Uri url) =>
      url.host == 'localhost' && url.port == redirectPort && url.path == '/auth/mendeley/callback';

  Future<void> finishSignIn(Uri redirect) async {
    final p = redirect.queryParameters;
    if (p['error'] != null) throw MendeleyException('Mendeley sign-in was cancelled (${p['error']}).');
    if (p['state'] == null || p['state'] != _state) {
      throw const MendeleyException('Sign-in check failed. Please try again.');
    }
    final tok = await _tokenRequest({'grant_type': 'authorization_code', 'code': p['code'] ?? '', 'redirect_uri': redirectUri});
    _state = null;
    await _save(tok);
  }

  Future<void> signOut() async {
    _cached = null;
    await secrets.write(Secrets.mendeleyToken, null);
  }

  /// A valid access token, refreshed when needed. Throws [NotSignedIn] when there is none.
  Future<String> accessToken() async {
    var tok = await _token();
    if (tok == null) throw const NotSignedIn();
    if (DateTime.now().isAfter(tok.expiresAt)) {
      if (tok.refreshToken == null) {
        await signOut();
        throw const NotSignedIn('Your Mendeley login expired. Please sign in again.');
      }
      try {
        tok = await _tokenRequest(
            {'grant_type': 'refresh_token', 'refresh_token': tok.refreshToken!, 'redirect_uri': redirectUri},
            keepRefresh: tok.refreshToken);
      } on Offline {
        rethrow; // no network: keep the login, the offline copy stays usable
      } on MendeleyException {
        await signOut();
        throw const NotSignedIn('Your Mendeley login expired. Please sign in again.');
      }
      await _save(tok);
    }
    return tok.accessToken;
  }

  Future<MendeleyToken?> _token() async {
    if (_cached != null) return _cached;
    final raw = await secrets.read(Secrets.mendeleyToken);
    if (raw == null) return null;
    return _cached = MendeleyToken.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> _save(MendeleyToken tok) async {
    _cached = tok;
    await secrets.write(Secrets.mendeleyToken, jsonEncode(tok.toJson()));
  }

  Future<MendeleyToken> _tokenRequest(Map<String, String> body, {String? keepRefresh}) async {
    final id = await secrets.read(Secrets.mendeleyClientId);
    final secret = await secrets.read(Secrets.mendeleyClientSecret);
    if (id == null || secret == null) throw const NotConfigured();
    final http.Response r;
    try {
      r = await _http
          .post(Uri.parse('$mendeleyApi/oauth/token'),
              headers: {
                'Authorization': 'Basic ${base64.encode(utf8.encode('$id:$secret'))}',
                'User-Agent': userAgent,
              },
              body: body)
          .timeout(const Duration(seconds: 30));
    } on SocketException {
      throw const Offline();
    } on TimeoutException {
      throw const Offline();
    } on http.ClientException {
      throw const Offline();
    }
    if (r.statusCode >= 500) throw const Offline('Mendeley is not answering right now. Try again later.');
    if (r.statusCode != 200) {
      throw MendeleyException('Mendeley sign-in failed (${r.statusCode}). Check the app ID and secret in Settings.');
    }
    return MendeleyToken.fromResponse(jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>, keepRefresh: keepRefresh);
  }
}
