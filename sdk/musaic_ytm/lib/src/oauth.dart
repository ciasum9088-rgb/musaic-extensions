part of '../musaic_ytm.dart';

/// The host app's Google OAuth client, with the YouTube Data API enabled.
/// Omit [redirectUri] for desktop loopback, or pass a registered URI and
/// forward its callback via `completeLogin`.
final class YouTubeOAuthConfig {
  const YouTubeOAuthConfig({
    required this.clientId,
    this.redirectUri,
    this.clientSecret,
  });
  final String clientId;
  final Uri? redirectUri;
  final String? clientSecret;
}

final class _YouTubeLogin {
  _YouTubeLogin(this.key, this.verifier, this.redirect, this.server);

  final String key;
  final String verifier;
  final Uri redirect;
  final HttpServer? server;
  Timer? expiry;
  Future<LoginResult>? exchange;
  LoginResult? result;
}

final class _YouTubeToken {
  const _YouTubeToken(this.accessToken, this.refreshToken, this.expiresAt);
  factory _YouTubeToken.fromJson(JsonObject json) {
    final token = str(json['accessToken']);
    if (token == null)
      throw const MusicSdkException(
        'session',
        'YouTube access token is missing',
      );
    final expiry = integer(json['expiresAt']);
    return _YouTubeToken(
      token,
      str(json['refreshToken']),
      expiry == null ? null : DateTime.fromMillisecondsSinceEpoch(expiry),
    );
  }

  final String accessToken;
  final String? refreshToken;
  final DateTime? expiresAt;
  JsonObject toJson() => {
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt?.millisecondsSinceEpoch,
  };
}

Future<LoginChallenge> _beginYouTubeLogin(
  YouTubeMusicSdk provider,
  String method,
) async {
  if (method.isNotEmpty && method != 'oauth')
    return provider.unsupported('this sign-in method');
  final config = provider.oauth;
  if (config == null || config.clientId.trim().isEmpty) {
    throw const MusicSdkException(
      'configuration',
      'Google OAuth client ID is required',
    );
  }
  await provider.cancelLogin();
  final state = randomHex(24);
  final verifier = randomHex(32);
  final challenge = base64Url
      .encode(sha256.convert(ascii.encode(verifier)).bytes)
      .replaceAll('=', '');
  final server = config.redirectUri == null
      ? await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
      : null;
  final redirect =
      config.redirectUri ??
      Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server!.port,
        path: '/callback',
      );
  final pending = _YouTubeLogin(state, verifier, redirect, server);
  provider._login = pending;
  pending.expiry = Timer(const Duration(minutes: 5), () {
    if (identical(provider._login, pending)) unawaited(provider.cancelLogin());
  });
  server?.listen((request) async {
    final response = request.response;
    try {
      if (request.method != 'GET' || request.uri.path != redirect.path) {
        response.statusCode = HttpStatus.notFound;
      } else {
        final callback = redirect.replace(query: request.uri.query);
        final result = await provider.completeLogin(state, callback);
        response.headers.contentType = ContentType.text;
        response.write(
          result.status == LoginStatus.confirmed
              ? 'YouTube authorization complete. You can return to the app.'
              : 'YouTube authorization did not complete. You can return to the app.',
        );
      }
    } on MusicSdkException {
      response.statusCode = HttpStatus.badRequest;
      response.write('Invalid authorization response.');
    } finally {
      await response.close();
    }
  });
  final authorization = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
    'client_id': config.clientId,
    'redirect_uri': redirect.toString(),
    'response_type': 'code',
    'scope': 'https://www.googleapis.com/auth/youtube.readonly',
    'code_challenge': challenge,
    'code_challenge_method': 'S256',
    'state': state,
    'access_type': 'offline',
  });
  return LoginChallenge(key: state, browserUrl: authorization);
}

LoginResult _checkYouTubeLogin(YouTubeMusicSdk provider, String key) {
  final pending = provider._login;
  if (pending == null || pending.key != key)
    return const LoginResult(status: LoginStatus.expired);
  return pending.result ?? const LoginResult(status: LoginStatus.waiting);
}

Future<void> _cancelYouTubeLogin(YouTubeMusicSdk provider) async {
  final pending = provider._login;
  provider._login = null;
  pending?.expiry?.cancel();
  await pending?.server?.close(force: true);
}

