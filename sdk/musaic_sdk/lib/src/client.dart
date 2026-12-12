import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http_client;

import 'error.dart';
import 'models.dart';

/// Implement with the host app's secure storage to restore sessions across launches.
abstract interface class MusicSessionStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Shared HTTP client and optional cache for the Dart music providers.
final class MusicSdk {
  MusicSdk({
    http_client.Client? httpClient,
    this.cacheDirectory,
    this.sessionService = 'musaic',
    this.sessionStore,
    this.timeout = const Duration(seconds: 30),
  }) : _http = httpClient ?? http_client.Client(),
       _ownsClient = httpClient == null;

  final http_client.Client _http;
  final bool _ownsClient;
  final Directory? cacheDirectory;
  final String sessionService;
  final MusicSessionStore? sessionStore;
  final Duration timeout;
  final Map<String, ProviderInfo> _providers = {};
  final Set<MusicProvider> _clients = Set.identity();
  final Map<String, Future<File>> _downloads = {};
  Future<void>? _closing;

  static Future<MusicSdk> open({
    Directory? cacheDirectory,
    String sessionService = 'musaic',
    MusicSessionStore? sessionStore,
    http_client.Client? httpClient,
  }) async => MusicSdk(
    cacheDirectory: cacheDirectory,
    sessionService: sessionService,
    sessionStore: sessionStore,
    httpClient: httpClient,
  );

  http_client.Client get http {
    _ensureOpen();
    return _http;
  }

  Future<List<ProviderInfo>> providers() async {
    _ensureOpen();
    return List.unmodifiable(_providers.values);
  }

  void _ensureOpen() {
    if (_closing != null) {
      throw const MusicSdkException('closed', 'SDK client has closed');
    }
  }

  void _register(MusicProvider provider) {
    _ensureOpen();
    _clients.add(provider);
    _providers[provider.id] = ProviderInfo(
      id: provider.id,
      displayName: provider.displayName,
    );
  }

  Future<Object?> getJson(Uri url, {Map<String, String>? headers}) =>
      _decode((client) => client.get(url, headers: headers));

  Future<Object?> postJson(
    Uri url,
    Object? body, {
    Map<String, String>? headers,
  }) => _decode(
    (client) => client.post(
      url,
      headers: {'content-type': 'application/json', ...?headers},
      body: jsonEncode(body),
    ),
  );

  /// Runs a provider-specific request with the SDK timeout and transport errors.
  Future<T> request<T>(Future<T> Function(http_client.Client) send) async {
    try {
      return await send(http).timeout(timeout);
    } on TimeoutException {
      throw const MusicSdkException(
        'timeout',
        'Music service request timed out',
      );
    } on http_client.ClientException {
      throw const MusicSdkException(
        'network',
        'Music service connection failed',
      );
    } on SocketException {
      throw const MusicSdkException(
        'network',
        'Music service connection failed',
      );
    } on TlsException {
      throw const MusicSdkException(
        'network',
        'Music service TLS connection failed',
      );
    }
  }

  Future<Object?> _decode(
    Future<http_client.Response> Function(http_client.Client) send,
  ) async {
    final response = await request(send);
    _checkHttp(response.statusCode);
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const MusicSdkException(
        'response',
        'Music service returned invalid JSON',
      );
    }
  }

  void _checkHttp(int status) {
    if (status == 401)
      throw const MusicSdkException(
        'signedOut',
        'The session is missing or has expired',
      );
    if (status < 200 || status >= 300) {
      throw MusicSdkException(
        'http',
        'Music service returned HTTP $status',
        platformCode: status,
      );
    }
  }

  Future<File> _download(Uri url, String extension) {
    _ensureOpen();
    final root = cacheDirectory;
    if (root == null)
      throw const MusicSdkException('cache', 'No cache directory was supplied');
    if (!const ['https', 'http'].contains(url.scheme)) {
      throw const MusicSdkException('response', 'Invalid download address');
    }
    final key = sha256.convert(utf8.encode(url.toString())).toString();
    final suffix = RegExp(r'^[a-zA-Z0-9]{1,10}$').hasMatch(extension)
        ? extension
        : 'bin';
    final path = '${root.path}${Platform.pathSeparator}$key.$suffix';
    return _downloads.putIfAbsent(path, () async {
      try {
        await root.create(recursive: true);
        final file = File(path);
        if (await file.exists()) return file;
        final temporary = await root.createTemp('download-');
        try {
          final partial = File(
            '${temporary.path}${Platform.pathSeparator}part',
          );
          final response = await request(
            (client) => client.send(http_client.Request('GET', url)),
          );
          if (response.statusCode < 200 || response.statusCode >= 300) {
            await response.stream.listen(null).cancel();
            _checkHttp(response.statusCode);
          }
          await response.stream.timeout(timeout).pipe(partial.openWrite());
          return await partial.rename(path);
        } finally {
          await temporary.delete(recursive: true);
        }
      } finally {
        _downloads.remove(path);
      }
    });
  }

  Future<void> close() => _closing ??= Future<void>.microtask(_close);

  Future<void> _close() async {
    try {
      await Future.wait(_clients.map((provider) => provider.cancelLogin()));
    } finally {
      _clients.clear();
      if (_ownsClient) _http.close();
    }
  }
}

