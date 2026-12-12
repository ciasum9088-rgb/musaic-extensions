import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musaic_kugou/musaic_kugou.dart';
import 'package:musaic_kugou_extension/kugou_catalog.dart';
import 'package:musaic_public_catalog/catalog.dart';
import 'package:musaic_public_catalog/fixture.dart';

const _hash = '0123456789ABCDEF0123456789ABCDEF';
const _otherHash = '1123456789ABCDEF0123456789ABCDEF';
const _artist = {'author_id': 71, 'author_name': '周杰伦'};
const _album = {'album_id': 81, 'album_name': '叶惠美'};
const _song = {
  'FileHash': _hash,
  'SongName': '晴天',
  'AlbumID': 81,
  'MixSongID': 41,
  'Singers': [_artist],
  'Duration': 269,
  'audio_info': {'hash': _hash},
};
const _audio = 'https://media.example.org/audio.mp3';

Future<void> main() => verifyCatalogFixture(
  spec: catalog,
  create: _fixtureRelay,
  upstream: MockClient(_upstream),
  trackId: '$_hash-81-41',
  otherTrackId: '$_otherHash-81-42',
  artistId: '71',
  albumId: '81',
  expectedTitle: '晴天',
  audioUrl: _audio,
);

CatalogRelay _fixtureRelay(MusicSdk sdk) {
  // A test-only session lets the mock provide a registered gateway identity.
  // The real registration response is encrypted using a one-time RSA exchange.
  final source = KugouSdk(sdk)
    ..importSession({
      'guid': '0123456789abcdef0123456789abcdef',
      'token': 'fixture',
      'userid': '1',
      'dfid': 'fixture',
    });
  return CatalogRelay(
    catalog,
    source,
    track: source.trackDetails,
    albumTracks: source.albumTracks,
  );
}

Future<http.Response> _upstream(http.Request request) async {
  final query = request.url.queryParameters;
  final Map<String, Object?> data;
  switch (request.url.path) {
    case '/v3/search/song':
      if (query['keyword'] != '周 杰伦' || query['signature']?.length != 32) {
        throw StateError('KuGou gateway search metadata missing');
      }
      data = {
        'data': {
          'lists': [
            query['page'] == '1'
                ? _song
                : {..._song, 'FileHash': _otherHash, 'MixSongID': 42},
          ],
          'total': 2,
        },
      };
    case '/kmr/v2/audio':
      final body = jsonDecode(request.body);
      if (body['data'].single['entity_id'] != 41)
        throw StateError('Expected the exact album-audio ID');
      data = {
        'data': [_song],
      };
    case '/v1/search/author':
      data = {
        'data': {
          'lists': [_artist],
          'total': 1,
        },
      };
    case '/kmr/v1/author/albums':
      data = {
        'data': {
          'lists': [_album],
          'total': 1,
        },
      };
    case '/v1/album_audio/lite':
      data = {
        'data': {
          'lists': [_song],
          'total': 1,
        },
      };
    case '/v1/search':
      data = {
        'status': 200,
        'errcode': 200,
        'candidates': [
          {'id': 102, 'accesskey': 'fixture'},
        ],
      };
    case '/download':
      data = {
        'status': 200,
        'error_code': 0,
        'contenttype': 0,
        'content': _krc('[1250,1000]<0,1000,0>副歌'),
      };
    case '/v5/url':
      if (query['IsFreePart'] != '0')
        throw StateError('Expected a full resource request');
      final url = query['hash'] == _hash.toLowerCase()
          ? _audio
          : 'https://unapproved.example.org/clip.mp3';
      data = {
        'data': {'play_url': url},
      };
    default:
      throw StateError('Unexpected KuGou endpoint ${request.url.path}');
  }
  return http.Response(
    jsonEncode({'status': 1, 'error_code': 0, ...data}),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

String _krc(String text) {
  const mask = [
    64,
    71,
    97,
    119,
    94,
    50,
    116,
    71,
    81,
    54,
    49,
    45,
    206,
    210,
    110,
    105,
  ];
  final compressed = zlib.encode(utf8.encode(text));
  return base64Encode([
    ...ascii.encode('krc1'),
    for (var i = 0; i < compressed.length; i++)
      compressed[i] ^ mask[i % mask.length],
  ]);
}
