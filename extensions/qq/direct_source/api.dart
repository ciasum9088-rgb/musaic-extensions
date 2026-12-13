import 'dart:convert';
import 'dart:math';

import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';
import 'package:musaic_public_catalog/direct.dart';
import 'package:musaic_public_catalog/lyric_inflate.dart';
import 'qrc.dart';

// Guest Musicu requests and catalog shapes adapted from musaic_qq (AGPL-3.0).
class CatalogApi {
  CatalogApi(this.context);
  final ExtensionContext context;

  Future<Map> _call(
    String module,
    String method,
    Map params, {
    bool lite = false,
    String slot = 'req_0',
  }) async {
    final comm = lite
        ? {
            'ct': 11,
            'cv': '1003006',
            'v': '1003006',
            'tmeAppID': 'qqmusiclight',
            'nettype': 'NETWORK_WIFI',
            'udid': '0',
            'uid': '0',
          }
        : {'ct': 24, 'cv': 0};
    final reply = decodeCatalog(
      await context.request(
        'POST',
        'https://u.y.qq.com/cgi-bin/musicu.fcg',
        headers: {
          'content-type': 'application/json',
          'user-agent': 'okhttp/3.14.9',
        },
        body: jsonEncode({
          'comm': comm,
          slot: {'module': module, 'method': method, 'param': params},
        }),
      ),
    );
    final response = recordOf(reply[slot]);
    if (reply['code'] != 0 || response['code'] != 0) {
      throw StateError('QQ Music error ${reply['code']}/${response['code']}');
    }
    return recordOf(response['data']);
  }

  String? _art(String album) => album.isEmpty
      ? null
      : 'https://y.gtimg.cn/music/photo_new/T002R500x500M000$album.jpg';

  Map _track(Map row) {
    for (final key in ['songInfo', 'track', 'data', 'musicData']) {
      final child = recordOf(row[key]);
      if (field(child, ['mid', 'songmid', 'songMid']).isNotEmpty) {
        row = child;
        break;
      }
    }
    final mid = field(row, ['mid', 'songmid', 'songMid']);
    if (mid.isEmpty) return {};
    final numeric = field(row, ['id', 'songid', 'songId']);
    var media = field(recordOf(row['file']), ['media_mid', 'mediaMid']);
    if (media.isEmpty)
      media = field(row, ['strMediaMid', 'mediaMid', 'media_mid']);
    final album = recordOf(row['album']);
    var albumId = field(album, ['mid', 'albummid', 'albumMid']);
    if (albumId.isEmpty) albumId = field(row, ['albummid', 'albumMid']);
    return {
      'id': '$mid-$numeric-$media',
      'title': field(row, ['title', 'name', 'songname']),
      'artist': credits(row['singer'] ?? row['singers'] ?? row['artists']),
      'durationMs': number(row['interval'] ?? row['duration']) * 1000,
      'artworkUrl': _art(albumId) ?? cover(album['coverUrl']),
      'albumId': albumId.isEmpty ? null : albumId,
      'albumTitle': field(album, ['title', 'name', 'albumName']),
    };
  }

  Map _artist(Map row) {
    final mid = field(row, ['mid', 'singermid', 'singerMid', 'singerMID']);
    return {
      'id': mid,
      'title': field(row, ['name', 'singername', 'singerName']),
      'artworkUrl':
          cover(row['singerPic'] ?? row['picUrl']) ??
          'https://y.gtimg.cn/music/photo_new/T001R800x800M000$mid.jpg',
    };
  }

  Map _album(Map row) {
    final id = field(row, [
      'albumMid',
      'albummid',
      'album_mid',
      'albumMID',
      'mid',
    ]);
    return {
      'id': id,
      'title': field(row, [
        'album_name',
        'albumName',
        'albumname',
        'name',
        'title',
      ]),
      'artist': field(row, ['singername', 'singerName']),
      'artworkUrl': _art(id),
    };
  }

  Future<List<Map>> home() async {
    final data = await _call('newsong.NewSongServer', 'get_new_song_info', {
      'type': 5,
    });
    final songs = <Map>[];
    for (final raw in rowsOf(data['songlist'])) {
      final row = recordOf(raw);
      songs.add({
        ..._track(row),
        'artists': [
          for (final singer in rowsOf(row['singer'])) _artist(recordOf(singer)),
        ],
      });
    }
    return songs;
  }

