import 'dart:convert';
import 'dart:io';
import 'package:musaic_extension_compiler/musaic_extension_compiler.dart';
import 'package:musaic_extension_runtime/musaic_extension_runtime.dart';
import 'package:musaic_extension_runtime_flutter_eval/musaic_extension_runtime_flutter_eval.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

import 'artwork_fixture.dart';

void check(bool ok, String message) {
  if (!ok) throw StateError(message);
}

Future<void> main(List<String> args) async {
  final live = args.contains('--live');
  final ids = args.where((v) => !v.startsWith('--')).toList();
  for (final id in ids.isEmpty ? ['qq', 'netease', 'kugou'] : ids) {
    final artifact = await compileSourcePackage(
      await ExtensionArtifact.read(
        File.fromUri(Platform.script.resolve('../../../dist/$id.musaic')),
      ),
    );
    final permissions = artifact.config.permissions;
    check(
      artifact.config.id == id &&
          permissions.isNotEmpty &&
          permissions.every(
            (p) => !p.origin.endsWith('.test') && !p.origin.contains('relay'),
          ),
      'Expected direct package',
    );
    final runtime = FlutterEvalRuntime(timeout: const Duration(seconds: 30));
    var count = 0;
    ExtensionHost createHost() => ExtensionHost(
      artifact,
      logger: (_, _) {},
      requestTransport: live
          ? null
          : (method, url, headers, body, recheck) async {
              recheck();
              count++;
              if (headers.containsKey('cookie'))
                throw StateError('Unexpected cookie');
              return NetworkReply(200, jsonEncode(fixture(id, url, body)));
            },
    );
    final host = createHost();
    try {
      await runtime.initialize();
      final instance = await runtime.load(artifact, host);
      const text = '周杰伦';
      Future<Page<Track>> search([String? cursor]) async =>
          (await instance.searchMusicPage(
            SearchPageRequest(text, limit: 1, cursor: cursor),
          )).tracks;
      Future<void> rejected(
        Future<dynamic> Function() call,
        String error,
      ) async {
        final before = count;
        try {
          await call();
          throw StateError('Expected $error');
        } on ExtensionRuntimeException catch (e) {
          check(e.toString().contains(error) && count == before, '$e');
        }
      }

      await rejected(() => search(), 'Network denied');
      for (var i = 0; i < permissions.length; i++) {
        host.network.grant(i);
      }
      const home = CatalogQuery(limit: 1);
      final featured = await instance.queryTracks(home);
      final afterHome = count;
      check(
        featured.items.isNotEmpty && featured.nextCursor != null,
        'Expected recommendations',
      );
      if (!live && id != 'kugou') {
        final url = ArtworkReference.fromWire(
          id,
          featured.items.single.extra['artwork'],
        ).url;
        check(
          id == 'qq'
              ? url.contains('T002R500x500')
              : url.endsWith('/abc==/81.jpg?param=480y480'),
          'Bounded catalog artwork',
        );
      }
      final another = await instance.queryTracks(
        CatalogQuery(limit: 1, cursor: featured.nextCursor!),
      );
      check(
        featured.items.single.ref.id != another.items.single.ref.id,
        'Home paging',
      );
      check((await instance.queryAlbums(home)).items.isNotEmpty, 'Home albums');
      check(
        (await instance.queryArtists(home)).items.isNotEmpty,
        'Home artists',
      );
      check(
        count == afterHome && (live || count == 1),
        'Shared recommendations',
      );
      if (!live) await verifyRenewal(instance, featured.items.single);
      await rejected(
        () => instance.queryArtists(
          CatalogQuery(limit: 1, cursor: featured.nextCursor),
        ),
        'cursor',
      );
      final albums = await instance.queryAlbums(
        const CatalogQuery(text: text, limit: 1),
      );
      check(albums.items.isNotEmpty, 'Albums matching songs');
      check(
        (await instance.queryTracks(home)).items.single.ref.id ==
            featured.items.single.ref.id,
        'Clear search',
      );
      final first = await search();
      final song = first.items.single;
      print('$id search ${song.title}, ${song.ref.id}');
      await rejected(
        () => instance.searchMusicPage(
          SearchPageRequest('other', limit: 1, cursor: first.nextCursor),
        ),
        'cursor',
      );
      final next = await search(first.nextCursor!);
      check(next.items.single.ref.id != song.ref.id, 'Second page');
      if (!live) check(next.nextCursor == null, 'Unexpected third page');
      print('$id second page ${next.items.single.title}');
      final exact = await instance.queryTracks(CatalogQuery(item: song.ref));
      check(exact.items.single.ref.id == song.ref.id, 'Exact track');
      print('$id exact ${exact.items.single.title}');
      final watch = Stopwatch()..start();
      final lyric = await ExtensionLyricsCalls(
        instance,
      ).fetchLyrics(song.ref.id);
      final lines = const LineSplitter()
          .convert((lyric?.text ?? '').replaceAll('&#10;', '\n'))
          .where((l) => RegExp(r'^\[\d+[:,]\d+').hasMatch(l))
          .length;
      print(
        '$id ${lyric?.format} $lines lines (${watch.elapsedMilliseconds}ms)',
      );
      check(lines > 0, 'Timed lyrics');
      if (!live) {
        final expected = {'qq': 'qrc', 'kugou': 'yrc', 'netease': 'yrc'};
        check(
          lyric?.format == expected[id] && lyric!.text!.contains('副'),
          'Word timing',
        );
        final lrc = await ExtensionLyricsCalls(
          instance,
        ).fetchLyrics(next.items.single.ref.id);
        check(
          lrc?.format == 'lrc' && lrc?.text == '[00:01.250]副歌',
          'LRC fallback',
        );
      }
      final artist = (await instance.queryArtists(
        CatalogQuery(text: text, limit: 1),
      )).items.single;
      final detail = (await instance.queryArtists(
        CatalogQuery(item: artist.ref),
      )).items.single;
      check(artist.ref.id == detail.ref.id, 'Exact artist');
      final tracks = await instance.queryTracks(
        CatalogQuery(parent: artist.ref, limit: 2),
      );
      check(tracks.items.isNotEmpty, 'Artist tracks');
      print('$id artist ${detail.title}, ${tracks.items.length} tracks');
      final album = (await instance.queryAlbums(
        CatalogQuery(parent: artist.ref, limit: 2),
      )).items.first;
      final info = (await instance.queryAlbums(
        CatalogQuery(item: album.ref),
      )).items.single;
      check(album.ref.id == info.ref.id, 'Album detail');
      final songs = await instance.queryTracks(
        CatalogQuery(parent: album.ref, limit: 2),
      );
      check(songs.items.isNotEmpty, 'Album tracks');
      print('$id album ${info.title}, ${songs.items.length} tracks');
      host.network.revoke(0);
      await rejected(() => search(), 'Network denied');
      if (!live && id != 'qq') {
        final oldGrants = createHost()..network.grant(0);
        try {
          final updated = await runtime.load(artifact, oldGrants);
          final before = count;
          check(
            (await updated.queryTracks(home)).items.isNotEmpty &&
                (await updated.queryAlbums(home)).items.isNotEmpty &&
                (await updated.queryArtists(home)).items.isNotEmpty &&
                count == before + 1,
            'Old search grant without recommendations',
          );
        } finally {
          oldGrants.close();
        }
      }
      print('$id passed');
    } finally {
      await runtime.dispose();
      host.close();
    }
  }
}