/// Common provider interface. Overrides in each package implement platform capabilities.
abstract base class MusicProvider {
  MusicProvider(this.sdk, {required this.id, required this.displayName}) {
    sdk._register(this);
  }

  final MusicSdk sdk;
  final String id;
  final String displayName;

  Never unsupported(String operation) => throw MusicSdkException(
    'unsupported',
    '$displayName does not support $operation',
  );

  Track song(String songId) => Track.reference(provider: id, id: songId);

  void requireTrack(Track track) {
    if (track.provider != id) {
      throw const MusicSdkException(
        'invalidArgument',
        'Track belongs to another provider',
      );
    }
  }

  Future<ProviderCapabilities> capabilities() async =>
      const ProviderCapabilities();

  Future<Page<Track>> search(String query, {int limit = 20, int offset = 0});

  Future<Page<Artist>> searchArtists(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async => unsupported('artist search');

  Future<Artist> artist(String artistId) async => unsupported('artist details');

  Future<Page<Track>> artistTracks(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) async => unsupported('artist tracks');

  Future<Page<Collection>> artistAlbums(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) async => unsupported('artist albums');

  Future<TrackCatalog> trackCatalog(Track track) async {
    requireTrack(track);
    final albumId = track.albumId;
    return TrackCatalog(
      artists: track.artists,
      album: albumId == null || albumId.isEmpty
          ? null
          : Collection(
              provider: id,
              id: albumId,
              kind: CollectionKind.album,
              name: track.album ?? '',
              coverUrl: track.coverUrl,
              creator: track.albumArtist ?? track.artist,
            ),
    );
  }

  Future<Collection> album(String albumId) async =>
      unsupported('album details');

  Future<AudioSource> audioSource(
    Track track, {
    AudioQuality quality = AudioQuality.high,
  }) async => unsupported('direct audio URLs');

  Future<File> fetchAudio(
    Track track, {
    AudioQuality quality = AudioQuality.high,
  }) async {
    requireTrack(track);
    final source = await audioSource(track, quality: quality);
    return sdk._download(source.url, source.extension);
  }

  Future<File> fetchCover(Uri url, {int size = 512}) =>
      sdk._download(sizedCover(url, size), 'img');

  Uri sizedCover(Uri url, int size) => url;

  Future<Lyrics?> lyrics(String songId) async => unsupported('lyrics');

  Future<List<ChorusRange>> chorusRanges(String songId) async => const [];

  Future<List<LoginMethod>> loginMethods() async => const [];

  Future<LoginChallenge> beginLogin({String method = ''}) async =>
      unsupported('login');

  /// For browser flows where the app handles the OAuth redirect.
  Future<LoginResult> completeLogin(String key, Uri callback) async =>
      unsupported('browser login callbacks');

  Future<LoginResult> checkLogin(String key) async => unsupported('login');

  Future<void> cancelLogin() async {}

  Future<Account?> account() async => null;

  Future<void> logout() async => forgetSession();

  /// Session data can contain access tokens and should be stored securely by the app.
  JsonObject? exportSession() => null;

  void importSession(JsonObject session) => unsupported('saved sessions');

  String get _sessionKey => '${sdk.sessionService}:$id';

  Future<bool> restoreSession() async {
    final raw = await sdk.sessionStore?.read(_sessionKey);
    if (raw == null) return false;
    try {
      importSession(jsonDecode(raw) as JsonObject);
    } on FormatException {
      throw const MusicSdkException('session', 'Saved session is invalid');
    } on TypeError {
      throw const MusicSdkException('session', 'Saved session is invalid');
    }
    return true;
  }

  Future<void> saveSession() async {
    final store = sdk.sessionStore;
    if (store == null)
      throw const MusicSdkException(
        'session',
        'No secure session store was supplied',
      );
    final value = exportSession();
    if (value == null) {
      await store.delete(_sessionKey);
    } else {
      await store.write(_sessionKey, jsonEncode(value));
    }
  }

  Future<void> forgetSession() async => sdk.sessionStore?.delete(_sessionKey);

  Future<List<Collection>> userPlaylists(String userId) async =>
      unsupported('user playlists');

  Future<CollectionDetail> collectionDetail(Collection collection) async =>
      unsupported('collections');

  Future<void> setSubscribed(
    Collection collection, {
    required bool subscribed,
  }) async => unsupported('saving collections');

  Future<List<Collection>> favoriteAlbums() async =>
      unsupported('favorite albums');

  Future<RadioFeed> radioFeed({int limit = 20}) async => unsupported('radio');

  Future<List<ExploreSection>> explore() async => unsupported('explore');

  Future<void> likeSong(String songId, {required bool liked}) async =>
      unsupported('liking songs');

  Future<List<String>?> likedSongIds() async => null;

  Future<void> updatePlaylistTracks(
    Collection playlist,
    Iterable<String> songIds, {
    required bool add,
  }) async => unsupported('editing playlists');

  Future<Collection> createPlaylist(String name) async =>
      unsupported('creating playlists');

  Future<bool> playbackReportingReady() async => false;

  Future<bool> canReportPlayback(Track track) async => false;

  Future<void> reportPlayback(
    Track track, {
    required double playedSeconds,
    required double totalSeconds,
    AudioQuality quality = AudioQuality.high,
  }) async => unsupported('playback reporting');
}