  Future<Map> _search(CatalogRequest req) async {
    final size = req.limit.clamp(1, 20);
    final tracks = req.kind == 'tracks';
    final searchId =
        '${DateTime.now().millisecondsSinceEpoch}${10000 + Random().nextInt(90000)}';
    final data =
        await _call('music.search.SearchCgiService', 'DoSearchForQQMusicLite', {
          'search_id': searchId,
          'remoteplace': 'search.android.keyboard',
          'query': req.text,
          'search_type': tracks ? 7 : 1,
          'num_per_page': size,
          'page_num': req.offset ~/ size + 1,
          'highlight': 0,
          'nqc_flag': 0,
          'page_id': 1,
          'grp': 1,
        }, lite: true);
    final body = recordOf(data['body']);
    final meta = recordOf(data['meta']);
    final total = meta['sum'] ?? meta['estimate_sum'];
    if (tracks)
      return req.page(
        rowsOf(body['item_song']),
        _track,
        size,
        more: data['more'],
        total: total,
      );
    return req.page(rowsOf(body['singer']), _artist, size, total: total);
  }

  Future<Map?> _detail(String id) async {
    final parts = id.split('-');
    final data = await _call(
      'music.pf_song_detail_svr',
      'get_song_detail_yqq',
      {'song_type': 0, 'song_mid': parts.first},
    );
    final row = _track(recordOf(data['track_info']));
    final actual = field(row, ['id']).split('-');
    if (actual.length != 3 ||
        actual.first != parts.first ||
        (parts[1].isNotEmpty && parts[1] != actual[1]) ||
        (parts[2].isNotEmpty && actual[2].isNotEmpty && parts[2] != actual[2]))
      return null;
    row['numeric'] = actual[1];
    row['id'] = id;
    return row;
  }

  Future<Map?> read(
    String path, [
    Map<String, String> options = const {},
  ]) async {
    final req = CatalogRequest(path, options);
    if (req.search) return _search(req);
    final id = req.id;
    if (req.parent == 'tracks') return _detail(id);
    final size = req.limit.clamp(1, 100);
    if (req.parent == 'albums') {
      final url = Uri.https(
        'c.y.qq.com',
        '/v8/fcg-bin/fcg_v8_album_info_cp.fcg',
        {'albummid': id, 'format': 'json', 'outCharset': 'utf-8'},
      );
      final reply = decodeCatalog(
        await context.request(
          'GET',
          url.toString(),
          headers: {'referer': 'https://c.y.qq.com/'},
        ),
      );
      if (reply['code'] != 0)
        throw StateError('QQ album error ${reply['code']}');
      final album = recordOf(reply['data']);
      if (req.exact) return _album({...album, 'albummid': id});
      final rows = rowsOf(album['list']);
      return req.page(
        rows.skip(req.offset).take(size).toList(),
        _track,
        size,
        total: rows.length,
      );
    }
    if (req.kind == 'albums') {
      final result = await _call(
        'music.musichallAlbum.AlbumListServer',
        'GetAlbumList',
        {'sort': 5, 'singermid': id, 'begin': req.offset, 'num': size},
      );
      return req.page(
        rowsOf(result['albumList']),
        _album,
        size,
        total: result['total'],
      );
    }
    final data = await _call(
      'music.web_singer_info_svr',
      'get_singer_detail_info',
      {'sort': 5, 'singermid': id, 'sin': req.offset, 'num': size},
    );
    if (req.exact) return _artist(recordOf(data['singer_info']));
    return req.page(
      rowsOf(data['songlist']),
      _track,
      size,
      total: data['total_song'],
    );
  }

  Future<LyricsPayload?> lyrics(String id) async {
    var numeric = id.split('-')[1];
    if (numeric.isEmpty)
      numeric = field(recordOf(await _detail(id)), ['numeric']);
    if (number(numeric) <= 0) return null;
    for (final timed in [true, false]) {
      final data = await _call(
        'music.musichallSong.PlayLyricInfo',
        'GetPlayLyricInfo',
        {
          'crypt': 0,
          'ct': 19,
          'cv': 2111,
          'lrc_t': 0,
          'qrc': timed ? 1 : 0,
          'qrc_t': 0,
          'roma': 1,
          'roma_t': 0,
          'songID': int.parse(numeric),
          'trans': 1,
          'trans_t': 0,
          'type': 0,
        },
        lite: true,
        slot: 'request',
      );
      final raw = field(data, ['lyric']);
      if (raw.isEmpty) continue;
      if (!timed)
        return LyricsPayload.raw('lrc', utf8.decode(base64Decode(raw)));
      if (raw.length > 65536 ||
          raw.length % 16 != 0 ||
          !RegExp(r'^[0-9A-Fa-f]+$').hasMatch(raw))
        continue;
      try {
        final text = utf8.decode(inflateLyrics(decodeQrcBlocks(raw)));
        if (RegExp(r'\[\d+,\d+\]').hasMatch(text))
          return LyricsPayload.raw('qrc', preserveQrcLines(text));
      } on FormatException {
        // A damaged or unsupported QRC can still have a plain LRC version.
      }
    }
    return null;
  }
}
