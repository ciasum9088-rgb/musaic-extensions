import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:musaic_sdk/musaic_sdk.dart';
import 'package:musaic_sdk/provider_support.dart';

export 'package:musaic_sdk/musaic_sdk.dart';

part 'src/catalog.dart';

/// Spotify's OAuth and catalog APIs. For playback use an authorized Spotify player.
final class SpotifySdk extends MusicProvider {
  SpotifySdk(MusicSdk sdk, {this.clientId = _foliaClientId, Uri? redirectUri})
    : redirectUri = redirectUri ?? Uri.parse('http://127.0.0.1:5588/login'),
      super(sdk, id: 'spotify', displayName: 'Spotify');

  final String clientId;
  final Uri redirectUri;
  bool get _usesFoliaApi => clientId == _foliaClientId;

  _SpotifyLogin? _login;
  _SpotifySession? _session;
  Future<_SpotifyToken>? _refreshing;
  final _searches = <String, _SpotifySearchWalk>{};
  int _generation = 0;

  @override
  Future<List<LoginMethod>> loginMethods() async => const [
    LoginMethod(id: 'browser', labelKey: 'home.loginMethodSpotifyBrowser'),
  ];

  @override
  Future<LoginChallenge> beginLogin({String method = ''}) async {
    if (method.isNotEmpty && method != 'browser') {
      throw const MusicSdkException(
        'unsupported',
        'Spotify signs in through the browser',
      );
    }
    await cancelLogin();
    final generation = _generation;
    final attempt = _SpotifyLogin();
    _login = attempt;
    if (redirectUri.scheme == 'http' && redirectUri.host == '127.0.0.1') {
      HttpServer server;
      try {
        server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          redirectUri.port,
        );
      } on SocketException {
        if (identical(_login, attempt)) _login = null;
        throw const MusicSdkException(
          'loginListener',
          'Could not open the Spotify sign-in callback',
        );
      }
      if (!identical(_login, attempt) || _generation != generation) {
        await server.close(force: true);
        throw const MusicSdkException(
          'cancelled',
          'Spotify sign-in was cancelled',
        );
      }
      attempt.server = server;
      server.listen((request) async {
        if (request.method != 'GET' ||
            request.uri.path != redirectUri.path ||
            request.uri.queryParameters['state'] != attempt.state) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        _receiveRedirect(attempt, request.uri);
        request.response.headers.contentType = ContentType.text;
        request.response.headers.set('cache-control', 'no-store');
        request.response.write(
          attempt.code == null
              ? 'Spotify sign-in did not complete.'
              : 'Spotify authorization received. Return to the app.',
        );
        await request.response.close();
        await attempt.closeServer();
      });
    }
    attempt.timer = Timer(const Duration(minutes: 10), () {
      if (identical(_login, attempt)) unawaited(cancelLogin());
    });
    final authorize = Uri.https('accounts.spotify.com', '/authorize', {
      'response_type': 'code',
      'client_id': clientId,
      'redirect_uri': redirectUri.toString(),
      'scope': _usesFoliaApi ? _scopes : _webScopes,
      'code_challenge_method': 'S256',
      'code_challenge': base64UrlEncode(
        sha256.convert(utf8.encode(attempt.verifier)).bytes,
      ).replaceAll('=', ''),
      'state': attempt.state,
    });
    return LoginChallenge(key: attempt.key, browserUrl: authorize);
  }

  /// Forward the OAuth redirect here when using an app-handled redirect URI.
  @override
  Future<LoginResult> completeLogin(String key, Uri callback) async {
    final attempt = _login;
    if (attempt == null || attempt.key != key) {
      return const LoginResult(status: LoginStatus.expired);
    }
    if (callback.scheme != redirectUri.scheme ||
        callback.host != redirectUri.host ||
        callback.port != redirectUri.port ||
        callback.path != redirectUri.path ||
        callback.queryParameters['state'] != attempt.state) {
      throw const MusicSdkException(
        'response',
        'Invalid Spotify OAuth redirect',
      );
    }
    _receiveRedirect(attempt, callback);
    return checkLogin(key);
  }

  void _receiveRedirect(_SpotifyLogin attempt, Uri callback) {
    if (!identical(_login, attempt) ||
        attempt.code != null ||
        attempt.error != null)
      return;
    attempt.code = str(callback.queryParameters['code']);
    if (attempt.code == null) {
      attempt.error =
          str(callback.queryParameters['error']) ??
          'Spotify authorization failed';
    }
  }

  @override
  Future<LoginResult> checkLogin(String key) async {
    final attempt = _login;
    if (attempt == null || attempt.key != key) {
      return const LoginResult(status: LoginStatus.expired);
    }
    if (attempt.error case final error?) {
      await cancelLogin();
      return LoginResult(status: LoginStatus.failed, message: error);
    }
    if (attempt.code == null)
      return const LoginResult(status: LoginStatus.waiting);
    return attempt.exchange ??= _finishLogin(attempt);
  }

  Future<LoginResult> _finishLogin(_SpotifyLogin attempt) async {
    try {
      final token = await _tokens({
        'grant_type': 'authorization_code',
        'code': attempt.code!,
        'redirect_uri': redirectUri.toString(),
        'code_verifier': attempt.verifier,
      });
      final account = await _readAccount(token.access);
      if (!identical(_login, attempt))
        return const LoginResult(status: LoginStatus.expired);
      _generation++;
      _refreshing = null;
      _searches.clear();
      _session = _SpotifySession(token, account);
      return const LoginResult(status: LoginStatus.confirmed);
    } finally {
      if (identical(_login, attempt)) _login = null;
      await attempt.close();
    }
  }

  @override
  Future<void> cancelLogin() async {
    final attempt = _login;
    _login = null;
    _generation++;
    _refreshing = null;
    await attempt?.close();
  }

  @override
  Future<void> logout() async {
    _session = null;
    _searches.clear();
    await cancelLogin();
    await super.logout();
  }

  @override
  JsonObject? exportSession() {
    final state = _session;
    return state == null
        ? null
        : {
            'client_id': clientId,
            'tokens': state.token.toJson(),
            'user': {
              'id': state.user.id,
              'nickname': state.user.nickname,
              'avatar_url': state.user.avatarUrl,
              'premium': state.user.vip,
            },
          };
  }

  @override
  void importSession(JsonObject data) {
    final savedClientId = str(data['client_id']);
    if (savedClientId != null && savedClientId != clientId) {
      throw const MusicSdkException(
        'session',
        'The Spotify session belongs to a different OAuth client',
      );
    }
    final tokens = obj(data['tokens']);
    final token = _SpotifyToken(
      _required(tokens['access_token'], 'Spotify access token'),
      _required(tokens['refresh_token'], 'Spotify refresh token'),
      integer(tokens['expires_at']) ?? 0,
    );
    final user = obj(data['user']);
    _generation++;
    _refreshing = null;
    _searches.clear();
    _session = _SpotifySession(
      token,
      Account(
        id: _required(user['id'], 'Spotify user id'),
        nickname: str(user['nickname']) ?? 'Spotify',
        avatarUrl: str(user['avatar_url']),
        vip: user['premium'] == true,
      ),
    );
  }

  Future<_SpotifyToken> _tokens(
    Map<String, String> fields, {
    String? keepRefresh,
  }) async {
    final response = await sdk.request(
      (client) => client.post(
        Uri.https('accounts.spotify.com', '/api/token'),
        body: {'client_id': clientId, ...fields},
      ),
    );
    JsonObject data = {};
    try {
      data = obj(jsonDecode(utf8.decode(response.bodyBytes)));
    } on FormatException {
      if (response.statusCode >= 200 && response.statusCode < 300) {
        throw const MusicSdkException(
          'response',
          'Spotify returned an invalid token response',
        );
      }
    }
    if (data['error'] == 'invalid_grant') {
      throw const MusicSdkException(
        'signedOut',
        'Spotify authorization expired',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicSdkException(
        'http',
        'Spotify could not issue a token',
        platformCode: response.statusCode,
      );
    }
    return _SpotifyToken(
      _required(data['access_token'], 'Spotify access token'),
      _required(data['refresh_token'] ?? keepRefresh, 'Spotify refresh token'),
      DateTime.now().millisecondsSinceEpoch +
          max(60, integer(data['expires_in']) ?? 3600) * 1000,
    );
  }

  Future<String> _accessToken({String? rejected}) async {
    final state = _session;
    if (state == null)
      throw const MusicSdkException('signedOut', 'Sign in to Spotify first');
    final token = state.token;
    if (token.access != rejected &&
        token.expires > DateTime.now().millisecondsSinceEpoch + 60000) {
      return token.access;
    }
    final generation = _generation;
    final request = _refreshing ??= _tokens({
      'grant_type': 'refresh_token',
      'refresh_token': token.refresh,
    }, keepRefresh: token.refresh);
    try {
      final renewed = await request;
      if (_generation != generation || _session == null) {
        throw const MusicSdkException(
          'signedOut',
          'Spotify session changed during renewal',
        );
      }
      _session = _SpotifySession(renewed, _session!.user);
      return renewed.access;
    } on MusicSdkException catch (error) {
      if (error.code == 'signedOut' && _generation == generation)
        _session = null;
      rethrow;
    } finally {
      if (identical(_refreshing, request)) _refreshing = null;
    }
  }

  Future<Object?> _request(
    Uri uri, {
    String? method,
    Object? body,
    String? token,
    Map<String, String> extra = const {},
  }) async {
    Future<Object?> send(String access) async {
      final headers = {
        'authorization': 'Bearer $access',
        'accept': 'application/json',
        'accept-language': 'zh-CN',
        if (body != null) 'content-type': 'application/json',
        ...extra,
      };
      final payload = body == null ? null : jsonEncode(body);
      final response = await sdk.request((client) {
        return switch (method ?? (body == null ? 'GET' : 'POST')) {
          'GET' => client.get(uri, headers: headers),
          'POST' => client.post(uri, headers: headers, body: payload),
          'PUT' => client.put(uri, headers: headers, body: payload),
          'DELETE' => client.delete(uri, headers: headers, body: payload),
          _ => throw ArgumentError.value(
            method,
            'method',
            'Invalid Spotify request method',
          ),
        };
      });
      final status = response.statusCode;
      if (status == 401) {
        throw const MusicSdkException('signedOut', 'Spotify session expired');
      }
      if (status < 200 || status >= 300) {
        throw MusicSdkException(
          'http',
          'Spotify returned HTTP $status',
          platformCode: status,
        );
      }
      if (response.bodyBytes.isEmpty) return null;
      try {
        return jsonDecode(utf8.decode(response.bodyBytes));
      } on FormatException {
        throw const MusicSdkException(
          'response',
          'Spotify returned invalid JSON',
        );
      }
    }

    final access = token ?? await _accessToken();
    try {
      return await send(access);
    } on MusicSdkException catch (error) {
      if (error.code != 'signedOut' || token != null) rethrow;
      return send(await _accessToken(rejected: access));
    }
  }

  Future<JsonObject> _query(
    String name,
    JsonObject variables, {
    String? token,
  }) async {
    if (!_usesFoliaApi) {
      throw const MusicSdkException(
        'unsupported',
        'This operation requires Spotify partner API access',
      );
    }
    final answer = obj(
      await _request(
        Uri.https('api-partner.spotify.com', '/pathfinder/v2/query'),
        token: token,
        body: {
          'operationName': name,
          'variables': variables,
          'extensions': {
            'persistedQuery': {'version': 1, 'sha256Hash': _hashes[name]!},
          },
        },
      ),
    );
    final data = answer['data'];
    if (data is! JsonObject)
      throw MusicSdkException('response', 'Spotify did not answer $name');
    return data;
  }

  Future<void> _change(String name, JsonObject variables) async {
    final data = await _query(name, variables);
    if (data.isEmpty || data.values.any((entry) => entry == null)) {
      throw MusicSdkException('response', 'Spotify rejected $name');
    }
  }

  Future<Account> _readAccount([String? token]) async {
    if (!_usesFoliaApi) {
      final profile = obj(
        await _request(Uri.https('api.spotify.com', '/v1/me'), token: token),
      );
      return Account(
        id: _required(profile['id'], 'Spotify user ID'),
        nickname: str(profile['display_name']) ?? 'Spotify',
        avatarUrl: _spotifyPicture(profile['images']),
        vip: profile['product'] == 'premium',
      );
    }
    final profile = await _query('profileAttributes', {}, token: token);
    final me = obj(at(profile, 'me/profile'));
    final username = _required(me['username'], 'Spotify user name');
    JsonObject plan = {};
    try {
      plan = obj(
        await _request(
          Uri.https('spclient.wg.spotify.com', '/melody/v1/product_state', {
            'market': 'from_token',
          }),
          token: token,
        ),
      );
    } on MusicSdkException {
      // A catalogue entitlement read is optional for a valid profile.
    }
    return Account(
      id: sha256.convert(utf8.encode('folia-spotify:$username')).toString(),
      nickname: str(me['name']) ?? 'Spotify',
      avatarUrl: _spotifyPicture(at(me, 'avatar/sources')),
      vip: plan['product'] == 'premium' || plan['catalogue'] == 'premium',
    );
  }

  @override
  Future<Account?> account() async {
    final saved = _session;
    if (saved == null) return null;
    final generation = _generation;
    try {
      final user = await _readAccount();
      if (generation != _generation || _session == null) return null;
      _session = _SpotifySession(_session!.token, user);
      return user;
    } on MusicSdkException catch (error) {
      if (error.code == 'signedOut') return null;
      rethrow;
    }
  }

  @override
  Future<ProviderCapabilities> capabilities() async =>
      const ProviderCapabilities(
        artistSearch: true,
        artists: true,
        albums: true,
        likes: true,
        playlistTrackMutations: true,
        createPlaylist: true,
      );

  @override
  Future<Page<Track>> search(String query, {int limit = 20, int offset = 0}) =>
      _SpotifyCatalog(this).search(query, limit, offset);

  @override
  Future<Page<Artist>> searchArtists(
    String query, {
    int limit = 20,
    int offset = 0,
  }) => _SpotifyCatalog(this).searchArtists(query, limit, offset);

  @override
  Future<Artist> artist(String artistId) =>
      _SpotifyCatalog(this).artist(artistId);

  @override
  Future<Page<Track>> artistTracks(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) => _SpotifyCatalog(this).artistTracks(artistId, limit, offset);

  @override
  Future<Page<Collection>> artistAlbums(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) => _SpotifyCatalog(this).artistAlbums(artistId, limit, offset);

  @override
  Future<Collection> album(String albumId) =>
      _SpotifyCatalog(this).album(albumId);

  @override
  Future<TrackCatalog> trackCatalog(Track track) =>
      _SpotifyCatalog(this).trackCatalog(track);

  @override
  Future<Lyrics?> lyrics(String songId) => _SpotifyCatalog(this).lyrics(songId);

  @override
  Future<List<Collection>> userPlaylists(String userId) =>
      _SpotifyCatalog(this).userPlaylists();

  @override
  Future<List<Collection>> favoriteAlbums() =>
      _SpotifyCatalog(this).favoriteAlbums();

  @override
  Future<CollectionDetail> collectionDetail(Collection collection) =>
      _SpotifyCatalog(this).collectionDetail(collection);

  @override
  Future<void> likeSong(String songId, {required bool liked}) =>
      _SpotifyCatalog(this).likeSong(songId, liked);

  @override
  Future<List<String>?> likedSongIds() => _SpotifyCatalog(this).likedSongIds();

  @override
  Future<void> setSubscribed(
    Collection collection, {
    required bool subscribed,
  }) => _SpotifyCatalog(this).setSubscribed(collection, subscribed);

  @override
  Future<Collection> createPlaylist(String name) =>
      _SpotifyCatalog(this).createPlaylist(name);

  @override
  Future<void> updatePlaylistTracks(
    Collection playlist,
    Iterable<String> songIds, {
    required bool add,
  }) => _SpotifyCatalog(this).updatePlaylistTracks(playlist, songIds, add);

  @override
  Future<List<ExploreSection>> explore() => _SpotifyCatalog(this).explore();

  @override
  Future<RadioFeed> radioFeed({int limit = 20}) =>
      _SpotifyCatalog(this).radioFeed(limit);

  @override
  Future<AudioSource> audioSource(
    Track track, {
    AudioQuality quality = AudioQuality.high,
  }) async {
    throw const MusicSdkException(
      'unsupported',
      'Spotify does not expose a direct audio URL',
    );
  }

  /// The host application may open this address to play the track in Spotify.
  Uri spotifyTrackPage(Track track) {
    requireTrack(track);
    _uri(track.id, 'track');
    return Uri.https('open.spotify.com', '/track/${track.id}');
  }
}

