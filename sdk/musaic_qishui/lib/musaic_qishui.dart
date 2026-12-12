import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:musaic_sdk/musaic_sdk.dart';
import 'package:musaic_sdk/provider_support.dart';
import 'package:pointycastle/export.dart';

export 'package:musaic_sdk/musaic_sdk.dart';

part 'src/auth.dart';
part 'src/catalog.dart';

/// The Qishui car client's catalog, signed-in library, and plaintext streams.
final class QishuiSdk extends MusicProvider {
  QishuiSdk(MusicSdk sdk) : super(sdk, id: 'qishui', displayName: '汽水音乐');

  final _random = Random.secure();
  String _deviceId =
      '1' + List.generate(18, (_) => Random.secure().nextInt(10)).join();
  _GuardCredential? _credential;
  String? _publicToken;
  Future<String>? _tokenRequest;
  Future<Account?>? _accountRequest;
  _QrAttempt? _attempt;
  final _searches = <(String, String), _QishuiSearchWalk>{};
  final _feedRequests = <(String, String?), ({int count, int selectedAt})>{};
  final _activeScenes = <String, String?>{};
  int _feedTotal = 0;
  final _shown = <String>{};
  int _generation = 0;

  @override
  Future<List<LoginMethod>> loginMethods() async => const [
    LoginMethod(id: 'douyin', labelKey: 'home.loginMethodQishuiDouyin'),
  ];

  @override
  Future<LoginChallenge> beginLogin({String method = ''}) async {
    if (method.isNotEmpty && method != 'douyin') {
      throw const MusicSdkException(
        'unsupported',
        'Qishui uses Douyin QR login',
      );
    }
    final generation = ++_generation;
    _attempt = null;
    _accountRequest = null;
    final response = await _request(
      Uri.https('open.douyin.com', '/oauth/get_qrcode/', _qrParams),
    );
    if (_generation != generation) {
      throw const MusicSdkException(
        'cancelled',
        'Qishui sign-in was cancelled',
      );
    }
    final data = obj(response.data['data']);
    final token = _required(data['token'], 'Qishui QR key');
    final image = base64Decode(_required(data['qrcode'], 'Qishui QR image'));
    _attempt = _QrAttempt(token);
    return LoginChallenge(key: token, imageBytes: image);
  }

  @override
  Future<LoginResult> checkLogin(String key) async {
    final attempt = _attempt;
    if (attempt == null ||
        attempt.key != key ||
        DateTime.now().isAfter(attempt.expires)) {
      if (attempt?.key == key) _attempt = null;
      return const LoginResult(status: LoginStatus.expired);
    }
    final active = attempt.request ??= _check(attempt);
    try {
      return await active;
    } finally {
      if (identical(attempt.request, active)) attempt.request = null;
    }
  }

  Future<LoginResult> _check(_QrAttempt attempt) async {
    final result = await _request(
      Uri.https('open.douyin.com', '/oauth/check_qrcode/', {
        ..._qrParams,
        'token': attempt.key,
        'timestamp': '$nowMillis',
      }),
    );
    if (!identical(_attempt, attempt))
      return const LoginResult(status: LoginStatus.expired);
    final data = obj(result.data['data']);
    switch (data['status']) {
      case 'new':
        return const LoginResult(status: LoginStatus.waiting);
      case 'scanned':
        return const LoginResult(status: LoginStatus.scanned);
      case 'expired':
        _attempt = null;
        return const LoginResult(status: LoginStatus.expired);
      case 'refused':
        _attempt = null;
        return const LoginResult(
          status: LoginStatus.failed,
          message: 'Qishui authorization was declined',
        );
      case 'confirmed':
        break;
      default:
        throw const MusicSdkException('response', 'Invalid Qishui QR status');
    }
    final code = _required(
      data['code'] ?? data['auth_code'],
      'Qishui authorization code',
    );
    final access = await _request(
      _query('open.qishui.com', '$_prefix/access/code/get/', {
        'auth_code': code,
      }),
    );
    final guard = _newGuard();
    final session = await _ticket(_unwrap(access.data), guard.key, {
      'bd-ticket-guard-client-csr': guard.csr,
    });
    final user = await _readAccount(session);
    if (!identical(_attempt, attempt))
      return const LoginResult(status: LoginStatus.expired);
    _generation++;
    _credential = session.withAccount(user);
    _accountRequest = null;
    _attempt = null;
    _clearCatalogState();
    return const LoginResult(status: LoginStatus.confirmed);
  }

