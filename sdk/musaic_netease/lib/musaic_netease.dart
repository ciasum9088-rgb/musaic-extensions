import 'dart:convert';

import 'package:musaic_sdk/musaic_sdk.dart';
import 'package:musaic_sdk/provider_support.dart';

import 'src/eapi.dart';
import 'src/listening_reports.dart';

export 'package:musaic_sdk/musaic_sdk.dart';

part 'src/catalog.dart';
part 'src/library.dart';

final class NeteaseSdk extends MusicProvider
    with _NeteaseCatalog, _NeteaseLibrary {
  NeteaseSdk(MusicSdk sdk)
    : _api = NeteaseEapi(sdk),
      super(sdk, id: 'netease', displayName: '网易云音乐');

  @override
  final NeteaseEapi _api;
  late final _listeningReports = NeteaseListeningReports(_api);

  @override
  Future<bool> playbackReportingReady() async => _listeningReports.ready;

  @override
  Future<bool> canReportPlayback(Track track) async =>
      _listeningReports.canReport(track);

  /// Reports actual time played after playback reaches the eligibility threshold.
  @override
  Future<void> reportPlayback(
    Track track, {
    required double playedSeconds,
    required double totalSeconds,
    AudioQuality quality = AudioQuality.high,
  }) => _listeningReports.send(
    track,
    playedSeconds: playedSeconds,
    totalSeconds: totalSeconds,
    quality: quality,
  );

  String? _loginKey;
  int _loginGeneration = 0;
  Future<LoginResult>? _poll;

  @override
  Future<ProviderCapabilities> capabilities() async =>
      const ProviderCapabilities(
        artistSearch: true,
        artists: true,
        albums: true,
        dailySongs: true,
        likes: true,
        playlistTrackMutations: true,
        audioQualities: [
          AudioQuality.standard,
          AudioQuality.high,
          AudioQuality.lossless,
          AudioQuality.hires,
        ],
      );

  @override
  Future<List<LoginMethod>> loginMethods() async => const [
    LoginMethod(id: 'qr', labelKey: 'login.qr'),
  ];

  @override
  Future<LoginChallenge> beginLogin({String method = ''}) async {
    if (method.isNotEmpty && method != 'qr') {
      throw const MusicSdkException(
        'unsupported',
        'Unsupported NetEase sign-in method',
      );
    }
    final generation = ++_loginGeneration;
    _loginKey = null;
    _poll = null;
    final result = await _api.post('/api/login/qrcode/unikey', {'type': 3});
    if (generation != _loginGeneration)
      throw const MusicSdkException('cancelled', 'NetEase sign-in cancelled');
    final key = str(result['unikey']);
    if (key == null)
      throw const MusicSdkException(
        'response',
        'NetEase did not return a QR key',
      );
    _loginKey = key;
    final chain =
        'v1_${_api.deviceId}_web_login_${DateTime.now().millisecondsSinceEpoch}';
    return LoginChallenge(
      key: key,
      qrUrl: Uri.https('music.163.com', '/login', {
        'codekey': key,
        'chainId': chain,
      }),
    );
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
    final response = await _api.send('/api/login/qrcode/client/login', {
      'key': key,
      'type': 3,
    });
    if (generation != _loginGeneration)
      return const LoginResult(status: LoginStatus.expired);
    final code = NeteaseEapi.code(response.body);
    switch (code) {
      case 800:
        _loginKey = null;
        return LoginResult(status: LoginStatus.expired, code: code);
      case 801:
        return LoginResult(status: LoginStatus.waiting, code: code);
      case 802:
        return LoginResult(status: LoginStatus.scanned, code: code);
      case 803:
        String? cookie(String name) =>
            _cookie(response.cookies, name) ??
            _cookie(str(response.body['cookie']) ?? '', name);
        final ticket = cookie('MUSIC_U');
        if (ticket == null) {
          return LoginResult(
            status: LoginStatus.failed,
            code: code,
            message: 'NetEase did not return a session',
          );
        }
        _api.musicU = ticket;
        _api.csrf = cookie('__csrf');
        _loginKey = null;
        return LoginResult(status: LoginStatus.confirmed, code: code);
      default:
        return LoginResult(
          status: LoginStatus.failed,
          code: code,
          message: str(response.body['message']),
        );
    }
  }

  @override
  Future<void> cancelLogin() async {
    ++_loginGeneration;
    _loginKey = null;
    _poll = null;
  }

  @override
  JsonObject? exportSession() => _api.musicU == null
      ? null
      : {'device_id': _api.deviceId, 'music_u': _api.musicU, 'csrf': _api.csrf};

  @override
  void importSession(JsonObject session) {
    final device = str(session['device_id']);
    final ticket = str(session['music_u']);
    if (device == null || ticket == null)
      throw const FormatException('Invalid NetEase session');
    _api.deviceId = device;
    _api.musicU = ticket;
    _api.csrf = str(session['csrf']);
  }

  @override
  Future<Account?> account() async {
    if (_api.musicU == null) return null;
    final response = await _api.send('/api/nuser/account/get', const {});
    if (NeteaseEapi.code(response.body) == 301) return null;
    NeteaseEapi.check(response.body);
    final row = obj(response.body['profile']);
    if (row.isEmpty) return null;
    final userId = str(row['userId'] ?? at(response.body, '/account/id'));
    if (userId == null)
      throw const MusicSdkException('response', 'Missing NetEase account ID');
    return Account(
      id: userId,
      nickname: str(row['nickname']) ?? '',
      avatarUrl: _secure(row['avatarUrl']),
      vip: (integer(row['vipType']) ?? 0) > 0,
    );
  }

  @override
  Future<void> logout() async {
    await cancelLogin();
    try {
      if (_api.musicU != null) await _api.send('/api/logout', const {});
    } finally {
      _api.musicU = null;
      _api.csrf = null;
      await forgetSession();
    }
  }

  @override
  Future<AudioSource> audioSource(
    Track track, {
    AudioQuality quality = AudioQuality.high,
  }) async {
    _checkProvider(track.provider);
    final songId = _positiveId(track.id);
    final request = quality == AudioQuality.ultra ? AudioQuality.high : quality;
    final response = await _api.post('/api/song/enhance/player/url/v1', {
      'ids': '[$songId]',
      'level': request == AudioQuality.high ? 'exhigh' : request.name,
      'encodeType': 'flac',
    });
    final item = obj(arr(response['data']).firstOrNull);
    final url = Uri.tryParse(str(item['url']) ?? '');
    if (url == null ||
        !url.hasAuthority ||
        !{'http', 'https'}.contains(url.scheme)) {
      if (integer(item['code']) == -110 && integer(item['fee']) == 1) {
        throw const MusicSdkException(
          'subscriptionRequired',
          'NetEase requires a subscription for this recording',
        );
      }
      throw const MusicSdkException(
        'unavailable',
        'NetEase did not provide an audio URL',
      );
    }
    final actual = switch (str(item['level'])) {
      'standard' => AudioQuality.standard,
      'higher' || 'exhigh' => AudioQuality.high,
      'lossless' => AudioQuality.lossless,
      'hires' => AudioQuality.hires,
      _ => request,
    };
    return AudioSource(
      url: url,
      extension: str(item['type'])?.toLowerCase() ?? 'mp3',
      quality: actual,
      preview: item['freeTrialInfo'] != null,
    );
  }

  @override
  Future<Lyrics?> lyrics(String songId) async {
    final data = await _api.post('/api/song/lyric/v1', {
      'id': songId,
      'cp': false,
      'tv': 0,
      'lv': 0,
      'rv': 0,
      'kv': 0,
      'yv': 0,
      'ytv': 0,
      'yrv': 0,
    });
    if (data['pureMusic'] == true) return null;
    final yrc = str(at(data, '/yrc/lyric'));
    final lrc = str(at(data, '/lrc/lyric'));
    final translation = str(at(data, '/tlyric/lyric'));
    final roman = str(at(data, '/romalrc/lyric'));
    return (yrc == null
            ? null
            : parseLyrics(
                yrc,
                translation: translation,
                romanization: roman,
              )) ??
        parseLyrics(lrc ?? '', translation: translation, romanization: roman);
  }

  @override
  Future<List<ChorusRange>> chorusRanges(String songId) async {
    final data = await _api.post('/api/song/chorus', {
      'ids': jsonEncode([songId]),
    });
    return [
      for (final value in arr(data['chorus'] ?? data['data']))
        if ((integer(obj(value)['startTime']), integer(obj(value)['endTime']))
            case (final start?, final end?))
          if (end > start) ChorusRange(start: start / 1000, end: end / 1000),
    ];
  }
}

String? _cookie(String headers, String key) => str(
  RegExp(
    '(?:^|[;,]\\s*)${RegExp.escape(key)}=([^;,]*)',
  ).firstMatch(headers)?.group(1),
);