class _SpotifyLogin {
  final String key = randomHex(16);
  final String verifier = randomHex(32);
  final String state = randomHex(16);
  HttpServer? server;
  Timer? timer;
  String? code;
  String? error;
  Future<LoginResult>? exchange;

  Future<void> closeServer() async {
    final current = server;
    server = null;
    await current?.close();
  }

  Future<void> close() async {
    timer?.cancel();
    await closeServer();
  }
}

class _SpotifyToken {
  const _SpotifyToken(this.access, this.refresh, this.expires);
  final String access;
  final String refresh;
  final int expires;

  JsonObject toJson() => {
    'access_token': access,
    'refresh_token': refresh,
    'expires_at': expires,
  };
}

class _SpotifySession {
  const _SpotifySession(this.token, this.user);
  final _SpotifyToken token;
  final Account user;
}

String _required(Object? value, String field) =>
    str(value) ?? (throw MusicSdkException('response', '$field is missing'));

const _foliaClientId = '65b708073fc0480ea92a077233ca87bd';
const _webScopes =
    'user-read-private playlist-read-private user-library-read user-library-modify '
    'playlist-modify-private playlist-modify-public';
const _scopes =
    'app-remote-control playlist-modify playlist-modify-private playlist-modify-public playlist-read '
    'playlist-read-collaborative playlist-read-private streaming ugc-image-upload user-follow-modify user-follow-read '
    'user-library-modify user-library-read user-modify user-modify-playback-state user-modify-private user-personalized '
    'user-read-birthdate user-read-currently-playing user-read-email user-read-play-history user-read-playback-position '
    'user-read-playback-state user-read-private user-read-recently-played user-top-read';

