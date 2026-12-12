import 'dart:math' as math;

import 'package:musaic_sdk/musaic_sdk.dart';
import 'package:musaic_sdk/provider_support.dart';

import 'lyrics_text.dart';
import 'protocol.dart';
import 'src/api.dart';

export 'package:musaic_sdk/musaic_sdk.dart';

part 'src/catalog.dart';
part 'src/library.dart';

final class BodianSdk extends MusicProvider
    with _BodianCatalog, _BodianLibrary {
  BodianSdk(MusicSdk sdk)
    : _api = BodianApi(sdk),
      super(sdk, id: 'bodian', displayName: '波点音乐');

  @override
  final BodianApi _api;
  String? _loginKey;
  int _loginGeneration = 0;
  Future<LoginResult>? _poll;

  @override
  Future<ProviderCapabilities> capabilities() async =>
      const ProviderCapabilities(
        artistSearch: true,
        artists: true,
        albums: true,
        audioQualities: [
          AudioQuality.standard,
          AudioQuality.high,
          AudioQuality.lossless,
        ],
      );

  @override
  Future<List<LoginMethod>> loginMethods() async => const [
    LoginMethod(id: 'qr', labelKey: 'login.qr'),
  ];

  @override
  Future<LoginChallenge> beginLogin({String method = ''}) async {
    if (method.isNotEmpty && method != 'qr')
      return unsupported('that sign-in method');
    final generation = ++_loginGeneration;
    _loginKey = null;
    _poll = null;
    final data = await _api.call(
      '/api/ucenter/login/qrCode',
      signed: true,
      anonymous: true,
    );
    if (generation != _loginGeneration)
      throw const MusicSdkException('cancelled', 'Bodian sign-in cancelled');
    final key = str(at(data, '/data/qrCode'));
    if (key == null)
      throw const MusicSdkException(
        'response',
        'Bodian did not return a QR key',
      );
    _loginKey = key;
    return LoginChallenge(key: key, qrUrl: bodianQrUrl(key));
  }

  @override
  Future<LoginResult> checkLogin(String key) {
    if (_loginKey != key)
      return Future.value(const LoginResult(status: LoginStatus.expired));
    final generation = _loginGeneration;
    return _poll ??= _checkLogin(key, generation).whenComplete(() {
      if (generation == _loginGeneration) _poll = null;
    });
  }

  Future<LoginResult> _checkLogin(String key, int generation) async {
    final response = await _api.call(
      '/api/ucenter/login/qrCodeStatus',
      query: {'qrCode': key},
      signed: true,
      anonymous: true,
    );
    if (generation != _loginGeneration)
      return const LoginResult(status: LoginStatus.expired);
    final status = integer(at(response, '/data/status'));
    switch (status) {
      case 1:
        return const LoginResult(status: LoginStatus.waiting, code: 1);
      case 2:
        _loginKey = null;
        return const LoginResult(status: LoginStatus.expired, code: 2);
      case 3:
        break;
      default:
        return LoginResult(
          status: LoginStatus.failed,
          code: status,
          message: 'Unrecognized Bodian QR status',
        );
    }
    final JsonObject login;
    try {
      login = obj(
        (await _api.call(
          '/api/ucenter/users/login',
          body: {'authType': 10, 'qrCode': key},
          post: true,
          signed: true,
          anonymous: true,
        ))['data'],
      );
    } on MusicSdkException catch (error) {
      if (error.platformCode == 11027)
        return const LoginResult(status: LoginStatus.scanned, code: 11027);
      rethrow;
    }
    if (generation != _loginGeneration)
      return const LoginResult(status: LoginStatus.expired);
    final user = obj(login['userInfo'] ?? login['user']);
    final id = bodianAccountId(login, user);
    final token = str(login['token']);
    if (id == null || token == null || token.trim().isEmpty) {
      return const LoginResult(
        status: LoginStatus.failed,
        message: 'Invalid Bodian login session',
      );
    }
    _api.uid = id;
    _api.token = token;
    _api.nickname = str(user['nickname']);
    _api.avatarUrl = _secure(user['headImg'] ?? user['avatarUrl']);
    _loginKey = null;
    return const LoginResult(status: LoginStatus.confirmed);
  }

  @override
  Future<void> cancelLogin() async {
    ++_loginGeneration;
    _loginKey = null;
    _poll = null;
  }

  @override
  JsonObject? exportSession() => !_api.signedIn
      ? null
      : {
          'device_id': _api.deviceId,
          'uid': _api.uid,
          'token': _api.token,
          'nickname': _api.nickname,
          'avatar_url': _api.avatarUrl,
        };

  @override
  void importSession(JsonObject session) {
    final device = str(session['device_id']);
    final uid = str(session['uid']);
    final token = str(session['token']);
    if (device == null ||
        uid == null ||
        !_validId(uid) ||
        token == null ||
        token.trim().isEmpty) {
      throw const FormatException('Invalid Bodian session');
    }
    _api.deviceId = device;
    _api.uid = uid;
    _api.token = token;
    _api.nickname = str(session['nickname']);
    _api.avatarUrl = str(session['avatar_url']);
  }

  @override
  Future<Account?> account() async => !_api.signedIn
      ? null
      : Account(
          id: _api.uid!,
          nickname: _api.nickname ?? '',
          avatarUrl: _api.avatarUrl,
        );

  @override
  Future<void> logout() async {
    await cancelLogin();
    _api.uid = null;
    _api.token = null;
    _api.nickname = null;
    _api.avatarUrl = null;
    await forgetSession();
  }

  @override
  Future<AudioSource> audioSource(
    Track track, {
    AudioQuality quality = AudioQuality.high,
  }) async {
    requireTrack(track);
    final id = _id(track.id);
    final right = obj(
      (await _api.call(
        '/api/play/music/v2/checkRight',
        query: {'musicId': id, 'freeSign': ''},
        body: {'musicId': int.parse(id), 'freeSign': ''},
        signed: true,
      ))['data'],
    );
    final status = integer(right['status']);
    if (status == 3) {
      final audition = obj(right['audition']);
      return AudioSource(
        url: _audioUrl(audition['https'] ?? audition['url']),
        extension: 'mp3',
        quality: AudioQuality.standard,
        preview: true,
      );
    }
    if (status == null || status == 7) {
      throw MusicSdkException(
        _api.signedIn ? 'unavailable' : 'signedOut',
        'Bodian did not grant playback rights',
      );
    }
    final (format, bitrate, actual) = switch (quality) {
      AudioQuality.standard => ('mp3', '128kmp3', AudioQuality.standard),
      AudioQuality.high => ('mp3', '320kmp3', AudioQuality.high),
      _ => ('flac', '2000kflac', AudioQuality.lossless),
    };
    final query = {
      'devId': _api.deviceId,
      'musicId': id,
      'format': format,
      'br': bitrate,
      'freeSign': '',
    };
    final data = obj(
      (await _api.call(
        '/api/play/music/v2/audioUrl',
        query: query,
        body: {...query, 'musicId': int.parse(id)},
        signed: true,
      ))['data'],
    );
    return AudioSource(
      url: _audioUrl(data['audioHttpsUrl'] ?? data['audioUrl']),
      extension: format,
      quality: actual,
    );
  }

  @override
  Future<Lyrics?> lyrics(String songId) async {
    final data = await _api.call(
      '/mobi.s',
      lyric: true,
      query: bodianLyricsQuery(_id(songId)),
    );
    final value = str(at(data, '/data/content'));
    if (value == null) return null;
    final lyrics = BodianLyricsText.fromBase64(value);
    final timed = lyrics.timed();
    return (timed == null ? null : parseLyrics(timed)) ??
        parseLyrics(lyrics.lrc);
  }
}

Uri _audioUrl(Object? value) {
  final url = Uri.tryParse(str(value) ?? '');
  if (url == null ||
      !url.hasAuthority ||
      !{'http', 'https'}.contains(url.scheme)) {
    throw const MusicSdkException(
      'unavailable',
      'Bodian did not provide a valid audio URL',
    );
  }
  return url;
}

bool _validId(String id) => RegExp(r'^[1-9]\d*$').hasMatch(id);

String _id(String id) {
  if (!_validId(id))
    throw const MusicSdkException('invalidArgument', 'Invalid Bodian media ID');
  return id;
}

String? _secure(Object? value) {
  final url = str(value);
  if (url == null) return null;
  final uri = Uri.tryParse(url);
  return uri != null && uri.scheme == 'http' && uri.host.endsWith('.kuwo.cn')
      ? uri.replace(scheme: 'https').toString()
      : url;
}