  @override
  Future<void> cancelLogin() async {
    _generation++;
    _attempt = null;
    _accountRequest = null;
  }

  @override
  Future<void> logout() async {
    _credential = null;
    _clearCatalogState();
    await cancelLogin();
    await super.logout();
  }

  @override
  JsonObject? exportSession() => _credential == null
      ? null
      : {'device_id': _deviceId, 'credential': _credential!.toJson()};

  @override
  void importSession(JsonObject session) {
    final deviceId = _required(
      session['device_id'],
      'Qishui device identifier',
    );
    if (!RegExp(r'^[0-9]{19}$').hasMatch(deviceId)) {
      throw const MusicSdkException(
        'session',
        'Invalid Qishui device identifier',
      );
    }
    final credential = _GuardCredential.fromJson(obj(session['credential']));
    _generation++;
    _attempt = null;
    _deviceId = deviceId;
    _credential = credential;
    _publicToken = null;
    _tokenRequest = null;
    _accountRequest = null;
    _clearCatalogState();
  }

  void _clearCatalogState() {
    _searches.clear();
    _feedRequests.clear();
    _activeScenes.clear();
    _feedTotal = 0;
    _shown.clear();
  }

  Future<Account> _readAccount(_GuardCredential session) async {
    final data = await _platform(
      '/me/info/',
      {},
      signedIn: true,
      usingCredential: session,
    );
    final user = obj(data['my_info']);
    final id = _required(user['id'], 'Qishui account identifier');
    if (id.length > 512 || id.contains(RegExp(r'\s'))) {
      throw const MusicSdkException(
        'response',
        'Qishui returned an invalid account identifier',
      );
    }
    return Account(
      id: id,
      nickname: str(user['nickname']) ?? '',
      avatarUrl: _qishuiImage(
        user['medium_avatar_url'] ??
            user['avatar_url'] ??
            user['thumb_avatar_url'],
      ),
      vip: user['is_vip'] == true || (integer(user['is_vip']) ?? 0) != 0,
    );
  }

  @override
  Future<Account?> account() async {
    final old = _credential;
    if (old == null) return null;
    final request = _accountRequest ??= _renewAccount(old);
    try {
      return await request;
    } finally {
      if (identical(_accountRequest, request)) _accountRequest = null;
    }
  }

  Future<Account?> _renewAccount(_GuardCredential old) async {
    final generation = _generation;
    try {
      var next = old;
      if (old.expiresAt < nowMillis + 3600000) {
        final refreshed = await _request(
          _query('open.qishui.com', '$_prefix/access/code/refresh/', {
            'access_code': old.accessCode,
          }),
        );
        final access = _unwrap(refreshed.data);
        next = await _ticket(
          {
            ...access,
            if (access['open_id'] == null && access['open_uid'] == null)
              'open_id': old.openId,
          },
          old.key,
          {'bd-ticket-guard-client-cert': old.certificate},
        );
      }
      final user = await _readAccount(next);
      if (_generation != generation ||
          (old.userId != null && old.userId != user.id))
        return null;
      _credential = next.withAccount(user);
      return user;
    } on MusicSdkException catch (error) {
      if (error.code != 'signedOut') rethrow;
      if (_generation == generation) _credential = null;
      return null;
    }
  }

  Future<_GuardCredential> _ticket(
    JsonObject access,
    BigInt key,
    Map<String, String> guard,
  ) async {
    final accessCode = _required(access['access_code'], 'Qishui access code');
    final openId = str(access['open_id']) ?? str(access['open_uid']) ?? '';
    final response = await _request(
      Uri.https('open-client.douyin.com', '/passport/open/get_access_ticket/', {
        'aid': '1128',
        'client_key': _clientKey,
        'device_platform': 'android',
      }),
      headers: {'bd-ticket-guard-version': '1', ...guard},
      form: {'access_code': accessCode, 'open_id': openId},
    );
    final raw = _required(
      response.headers['bd-ticket-guard-server-data'],
      'Qishui guard response',
    );
    final server = obj(jsonDecode(utf8.decode(base64Decode(raw))));
    final certificate = _required(
      server['client_cert'],
      'Qishui guard certificate',
    );
    return _GuardCredential(
      key: key,
      ticket: _required(server['ticket'], 'Qishui access ticket'),
      certificate: certificate.contains('-----BEGIN')
          ? base64Encode(utf8.encode(certificate))
          : certificate,
      signature: _required(
        server['ts_sign'],
        'Qishui guard timestamp signature',
      ),
      accessCode: accessCode,
      openId: openId,
      expiresAt: _expiry(access['expires_time']),
    );
  }

