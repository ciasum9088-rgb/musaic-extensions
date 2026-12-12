import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musaic_netease_extension/netease_catalog.dart';
import 'package:musaic_public_catalog/fixture.dart';
import 'package:pointycastle/export.dart';

const _song = {
  'id': 41,
  'name': '晴天',
  'ar': [_artist],
  'al': _album,
  'dt': 269000,
};
const _artist = {'id': 71, 'name': '周杰伦', 'albumSize': 1};
const _album = {'id': 81, 'name': '叶惠美'};
const _audio = 'https://media.example.org/audio.mp3';
const _preview = 'https://media.example.org/preview.mp3';

Future<void> main() => verifyCatalogFixture(
  spec: catalog,
  create: createRelay,
  upstream: MockClient(_upstream),
  trackId: '41',
  otherTrackId: '42',
  artistId: '71',
  albumId: '81',
  expectedTitle: '晴天',
  audioUrl: _audio,
  previewUrl: _preview,
);

Future<http.Response> _upstream(http.Request request) async {
  if (request.method != 'POST' ||
      request.url.host != 'interface.music.163.com' ||
      !(request.headers['cookie']?.contains('deviceId=') ?? false)) {
    throw StateError('NetEase EAPI request metadata missing');
  }
  final params = _decryptParams(request.bodyFields['params']!);
  final Map<String, Object?> data;
  switch (request.url.path) {
    case '/eapi/cloudsearch/pc':
      if (params['s'] != '周 杰伦') throw StateError('Corrupted search text');
      if (params['type'] == 100) {
        data = {
          'result': {
            'artists': [_artist],
            'artistCount': 1,
          },
        };
      } else {
        data = {
          'result': {
            'songs': [
              params['offset'] == 0 ? _song : {..._song, 'id': 42},
            ],
            'songCount': 2,
          },
        };
      }
    case '/eapi/v3/song/detail':
      final query = jsonDecode(params['c'] as String) as List;
      data = {
        'songs': [if (query.single['id'] == 41) _song],
      };
    case '/eapi/artist/albums/71':
      data = {
        'artist': _artist,
        'hotAlbums': [_album],
        'more': false,
      };
    case '/eapi/v1/album/81':
      data = {
        'album': _album,
        'songs': [_song],
      };
    case '/eapi/song/lyric/v1':
      data = {
        'lrc': {'lyric': '[00:01.250]副歌'},
      };
    case '/eapi/song/enhance/player/url/v1':
      final preview = params['ids'] == '[42]';
      data = {
        'data': [
          {
            'url': preview ? _preview : _audio,
            'type': 'mp3',
            if (preview) 'freeTrialInfo': {'end': 30},
          },
        ],
      };
    default:
      throw StateError('Unexpected NetEase endpoint ${request.url.path}');
  }
  return http.Response(
    jsonEncode({'code': 200, ...data}),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Map<String, Object?> _decryptParams(String hex) {
  final input = Uint8List.fromList([
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);
  final output = Uint8List(input.length);
  final cipher = ECBBlockCipher(AESEngine())
    ..init(
      false,
      KeyParameter(Uint8List.fromList(ascii.encode('e82ckenh8dichen8'))),
    );
  for (var i = 0; i < input.length; i += cipher.blockSize) {
    cipher.processBlock(input, i, output, i);
  }
  final fields = utf8
      .decode(output.take(output.length - output.last).toList())
      .split('-36cd479b6b5-');
  return jsonDecode(fields[1]) as Map<String, Object?>;
}