Future<LoginResult> _completeYouTubeLogin(
  YouTubeMusicSdk provider,
  String key,
  Uri callback,
) async {
  final pending = provider._login;
  if (pending == null || pending.key != key) {
    return const LoginResult(status: LoginStatus.expired);
  }
  final args = callback.queryParameters;
  final target = pending.redirect;
  if (callback.scheme != target.scheme ||
      callback.host != target.host ||
      callback.port != target.port ||
      callback.path != target.path ||
      args['state'] != pending.key) {
    throw const MusicSdkException(
      'oauthState',
      'YouTube OAuth callback did not match the request',
    );
  }
  if (pending.result case final LoginResult result) return result;
  final code = args['code'];
  if (args.containsKey('error') || code == null || code.isEmpty) {
    return pending.result = const LoginResult(
      status: LoginStatus.failed,
      message: 'Google authorization was declined',
    );
  }
  return pending.exchange ??= _exchangeYouTubeCode(provider, pending, code);
}

Future<LoginResult> _exchangeYouTubeCode(
  YouTubeMusicSdk provider,
  _YouTubeLogin pending,
  String code,
) async {
  try {
    final token = await _exchange(provider, {
      'grant_type': 'authorization_code',
      'code': code,
      'redirect_uri': pending.redirect.toString(),
      'code_verifier': pending.verifier,
    });
    if (!identical(provider._login, pending))
      return const LoginResult(status: LoginStatus.expired);
    provider._token = token;
    return pending.result = const LoginResult(status: LoginStatus.confirmed);
  } on MusicSdkException catch (error) {
    return pending.result = LoginResult(
      status: LoginStatus.failed,
      message: error.message,
    );
  } finally {
    final server = pending.server;
    if (server != null) unawaited(server.close());
  }
}

Future<_YouTubeToken> _exchange(
  YouTubeMusicSdk provider,
  Map<String, String> fields, [
  String? originalRefresh,
]) async {
  final config = provider.oauth;
  if (config == null)
    throw const MusicSdkException(
      'configuration',
      'Google OAuth client ID is required',
    );
  try {
    final response = await provider.sdk.request(
      (client) => client.post(
        Uri.https('oauth2.googleapis.com', '/token'),
        body: {
          'client_id': config.clientId,
          if (config.clientSecret case final String secret)
            'client_secret': secret,
          ...fields,
        },
      ),
    );
    if (response.statusCode != 200)
      throw const MusicSdkException(
        'oauth',
        'YouTube authorization could not be completed',
      );
    final body = obj(jsonDecode(utf8.decode(response.bodyBytes)));
    final token = str(body['access_token']);
    if (token == null)
      throw const MusicSdkException(
        'oauth',
        'Google did not return a YouTube access token',
      );
    final expiry = integer(body['expires_in']);
    return _YouTubeToken(
      token,
      str(body['refresh_token']) ?? originalRefresh,
      expiry == null ? null : DateTime.now().add(Duration(seconds: expiry)),
    );
  } on FormatException {
    throw const MusicSdkException(
      'response',
      'Google returned an invalid authorization response',
    );
  }
}

Future<_YouTubeToken> _authorizedToken(YouTubeMusicSdk provider) async {
  final token = provider._token;
  if (token == null)
    throw const MusicSdkException(
      'signedOut',
      'YouTube Music login is required',
    );
  final expiry = token.expiresAt;
  if (expiry == null ||
      expiry.isAfter(DateTime.now().add(const Duration(seconds: 15))))
    return token;
  final refresh = token.refreshToken;
  if (refresh == null)
    throw const MusicSdkException('signedOut', 'YouTube access token expired');
  final pending = provider._refresh ??= _exchange(provider, {
    'grant_type': 'refresh_token',
    'refresh_token': refresh,
  }, refresh);
  try {
    final updated = await pending;
    if (identical(provider._token, token)) provider._token = updated;
    final latest = provider._token;
    if (latest == null)
      throw const MusicSdkException(
        'signedOut',
        'YouTube Music login is required',
      );
    return latest;
  } finally {
    if (identical(provider._refresh, pending)) provider._refresh = null;
  }
}

Future<Object?> _authorized(
  YouTubeMusicSdk provider,
  String endpoint,
  Map<String, String> query,
) async {
  final token = await _authorizedToken(provider);
  return provider.sdk.getJson(
    Uri.https('www.googleapis.com', '/youtube/v3/$endpoint', query),
    headers: {'authorization': 'Bearer ${token.accessToken}'},
  );
}

Future<List<Object?>> _authorizedPages(
  YouTubeMusicSdk provider,
  String endpoint,
  Map<String, String> query,
) async {
  final tokens = <String>{};
  final rows = <Object?>[];
  String? next;
  do {
    final page = obj(
      await _authorized(provider, endpoint, {
        ...query,
        'maxResults': '50',
        if (next != null) 'pageToken': next,
      }),
    );
    rows.addAll(arr(page['items']));
    next = str(page['nextPageToken']);
    if (next != null && (!tokens.add(next) || tokens.length >= 100)) {
      throw const MusicSdkException(
        'response',
        'YouTube account pagination did not advance',
      );
    }
  } while (next != null);
  return rows;
}