  int get nowMillis => DateTime.now().millisecondsSinceEpoch;

  Uri _query(
    String host,
    String path, [
    Map<String, String> extra = const {},
  ]) => Uri.https(host, path, {
    ..._common,
    'device_id': _deviceId,
    'did': _deviceId,
    'iid': _deviceId,
    'vehicle_id': 'qishui-$_deviceId',
    '_timestamp': (nowMillis ~/ 1000).toString(),
    '_nonce': _random.nextInt(65536).toString(),
    ...extra,
  });

  Future<({JsonObject data, Map<String, String> headers})> _request(
    Uri uri, {
    JsonObject? body,
    Map<String, String>? form,
    Map<String, String> headers = const {},
  }) async {
    final allHeaders = {'user-agent': 'LunaOpenSDK/1.0.10', ...headers};
    final response = await sdk.request(
      (client) => body != null
          ? client.post(
              uri,
              headers: {...allHeaders, 'content-type': 'application/json'},
              body: jsonEncode(body),
            )
          : form != null
          ? client.post(uri, headers: allHeaders, body: form)
          : client.get(uri, headers: allHeaders),
    );
    final code = response.statusCode;
    if (code == 401 || code == 403)
      throw const MusicSdkException('signedOut', 'Qishui session expired');
    if (code < 200 || code >= 300)
      throw MusicSdkException(
        'http',
        'Qishui request failed',
        platformCode: code,
      );
    Object? parsed;
    try {
      parsed = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const MusicSdkException('response', 'Qishui returned invalid JSON');
    }
    if (parsed is! JsonObject)
      throw const MusicSdkException(
        'response',
        'Qishui response was not an object',
      );
    final server =
        integer(parsed['err_no']) ??
        integer(at(parsed, 'data/error_code')) ??
        0;
    if (const [28001003, 28001007, 10007].contains(server)) {
      throw const MusicSdkException('signedOut', 'Qishui session expired');
    }
    if (server != 0) throw platformError(server);
    return (data: parsed, headers: response.headers);
  }

  Future<String> _clientToken({String? rejected}) async {
    final token = _publicToken;
    if (token != null && token != rejected) return token;
    final device = _deviceId;
    final request = _tokenRequest ??= () async {
      final response = await _request(
        _query('open.qishui.com', '$_prefix/client/token/get/', {
          'trigger_type': 'cold_start',
        }),
      );
      return _required(response.data['client_token'], 'Qishui client token');
    }();
    try {
      final fetched = await request;
      if (_deviceId != device)
        throw const MusicSdkException(
          'cancelled',
          'Qishui device changed during token request',
        );
      return _publicToken = fetched;
    } finally {
      if (identical(_tokenRequest, request)) _tokenRequest = null;
    }
  }

  Future<JsonObject> _platform(
    String path,
    JsonObject body, {
    bool signedIn = false,
    _GuardCredential? usingCredential,
  }) async {
    if (signedIn &&
        usingCredential == null &&
        _credential != null &&
        _credential!.expiresAt < nowMillis + 60000) {
      if (await account() == null) {
        throw const MusicSdkException('signedOut', 'Qishui session expired');
      }
    }
    final session = usingCredential ?? _credential;
    final userId = usingCredential == null ? session?.userId : null;
    final fields = {
      ...body,
      'common_params': {if (userId != null) 'user_id': userId},
    };
    final uri = _query('open.douyin.com', '$_prefix$path');
    if (signedIn) {
      if (session == null)
        throw const MusicSdkException('signedOut', 'Sign in to Qishui first');
      try {
        return _data(
          (await _request(
            uri,
            body: fields,
            headers: session.headers(path, nowMillis ~/ 1000),
          )).data,
        );
      } on MusicSdkException catch (error) {
        if (error.platformCode == 28001008)
          throw const MusicSdkException('signedOut', 'Qishui session expired');
        rethrow;
      }
    }
    final token = await _clientToken();
    try {
      return _data(
        (await _request(
          uri,
          body: fields,
          headers: {'access-token': token},
        )).data,
      );
    } on MusicSdkException catch (error) {
      if (error.platformCode != 28001008 || !_retryable.contains(path)) rethrow;
      return _data(
        (await _request(
          uri,
          body: fields,
          headers: {'access-token': await _clientToken(rejected: token)},
        )).data,
      );
    }
  }

