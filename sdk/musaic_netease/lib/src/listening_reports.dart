// NetEase scrobble/v1 payloads follow Folia and the MIT-licensed
// api-enhanced/module/scrobble_v1.js. See ../../LICENSE-NCBL and ../../NOTICE-NCBL.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:musaic_sdk/musaic_sdk.dart';
import 'package:musaic_sdk/provider_support.dart';

import 'eapi.dart';
import 'ncbl.dart';

const _version = '3.1.35';
const _build = '205293';
const _reportTimeout = Duration(seconds: 15);
final _reportUrl = Uri.https(
  'clientlog3.music.163.com',
  '/api/clientlog/encrypt/upload',
  {'multiupload': 'true'},
);
final _gateBySdk = Expando<_ReportGate>();

final class NeteaseListeningReports {
  NeteaseListeningReports(this._client);

  final NeteaseEapi _client;

  bool get ready => _client.musicU?.isNotEmpty ?? false;

  bool canReport(Track track) =>
      track.provider == 'netease' &&
      RegExp(r'^[0-9]+$').hasMatch(track.id) &&
      (int.tryParse(track.id) ?? 0) > 0;

  Future<void> send(
    Track track, {
    required double playedSeconds,
    required double totalSeconds,
    required AudioQuality quality,
  }) async {
    final ticket = _client.musicU;
    if (ticket == null || ticket.isEmpty) {
      throw const MusicSdkException(
        'signedOut',
        'Sign into NetEase to report playback',
      );
    }
    if (!canReport(track) || !playedSeconds.isFinite || playedSeconds < 30) {
      throw const MusicSdkException(
        'invalidArgument',
        'NetEase reports require an eligible track and at least 30 seconds of listening',
      );
    }
    final total = totalSeconds.isFinite && totalSeconds > 0
        ? totalSeconds
        : playedSeconds;
    final earned = min(playedSeconds, total);
    if (earned < 30) {
      throw const MusicSdkException(
        'invalidArgument',
        'NetEase reports require at least 30 seconds of listening',
      );
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final metadata = _metadata(ticket, now);
    final invalidCookie = RegExp(r'[\x00-\x20\x7f;]');
    if (metadata.values.any(invalidCookie.hasMatch)) {
      throw const MusicSdkException(
        'session',
        'NetEase reporting session is invalid',
      );
    }
    final cookies = metadata.entries
        .map((entry) => '${entry.key}=${entry.value}')
        .join('; ');
    final gate = _gateBySdk[_client.sdk] ??= _ReportGate();
    gate.begin();

    final abort = Completer<void>();
    final clock = Stopwatch()..start();
    try {
      final encodedMetadata = utf8.encode(jsonEncode(metadata));
      final random = Random.secure();
      for (final playing in [true, false]) {
        if (_client.musicU != ticket) {
          throw const MusicSdkException(
            'signedOut',
            'NetEase session changed while reporting',
          );
        }
        final record = _record(track.id, quality, total, earned, now, playing);
        final action = playing ? '_plv' : '_pld';
        final log = utf8.encode(
          '${now ~/ 1000}\u0001$action\u0001${jsonEncode(record)}',
        );
        final payload = encodeNcbl(encodedMetadata, log, random);
        final remaining = _reportTimeout - clock.elapsed;
        if (remaining <= Duration.zero) throw _timedOut();
        await _upload(
          payload,
          cookies,
          abort.future,
        ).timeout(remaining, onTimeout: () => throw _timedOut());
      }
    } finally {
      abort.complete();
      gate.finish();
    }
  }

  Map<String, String> _metadata(String ticket, int now) {
    return {
      'JSESSIONID-WYYY': '',
      'MUSIC_U': ticket,
      'NMTID': '',
      'WEVNSM': '1.0.0',
      'WNMCID': '${randomHex(3)}.$now.01.0',
      '__csrf': _client.csrf ?? '',
      '_iuqxldmzr_': '33',
      '_ntes_nnid': ',',
      '_ntes_nuid': '',
      'appver': '$_version.$_build',
      'channel': 'netease',
      'clientSign': '',
      'deviceId': _client.deviceId,
      'mode': '',
      'ntes_kaola_ad': '1',
      'os': 'pc',
      'osver': 'Microsoft-Windows-10-Professional-build-19045-64bit',
    };
  }

  Future<void> _upload(
    Uint8List payload,
    String cookies,
    Future<void> abort,
  ) async {
    final boundary = randomHex(16);
    final file = 'op_${pid}_0_${int.parse(randomHex(4), radix: 16)}';
    final body = BytesBuilder(copy: false)
      ..add(
        ascii.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="file"; filename="$file"\r\n'
          'Content-Type: multipart/form-data\r\n\r\n',
        ),
      )
      ..add(payload)
      ..add(ascii.encode('\r\n--$boundary--\r\n'));
    final request = http.AbortableRequest('POST', _reportUrl, abortTrigger: abort)
      ..followRedirects = false
      ..headers.addAll({
        'content-type': 'multipart/form-data; boundary=$boundary',
        'cookie': cookies,
        'referer': 'https://music.163.com/di',
        'user-agent':
            'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Safari/537.36 Chrome/91.0.4472.164 NeteaseMusicDesktop/$_version',
        'accept-language': 'zh-CN,zh;q=0.8',
      })
      ..bodyBytes = body.takeBytes();
    final response = await _client.sdk.request(
      (client) => client.send(request).then(http.Response.fromStream),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicSdkException(
        'http',
        'NetEase report returned HTTP ${response.statusCode}',
      );
    }
    final JsonObject reply;
    try {
      reply = obj(jsonDecode(utf8.decode(response.bodyBytes)));
    } on FormatException {
      throw const MusicSdkException(
        'response',
        'Invalid NetEase reporting response',
      );
    }
    if (integer(reply['code']) != 200 ||
        !arr(at(reply, '/data/successfiles')).contains(file)) {
      throw const MusicSdkException(
        'response',
        'NetEase did not acknowledge the listening report',
      );
    }
  }
}

