import 'dart:convert';
import 'dart:math';

import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';
import 'package:musaic_public_catalog/direct.dart';
import 'package:musaic_public_catalog/lyric_inflate.dart';
import '../../bodian/lib/md5.dart';

// Guest gateway fields and catalog shapes adapted from musaic_kugou (AGPL-3.0).
const _salt = 'LnT6xpN3khm36zse0QzvmgTZ3waWdRSA';

class CatalogApi {
  CatalogApi(this.context);
  final ExtensionContext context;
  final String _mid =
      '${DateTime.now().millisecondsSinceEpoch}${Random().nextInt(100000)}';

  Map _check(NetworkResponse reply) {
    final result = decodeCatalog(reply);
    final code = number(result['error_code'] ?? result['errcode']);
    if (result['status'] == 0 || (code != 0 && code != 200))
      throw StateError('KuGou request failed ($code)');
    return result;
  }

  Future<Map> _get(String host, String path, Map<String, String> query) async {
    final url = Uri.https(host, path, query);
    return _check(await context.request('GET', url.toString()));
  }

  Future<Map> _gateway(
    String path,
    String tid, {
    Map? payload,
    Map<String, String> params = const {},
    bool artistTracks = false,
    bool daily = false,
  }) async {
    final time = '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final fields = <String, String>{
      'dfid': '-',
      'mid': _mid,
      'uuid': '-',
      'appid': '3116',
      'clientver': '11440',
      'clienttime': time,
      ...params,
    };
    if (artistTracks && payload != null) {
      payload['appid'] = '3116';
      payload['clientver'] = '11440';
      payload['mid'] = _mid;
      payload['clienttime'] = int.parse(time);
      payload['key'] = bodianMd5('3116${_salt}11440$time');
    }
    // Daily recommendations require an empty POST body, including in the signature.
    final body = daily
        ? ''
        : payload == null
        ? null
        : jsonEncode(payload);
    final keys = fields.keys.toList();
    keys.sort();
    final pairs = StringBuffer();
    for (final key in keys) {
      pairs.write('$key=${fields[key]}');
    }
    fields['signature'] = bodianMd5('$_salt$pairs${body ?? ''}$_salt');
    final host = artistTracks ? 'openapi.kugou.com' : 'gateway.kugou.com';
    final headers = <String, String>{
      'user-agent': 'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi',
      'dfid': '-',
      'clienttime': time,
      'mid': _mid,
      'kg-rc': '1',
      'kg-thash': '5d816a0',
      'kg-rec': '1',
      'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
      'x-router': daily
          ? 'everydayrec.service.kugou.com'
          : payload == null
          ? 'complexsearch.kugou.com'
          : 'openapi.kugou.com',
      if (tid.isNotEmpty) 'kg-tid': tid,
      if (body != null) 'content-type': 'application/json',
    };
    final url = Uri.https(host, path, fields);
    return _check(
      await context.request(
        body == null ? 'GET' : 'POST',
        url.toString(),
        headers: headers,
        body: body,
      ),
    );
  }

  String? _cover(Map row) {
    final art = field(row, [
      'sizable_cover',
      'sizable_avatar',
      'Image',
      'Avatar',
      'cover',
      'img',
      'image',
    ]);
    return cover(art.replaceAll('{size}', '480'));
  }

  Map _track(Map row) {
    final base = recordOf(row['base']);
    final audio = recordOf(row['audio_info']);
    final album = recordOf(row['album_info']);
    final hash = field(row, ['FileHash', 'hash', 'Hash']);
    final key = (hash.isNotEmpty ? hash : field(audio, ['hash', 'hash_128']))
        .toUpperCase();
    if (!RegExp(r'^[A-F0-9]{32}$').hasMatch(key)) return {};
    final albumId = number(
      row['AlbumID'] ??
          row['album_id'] ??
          base['album_id'] ??
          album['album_id'],
    );
    final audioId = field(row, ['MixSongID', 'album_audio_id']);
    final entity = audioId.isEmpty ? field(base, ['album_audio_id']) : audioId;
    final duration = number(
      row['time_length'] ??
          row['Duration'] ??
          row['timelength'] ??
          audio['duration'] ??
          audio['timelength'],
    );
    final title = field(row, [
      'SongName',
      'songname',
      'audio_name',
      'FileName',
    ]);
    final albumKey = albumId > 0 ? '$albumId' : '';
    return {
      'id': '$key-$albumKey-$entity',
      'title': title.isNotEmpty
          ? title
          : field(base, ['audio_name', 'songname']),
      'artist':
          credits(row['Singers'] ?? row['authors']) ??
          row['SingerName'] ??
          row['author_name'] ??
          base['author_name'],
      'durationMs': duration < 10000 ? duration * 1000 : duration,
      'artworkUrl':
          _cover(row) ??
          _cover(album) ??
          cover(
            field(recordOf(row['trans_param']), [
              'union_cover',
            ]).replaceAll('{size}', '480'),
          ),
      'albumId': albumId > 0 ? albumKey : null,
      'albumTitle': field(row, ['AlbumName', 'album_name']),
      'artists': [
        for (final singer in rowsOf(row['singerinfo'] ?? row['Singers']))
          _artist(recordOf(singer)),
      ],
    };
  }

  Map _artist(Map row) => {
    'id': field(row, [
      'AuthorId',
      'AuthorID',
      'author_id',
      'id',
      'SingerId',
      'SingerID',
    ]),
    'title': field(row, ['AuthorName', 'author_name', 'name', 'SingerName']),
    'artworkUrl': _cover(row),
  };
  Map _album(Map row) => {
    'id': field(row, ['album_id', 'AlbumID']),
    'title': field(row, ['album_name', 'AlbumName']),
    'artist': row['author_name'],
    'artworkUrl': _cover(row),
  };

  List _rows(Map reply) {
    final data = reply['data'];
    if (data is List) return data;
    final row = recordOf(data);
    return rowsOf(row['lists'] ?? row['songs'] ?? row['info'] ?? row['list']);
  }

  Future<Map?> _detail(String id) async {
    final parts = id.split('-');
    if (parts.length != 3 || number(parts.last) <= 0) return null;
    final data = await _gateway(
      '/kmr/v2/audio',
      '238',
      payload: {
        'data': [
          {'entity_id': int.parse(parts.last)},
        ],
        'fields': 'album_info,authors.base,base,audio_info',
      },
    );
    final rows = _rows(data);
    if (rows.isEmpty) return null;
    final source = recordOf(rows.first);
    final row = _track(source);
    final audio = recordOf(source['audio_info']);
    final key = parts.first.toUpperCase();
    var matches = false;
    for (final name in [
      'hash',
      'hash_128',
      'hash_320',
      'hash_flac',
      'hash_high',
    ]) {
      if (field(audio, [name]).toUpperCase() == key) matches = true;
    }
    if (!matches ||
        (parts[1].isNotEmpty && row['albumId'] != parts[1]) ||
        field(row, ['id']).split('-').last != parts.last)
      return null;
    row['id'] = id;
    return row;
  }

  Future<List<Map>> home() async {
    final data = await _gateway(
      '/everyday_song_recommend',
      '',
      daily: true,
      params: {'platform': 'ios'},
    );
    return [
      for (final row in rowsOf(recordOf(data['data'])['song_list']))
        _track(recordOf(row)),
    ];
  }

  Future<Map?> read(
    String path, [
    Map<String, String> options = const {},
  ]) async {
    final req = CatalogRequest(path, options);
    final size = req.limit.clamp(1, 100);
    final page = req.offset ~/ size + 1;
    final id = req.id;
    if (req.search) {
      final query = <String, String>{
        'keyword': req.text,
        'page': '$page',
        'pagesize': '$size',
        'iscorrection': '1',
      };
      if (req.kind == 'tracks') {
        final data = await _get('songsearch.kugou.com', '/song_search_v2', {
          ...query,
          'userid': '0',
          'clientver': '',
          'platform': 'WebFilter',
          'filter': '2',
          'privilege_filter': '0',
          'area_code': '1',
        });
        return req.page(
          _rows(data),
          _track,
          size,
          total: recordOf(data['data'])['total'],
        );
      }
      final response = await _gateway(
        '/v1/search/author',
        '',
        params: {
          ...query,
          'platform': 'AndroidFilter',
          'albumhide': '0',
          'nocollect': '0',
        },
      );
      return req.page(
        _rows(response),
        _artist,
        size,
        total: recordOf(response['data'])['total'],
      );
    }
    if (req.parent == 'tracks') return _detail(id);
    if (req.parent == 'albums') {
      if (req.exact) {
        final data = await _gateway(
          '/kmr/v2/albums',
          '255',
          payload: {
            'data': [
              {'album_id': id},
            ],
            'is_buy': 0,
            'fields': 'album_id,album_name,sizable_cover,author_name',
          },
        );
        final albums = _rows(data);
        return albums.isEmpty ? null : _album(recordOf(albums.first));
      }
      final result = await _gateway(
        '/v1/album_audio/lite',
        '255',
        payload: {'album_id': id, 'is_buy': '', 'page': page, 'pagesize': size},
      );
      return req.page(
        _rows(result),
        _track,
        size,
        total: recordOf(result['data'])['total'],
      );
    }
    if (req.exact) {
      final data = await _gateway(
        '/kmr/v3/author',
        '36',
        payload: {'author_id': id},
      );
      return _artist(recordOf(data['data']));
    }
    final payload = <String, Object>{
      'author_id': id,
      'pagesize': size,
      'page': page,
      'sort': 1,
      'area_code': 'all',
    };
    if (req.kind == 'albums') {
      final data = await _gateway(
        '/kmr/v1/author/albums',
        '36',
        payload: {...payload, 'category': 1},
      );
      return req.page(_rows(data), _album, size, total: data['total']);
    }
    final data = await _gateway(
      '/kmr/v1/audio_group/author',
      '220',
      payload: payload,
      artistTracks: true,
    );
    return req.page(_rows(data), _track, size, total: data['total']);
  }

  Future<LyricsPayload?> lyrics(String id) async {
    final hash = id.split('-').first;
    final search = await _get('lyrics.kugou.com', '/search', {
      'ver': '1',
      'man': 'yes',
      'client': 'pc',
      'keyword': '',
      'hash': hash,
      'timelength': '0',
      'lrctxt': '1',
    });
    final candidates = rowsOf(search['candidates']);
    if (candidates.isEmpty) return null;
    final row = recordOf(candidates.first);
    final lyricId = field(row, ['id']);
    final access = field(row, ['accesskey']);
    if (lyricId.isEmpty || access.isEmpty) return null;
    final wordTimed =
        number(row['krctype']) == 1 && number(row['contenttype']) != 1;
    if (wordTimed) {
      final bytes = await _download(lyricId, access, 'krc');
      if (bytes.length > 4 &&
          bytes[0] == 107 &&
          bytes[1] == 114 &&
          bytes[2] == 99 &&
          bytes[3] == 49) {
        try {
          final timed = _krc(bytes);
          if (timed != null) return timed;
        } on FormatException {
          // Only retry lyric decoding failures with the plain text format.
        }
      }
    }
    final bytes = await _download(lyricId, access, 'lrc');
    return bytes.isEmpty ? null : LyricsPayload.raw('lrc', utf8.decode(bytes));
  }

  Future<List<int>> _download(String id, String access, String format) async {
    final data = await _get('lyrics.kugou.com', '/download', {
      'ver': '1',
      'client': 'pc',
      'id': id,
      'accesskey': access,
      'fmt': format,
      'charset': 'utf8',
    });
    return base64Decode(field(data, ['content']));
  }

  LyricsPayload? _krc(List<int> bytes) {
    if (bytes.length > 65540) return null;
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
    final data = <int>[];
    for (var i = 4; i < bytes.length; i++) {
      data.add(bytes[i] ^ mask[(i - 4) % 16]);
    }
    final text = utf8.decode(inflateLyrics(data)).replaceAll('\u0000', '');
    // Convert offsets relative to the KRC line into absolute YRC positions.
    final header = RegExp(r'^\[(\d+),(\d+)\](.*)$');
    final word = RegExp(r'<(\d+),(\d+),-?\d+>');
    final output = <String>[];
    for (final row in text.split('\n')) {
      final line = header.firstMatch(row.trim());
      if (line == null) continue;
      final start = int.parse(line.group(1)!);
      final body = line.group(3)!;
      final converted = StringBuffer();
      var offset = 0;
      for (final tag in word.allMatches(body)) {
        converted.write(body.substring(offset, tag.start));
        final time = start + int.parse(tag.group(1)!);
        converted.write('($time,${tag.group(2)},0)');
        offset = tag.end;
      }
      converted.write(body.substring(offset));
      if (offset == 0) {
        output.add('[$start,${line.group(2)}]($start,${line.group(2)},0)$body');
      } else {
        output.add('[$start,${line.group(2)}]$converted');
      }
    }
    return output.isEmpty ? null : LyricsPayload.raw('yrc', output.join('\n'));
  }
}
