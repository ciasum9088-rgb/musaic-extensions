import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musaic_public_catalog/fixture.dart';
import 'package:musaic_qq_extension/qq_catalog.dart';

import '../direct_source/qrc.dart';

const _artist = {'mid': 'Artist71', 'name': '周杰伦'};
const _album = {'mid': 'Album81', 'name': '测试专辑'};
const _firstTrack = 'Song01-101-Media01';
const _secondTrack = 'Song02-102-Media02';

// QRC encryption of the synthetic line [1250,500]副(1250,250)歌(1500,250).
const _qrc =
    'f5261df0e15252bb3aa68e8b2e76f4238a97fcfcbc50a9e07f2e5f18a4d49124542791c0135b8de8';

Map<String, Object?> _track(int number) => {
  'mid': 'Song0$number',
  'id': 100 + number,
  'title': '测试曲目 $number',
  'file': {'media_mid': 'Media0$number'},
  'singer': [_artist],
  'album': _album,
  'interval': 230,
};

Future<void> main() {
  const xml =
      '<Lyric LyricContent="[ti:A &amp; B]\r\n[0,5]A(0,5)\n[5,5]B(5,5)"/>';
  const expected =
      '<Lyric LyricContent="[ti:A &amp; B]&#10;[0,5]A(0,5)&#10;[5,5]B(5,5)"/>';
  if (preserveQrcLines(xml) != expected ||
      preserveQrcLines(expected) != expected ||
      preserveQrcLines('[0,5]A(0,5)') != '[0,5]A(0,5)') {
    throw StateError('QRC XML attribute normalization lost timestamps');
  }
  return verifyCatalogFixture(
    spec: catalog,
    create: createRelay,
    upstream: MockClient(_upstream),
    trackId: _firstTrack,
    otherTrackId: _secondTrack,
    artistId: 'Artist71',
    albumId: 'Album81',
    expectedTitle: '测试曲目 1',
  );
}

Future<http.Response> _upstream(http.Request request) async {
  if (request.url.host == 'c.y.qq.com') {
    _expect(
      request.method == 'GET' &&
          request.url.path == '/v8/fcg-bin/fcg_v8_album_info_cp.fcg',
      'Legacy album request',
    );
    _expect(request.url.queryParameters['albummid'] == 'Album81', 'Album MID');
    return _ok({
      'data': {
        ..._album,
        'list': [_track(1)],
      },
    });
  }
  _expect(
    request.method == 'POST' &&
        request.url.host == 'u.y.qq.com' &&
        request.url.path == '/cgi-bin/musicu.fcg',
    'Musicu request',
  );
  final root = jsonDecode(request.body) as Map;
  final slot = root.containsKey('request') ? 'request' : 'req_0';
  final message = root[slot] as Map;
  final params = message['param'] as Map;
  http.Response data(Map<String, Object?> value) => _ok({
    slot: {'code': 0, 'data': value},
  });
  switch (message['method']) {
    case 'DoSearchForQQMusicLite':
      _expect(
        request.headers['cookie'] == 'tmeLoginType=-1' &&
            params['query'] == '周 杰伦',
        'Anonymous search options',
      );
      if (params['search_type'] == 1)
        return data({
          'body': {
            'singer': [_artist],
          },
        });
      _expect(
        params['search_type'] == 7 && params['num_per_page'] == 1,
        'Track search size',
      );
      final page = params['page_num'] as int;
      return data({
        'body': {
          'item_song': [_track(page)],
        },
        'more': page == 1,
      });
    case 'get_song_detail_yqq':
      _expect(params['song_mid'] == 'Song01', 'Exact track MID');
      return data({'track_info': _track(1)});
    case 'GetAlbumList':
      _expect(params['singermid'] == 'Artist71', 'Album parent artist MID');
      return data({
        'albumList': [_album],
        'total': 1,
      });
    case 'GetPlayLyricInfo':
      _expect(
        slot == 'request' && params['songID'] == 101 && params['qrc'] == 1,
        'Timed QRC request',
      );
      return data({'lyric': _qrc});
    default:
      throw StateError('Unexpected Musicu fixture method');
  }
}

http.Response _ok(Map<String, Object?> content) => http.Response.bytes(
  utf8.encode(jsonEncode({'code': 0, ...content})),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void _expect(bool condition, String message) {
  if (!condition) throw StateError(message);
}