const _lrc = '[00:01.250]副歌';
const _yrc = '[1250,500](1250,250,0)副(1500,250,0)歌';
const _hash = '0123456789ABCDEF0123456789ABCDEF';
const _other = '1123456789ABCDEF0123456789ABCDEF';

Map fixture(String id, Uri url, String? body) {
  switch (id) {
    case 'qq':
      return qq(url, body);
    case 'netease':
      return netease(url, body!);
    case 'kugou':
      return kugou(url, body);
    default:
      throw StateError('Unexpected plugin $id');
  }
}

Map qq(Uri url, String? body) {
  const artist = {'mid': 'Artist71', 'name': '周杰伦'};
  const album = {'mid': 'Album81', 'name': '专辑'};
  Map track(int page) => {
    'id': 100 + page,
    'mid': 'Song$page',
    'title': '曲目 $page',
    'album': album,
    'singer': [artist],
    'file': {'media_mid': 'Media$page'},
  };
  if (url.host == 'c.y.qq.com') {
    check(url.queryParameters['albummid'] == 'Album81', 'Album MID');
    return {
      'code': 0,
      'data': {
        ...album,
        'list': [track(1)],
      },
    };
  }
  check(url.host == 'u.y.qq.com', 'Unexpected QQ host');
  final root = jsonDecode(body!) as Map;
  final slot = root.containsKey('request') ? 'request' : 'req_0';
  final call = root[slot] as Map;
  final params = call['param'] as Map;
  Map result(Map data) => {
    'code': 0,
    slot: {'code': 0, 'data': data},
  };
  switch (call['method']) {
    case 'get_new_song_info':
      return result({
        'songlist': [track(1), track(1), track(2)],
      });
    case 'DoSearchForQQMusicLite':
      check(params['query'] == '周杰伦', 'QQ text');
      final page = params['page_num'] as int;
      return result({
        'more': page == 1,
        'body': {
          'item_song': [track(page)],
          'singer': [artist],
        },
      });
    case 'get_song_detail_yqq':
      check(params['song_mid'] == 'Song1', 'Song MID');
      return result({'track_info': track(1)});
    case 'get_singer_detail_info':
      return result({
        'singer_info': artist,
        'songlist': [track(1)],
      });
    case 'GetAlbumList':
      return result({
        'albumList': [album],
      });
    case 'GetPlayLyricInfo':
      if (params['qrc'] == 0)
        return result({'lyric': base64Encode(utf8.encode(_lrc))});
      // The same synthetic QRC as the SDK relay fixture.
      return result({
        'lyric': params['songID'] == 101
            ? 'f5261df0e15252bb3aa68e8b2e76f4238a97fcfcbc50a9e07f2e5f18a4d49124542791c0135b8de8'
            : '',
      });
  }
  throw StateError('Unexpected QQ request');
}