const _hashes = <String, String>{
  'home': '3357ffed7961629ba92b4e0a41514e4d5004a14355c964c23ce442205c9e44a1',
  'homeSection':
      'd62af2714f2623c923cc9eeca4b9545b4363abaa9188a9e94e2b63b823419a2c',
  'browsePage':
      'f5c4e6d668f5716464a231c1cc8b22c1cbf6ad68b09929fd7de813a30581298b',
  'queryWhatsNewFeed':
      '3b53dede3c6054e8b7c962dd280eb6761c5d1c82b06b039f4110d76a62b4966b',
  'profileAttributes':
      '53bcb064f6cd18c23f752bc324a791194d20df612d8e1239c735144ab0399ced',
  'libraryV3':
      '390c78e5b951029bad359785e69b07b536a509c581cbcd0aded5e5067f187455',
  'fetchLibraryTracks':
      '087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240',
  'fetchPlaylist':
      'cd2275433b29f7316176e7b5b5e098ae7744724e1a52d63549c76636b3257749',
  'getAlbum':
      'b9bfabef66ed756e5e13f68a942deb60bd4125ec1f1be8cc42769dc0259b4b10',
  'queryArtistOverview':
      '7f86ff63e38c24973a2842b672abe44c910c1973978dc8a4a0cb648edef34527',
  'queryArtistDiscographyAll':
      '5e07d323febb57b4a56a42abbf781490e58764aa45feb6e3dc0591564fc56599',
  'searchTracks':
      'bc1ca2fcd0ba1013a0fc88e6cc4f190af501851e3dafd3e1ef85840297694428',
  'getTrack':
      '612585ae06ba435ad26369870deaae23b5c8800a256cd8a57e08eddc25a37294',
  'areEntitiesInLibrary':
      '134337999233cc6fdd6b1e6dbf94841409f04a946c5c7b744b09ba0dfe5a85ed',
  'addToLibrary':
      '896ebcb47815681340860d121cb5d494e157e2a78d3950385cd54e0393c67148',
  'removeFromLibrary':
      '896ebcb47815681340860d121cb5d494e157e2a78d3950385cd54e0393c67148',
  'addItemsToRootlist':
      'bd9c5cae1ee80ebca05d7ed12fd394216f49a20ce72d9dc762868df0f14522ea',
  'removeItemsFromRootlist':
      '3422f1866532820a1d8d0560f88542dbdbd35d0377ee5ecd49593590f5f1e86b',
  'addToPlaylist':
      '47b2a1234b17748d332dd0431534f22450e9ecbb3d5ddcdacbd83368636a0990',
};
