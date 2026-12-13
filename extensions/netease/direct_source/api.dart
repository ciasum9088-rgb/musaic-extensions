import 'dart:convert';

import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';
import 'package:musaic_public_catalog/direct.dart';

// Guest catalog only. The web endpoints accept form data without a device session.
class CatalogApi {
  CatalogApi(this.context);
  final ExtensionContext context;

  Future<Map> _post(
    String path, [
    Map<String, String> params = const {},
  ]) async {
    final data = decodeCatalog(
      await context.request(
        'POST',
        'https://music.163.com/api/$path',
        headers: {
          'content-type': 'application/x-www-form-urlencoded',
          'referer': 'https://music.163.com/',
        },
        body: Uri(queryParameters: params).query,
      ),
    );
    if (data['code'] != 200) throw StateError('NetEase error ${data['code']}');
    return data;
  }

  String? _art(Object? value) {
    final url = cover(value);
    if (url == null) return null;
    final uri = Uri.parse(url);
    return !uri.hasQuery && uri.host.endsWith('.music.126.net')
        ? '$url?param=480y480'
        : url;
  }

  Map _track(Map row) {
    final album = recordOf(row['al'] ?? row['album']);
    return {
      'id': field(row, ['id']),
      'title': field(row, ['name']),
      'artist': credits(row['ar'] ?? row['artists']),
      'durationMs': number(row['dt'] ?? row['duration']),
      'artworkUrl': _art(album['picUrl']),
      'albumTitle': field(album, ['name']),
      'artists': [
        for (final singer in rowsOf(row['ar'] ?? row['artists']))
          _entry(recordOf(singer)),
      ],
      'albumId': number(album['id']) > 0 ? '${album['id']}' : null,
    };
  }

  Map _entry(Map row) => {
    'id': field(row, ['id']),
    'title': field(row, ['name']),
    'artworkUrl': _art(row['picUrl'] ?? row['img1v1Url']),
    'artist': credits(row['artists']),
  };

  Future<List<Map>> home() async {
    final data = await _post('personalized/newsong', {'limit': '40'});
    return [
      for (final item in rowsOf(data['result']))
        _track(recordOf(recordOf(item)['song'])),
    ];
  }

  Future<Map?> read(
    String path, [
    Map<String, String> options = const {},
  ]) async {
    final req = CatalogRequest(path, options);
    final size = req.limit.clamp(1, 100);
    final id = req.id;
    final page = <String, String>{
      'limit': '$size',
      'offset': '${req.offset}',
      'total': 'true',
    };
    if (req.search) {
      final songs = req.kind == 'tracks';
      final response = await _post('cloudsearch/pc', {
        ...page,
        's': req.text,
        'type': songs ? '1' : '100',
      });
      final result = recordOf(response['result']);
      if (songs)
        return req.page(
          rowsOf(result['songs']),
          _track,
          size,
          total: result['songCount'],
        );
      return req.page(
        rowsOf(result['artists']),
        _entry,
        size,
        total: result['artistCount'],
      );
    }
    if (req.parent == 'tracks') {
      final data = await _post('v3/song/detail', {
        'c': jsonEncode([
          {'id': int.parse(id)},
        ]),
      });
      final songs = rowsOf(data['songs']);
      return songs.isEmpty ? null : _track(recordOf(songs.first));
    }
    if (req.parent == 'albums') {
      final data = await _post('v1/album/$id');
      if (req.exact) return _entry(recordOf(data['album']));
      final rows = rowsOf(data['songs']);
      return req.page(
        rows.skip(req.offset).take(size).toList(),
        _track,
        size,
        total: rows.length,
      );
    }
    if (req.exact) {
      final data = await _post('v1/artist/$id');
      return _entry(recordOf(data['artist']));
    }
    if (req.kind == 'tracks') {
      final data = await _post('v1/artist/songs', {
        ...page,
        'id': id,
        'order': 'hot',
      });
      return req.page(
        rowsOf(data['songs']),
        _track,
        size,
        total: data['total'],
        more: data['more'],
      );
    }
    final data = await _post('artist/albums/$id', page);
    return req.page(
      rowsOf(data['hotAlbums']),
      _entry,
      size,
      total: recordOf(data['artist'])['albumSize'],
      more: data['more'],
    );
  }

  Future<LyricsPayload?> lyrics(String id) async {
    final data = await _post('song/lyric/v1', {
      'id': id,
      'cp': 'false',
      'tv': '0',
      'lv': '0',
      'rv': '0',
      'kv': '0',
      'yv': '0',
      'ytv': '0',
      'yrv': '0',
    });
    if (data['pureMusic'] == true) return null;
    for (final format in ['yrc', 'lrc']) {
      final text = field(recordOf(data[format]), ['lyric']);
      if (text.isNotEmpty) return LyricsPayload.raw(format, text);
    }
    return null;
  }
}