JsonObject _record(
  String id,
  AudioQuality quality,
  double total,
  double earned,
  int now,
  bool playing,
) {
  final (level, bitrate) = switch (quality) {
    AudioQuality.standard => ('standard', 128),
    AudioQuality.lossless => ('lossless', 999),
    AudioQuality.hires => ('hires', 1999),
    _ => ('exhigh', 320),
  };
  return {
    'mode': 'circulation',
    'download': 0,
    'alg': '',
    'status': 'front',
    'id': id,
    'bitrate': bitrate,
    'type': 'song',
    'is_listentogether': 0,
    'source': 'list',
    'is_heart': 0,
    'resource_ratio': '',
    'resource_time': total.round(),
    'musiceffect_id': playing ? '' : '1001',
    'app_mode': playing ? 2 : 1,
    'bitrate_level': level,
    'vipType': '',
    'fee': playing ? 1 : 8,
    'file': 4,
    'rightSource': 0,
    'sourceId': id,
    'sourcetype': 'track',
    'libra_abt': '',
    'channel': 'netease',
    'curStartChannel': '',
    if (playing) ...{
      '_addrefer':
          '[F:63][$now#933#$_version#$_build#c9156c3][e][2][23]'
          '[cell_pc_songlist_song:2|page_pc_songlist_songflow|page_mine_like_music][$id:song:x:x|:::|$id:list::]',
      '_multirefers': [
        '[F:26][s][18][_ai]',
        '[F:26][s][12][_ai]',
        '[F:63][$now#933#$_version#$_build#c9156c3][e][2][8]'
            '[cell_pc_main_tab_entrance:6|page_pc_main_tab][我喜欢的音乐:spm::|:::]',
        '[F:26][s][5][_ai]',
        '[F:26][s][0][_ai]',
      ],
    } else ...{
      '_addrefer':
          '[F:63][$now#616#$_version#$_build#c9156c3][e][2][92]'
          '[btn_pc_cover_play|cell_pc_songlist_song:6|page_pc_songlist_songflow][:::|$id:song:x:x|:::|$id:list::]',
      '_multirefers': [
        '[F:26][s][87][_ai]',
        '[F:26][s][81][_ai]',
        '[F:26][s][75][_ai]',
        '[F:26][s][69][_ai]',
        '[F:26][s][63][_ai]',
      ],
      'time': earned.round(),
      'realtime': earned.round(),
      'lyriceffect': 'default',
      'displayMode': 'classic',
      'end': 'interrupt',
    },
  };
}

MusicSdkException _timedOut() =>
    const MusicSdkException('timeout', 'NetEase listening report timed out');

final class _ReportGate {
  final _clock = Stopwatch()..start();
  final _recent = Queue<Duration>();
  bool _inFlight = false;

  void begin() {
    final now = _clock.elapsed;
    while (_recent.isNotEmpty &&
        now - _recent.first >= const Duration(hours: 1)) {
      _recent.removeFirst();
    }
    if (_inFlight ||
        _recent.length >= 60 ||
        (_recent.isNotEmpty &&
            now - _recent.last < const Duration(seconds: 5))) {
      throw const MusicSdkException(
        'reportThrottled',
        'NetEase playback reporting is rate-limited',
      );
    }
    _recent.addLast(now);
    _inFlight = true;
  }

  void finish() {
    _inFlight = false;
  }
}