  @override
  Future<ProviderCapabilities> capabilities() async =>
      const ProviderCapabilities(
        artistSearch: true,
        artists: true,
        audioQualities: [
          AudioQuality.standard,
          AudioQuality.high,
          AudioQuality.lossless,
          AudioQuality.hires,
        ],
      );

  @override
  Future<Page<Track>> search(String query, {int limit = 20, int offset = 0}) =>
      _QishuiCatalog(this).search(query, limit, offset, 'track', _qishuiTrack);

  @override
  Future<Page<Artist>> searchArtists(
    String query, {
    int limit = 20,
    int offset = 0,
  }) => _QishuiCatalog(
    this,
  ).search(query, limit, offset, 'artist', _qishuiArtist);

  @override
  Future<Artist> artist(String artistId) =>
      _QishuiCatalog(this).artist(artistId);

  @override
  Future<Page<Track>> artistTracks(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) => _QishuiCatalog(this).artistTracks(artistId, limit, offset);

  /// Looks up one public track by its Qishui ID.
  Future<Track?> trackDetails(String songId) =>
      _QishuiCatalog(this).trackDetails(songId);

  @override
  Future<TrackCatalog> trackCatalog(Track track) =>
      _QishuiCatalog(this).trackCatalog(track);

  @override
  Future<Lyrics?> lyrics(String songId) => _QishuiCatalog(this).lyrics(songId);

  @override
  Future<AudioSource> audioSource(
    Track track, {
    AudioQuality quality = AudioQuality.high,
  }) => _QishuiCatalog(this).audioSource(track, quality);

  @override
  Future<List<Collection>> userPlaylists(String userId) =>
      _QishuiCatalog(this).userPlaylists();

  @override
  Future<CollectionDetail> collectionDetail(Collection collection) =>
      _QishuiCatalog(this).collectionDetail(collection);

  @override
  Future<RadioFeed> radioFeed({int limit = 20}) =>
      _QishuiCatalog(this).radioFeed(limit);

  @override
  Future<List<ExploreSection>> explore() => _QishuiCatalog(this).explore();
}

String _required(Object? value, String field) =>
    str(value) ?? (throw MusicSdkException('response', '$field is missing'));

JsonObject _data(JsonObject response) {
  final data = response['data'];
  if (data is! JsonObject)
    throw const MusicSdkException(
      'response',
      'Qishui response data is missing',
    );
  return data;
}

JsonObject _unwrap(JsonObject response) =>
    response['data'] is JsonObject ? obj(response['data']) : response;

const _prefix = '/api/luna/v1/platform';
const _clientKey = 'aw4bbxfujo741d09';
const _common = <String, String>{
  'aid': '765213',
  'app_id': '765213',
  'app_name': 'byte_autoservice_lite',
  'version_code': '100010',
  'version_name': '1.0.10',
  'channel': 'bydSong',
  'sdk_aid': '753999',
  'caller_name': 'luna_open_sdk',
  'sdk_version_code': '100000100',
  'sdk_version_name': '0.0.1',
  'sdk_channel': 'Test',
  'vehicle_type': 'BYD',
  'device_brand': 'BYD',
  'device_type': 'BYD',
  'device_platform': 'android',
  'resolution': '1920x1080',
  'os_version': '13',
  'ac': 'wifi',
};

const _retryable = {
  '/search/',
  '/playlist/detail/',
  '/media/mget/',
  '/media/mcheck/',
  '/artist/detail/',
  '/artist/tracks/',
  '/feed/mode/',
  '/feed/song-tab/',
};

final _qrParams = <String, String>{
  'aid': '1128',
  'client_key': _clientKey,
  'state': '',
  'next': '',
  'jump_type': 'native',
  'scope':
      'user_info,luna.openapi.platform.interaction,luna.openapi.platform.me_tab,luna.commerce.openapi_platform.vip_info',
  'optional_scope_check': '',
  'optional_scope_uncheck': '',
  'customize_params': '{"source":"pc_auth","not_skip_confirm":"true"}',
  'source_from': 'native',
  'device_platform': 'android',
  'app_identity': md5.convert(utf8.encode('com.luna.music.car')).toString(),
  'signature': 'cf9024ea72d9c71813238b13ea107a3d',
};