Map netease(Uri url, String body) {
  check(url.host == 'music.163.com', 'Unexpected NetEase host');
  final p = Uri.splitQueryString(body);
  const artist = {'id': 71, 'name': '周杰伦'};
  const album = {
    'id': 81,
    'name': '专辑',
    'picUrl': 'http://p1.music.126.net/abc==/81.jpg',
  };
  const song = {
    'id': 41,
    'name': '曲目',
    'ar': [artist],
    'al': album,
    'dt': 3000,
  };
  const ok = {'code': 200};
  switch (url.path) {
    case '/api/personalized/newsong':
      return {
        ...ok,
        'result': [
          {'song': song},
          {'song': song},
          {
            'song': {...song, 'id': 42},
          },
        ],
      };
    case '/api/cloudsearch/pc':
      check(
        p['s'] == '华语流行' || (p['s'] == '周杰伦' && p['limit'] == '1'),
        'NetEase form',
      );
      return {
        ...ok,
        'result': {
          'songs': [
            p['offset'] == '0' ? song : {...song, 'id': 42},
          ],
          'songCount': 2,
          'artists': [artist],
          'artistCount': 1,
        },
      };
    case '/api/v3/song/detail':
      check(jsonDecode(p['c']!).single['id'] == 41, 'NetEase exact ID');
      return {
        ...ok,
        'songs': [song],
      };
    case '/api/v1/artist/71':
      return {...ok, 'artist': artist};
    case '/api/v1/artist/songs':
      return {
        ...ok,
        'songs': [song],
      };
    case '/api/artist/albums/71':
      return {
        ...ok,
        'hotAlbums': [album],
      };
    case '/api/v1/album/81':
      return {
        ...ok,
        'album': album,
        'songs': [song],
      };
    case '/api/song/lyric/v1':
      return {
        ...ok,
        if (p['id'] == '41') 'yrc': {'lyric': _yrc},
        'lrc': {'lyric': _lrc},
      };
  }
  throw StateError('Unexpected NetEase request');
}

Map kugou(Uri url, String? body) {
  const artist = {'author_id': 71, 'author_name': '周杰伦'};
  const album = {'album_id': 81, 'album_name': '专辑'};
  const song = {
    'FileHash': _hash,
    'sizable_cover': 'https://img.kugou.com/{size}/41.jpg',
    'SongName': '曲目',
    'AlbumID': 81,
    'AlbumName': '专辑',
    'singerinfo': [
      {'id': 71, 'name': '周杰伦'},
    ],
    'MixSongID': 41,
    'audio_info': {'hash': _hash},
  };
  final params = url.queryParameters;
  final payload = body == null || body.isEmpty ? {} : jsonDecode(body) as Map;
  Map result(Object data) => {'status': 1, 'data': data};
  if (url.host == 'gateway.kugou.com' || url.host == 'openapi.kugou.com') {
    check(params['signature']?.length == 32, 'Missing signature');
  }
  switch (url.path) {
    case '/everyday_song_recommend':
      check(
        url.host == 'gateway.kugou.com' && (body == null || body.isEmpty),
        'Daily host and body',
      );
      return result({
        'song_list': [
          song,
          song,
          {...song, 'FileHash': _other, 'MixSongID': 42},
        ],
      });
    case '/song_search_v2':
      check(['周杰伦', '华语流行'].contains(params['keyword']), 'Kugou query');
      return result({
        'lists': [
          params['page'] == '1'
              ? song
              : {...song, 'FileHash': _other, 'MixSongID': 42},
        ],
        'total': 2,
      });
    case '/kmr/v2/audio':
      check(payload['data'].single['entity_id'] == 41, 'Kugou ID');
      return result([song]);
    case '/v1/search/author':
      return result({
        'lists': [artist],
      });
    case '/kmr/v3/author':
      return result(artist);
    case '/kmr/v1/audio_group/author':
      return result([
        {
          'hash': _hash,
          'audio_name': '曲目',
          'author_name': '周杰伦',
          'album_id': 81,
          'album_audio_id': 41,
        },
      ]);
    case '/kmr/v1/author/albums':
      return result([album]);
    case '/kmr/v2/albums':
      return result([album]);
    case '/v1/album_audio/lite':
      return result({
        'songs': [song],
      });
    case '/search':
      return {
        'status': 200,
        'errcode': 200,
        'candidates': [
          {
            'id': 101,
            'accesskey': 'fixture',
            'krctype': params['hash'] == _hash ? 1 : 0,
          },
        ],
      };
    case '/download':
      check(params['accesskey'] == 'fixture', 'Kugou lyric ID');
      if (params['fmt'] == 'lrc')
        return {'status': 200, 'content': base64Encode(utf8.encode(_lrc))};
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
      final bytes = zlib.encode(
        utf8.encode('[1250,500]<0,250,0>副<250,250,0>歌'),
      );
      return {
        'status': 200,
        'content': base64Encode([
          ...ascii.encode('krc1'),
          for (var i = 0; i < bytes.length; i++) bytes[i] ^ mask[i % 16],
        ]),
      };
  }
  throw StateError('Unexpected KuGou request');
}
