import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musaic_extension_compiler/musaic_extension_compiler.dart';
import 'package:musaic_extension_runtime/musaic_extension_runtime.dart';
import 'package:musaic_extension_runtime_flutter_eval/musaic_extension_runtime_flutter_eval.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

import 'package:musaic_public_catalog/fixture.dart';
import 'package:musaic_qishui_extension/qishui_catalog.dart';

import '../../_public_catalog/test/artwork_fixture.dart';

const _first = '7706108032708036627';
const _second = '7711446756395255843';
const _artistId = '6681166129722824706';
const _artist = {'id': _artistId, 'name': '周杰伦'};

Map<String, Object?> _track(String id) => {
  'base_info': {'id': id, 'name': '测试曲目 $id', 'duration_ms': 270000},
  'related_info': {
    'artist_links': [_artist],
  },
  'display_info': {
    'cover_url': {
      'urls': ['https://p3-luna.douyinpic.com/img/'],
      'uri': 'sample',
      'template_prefix': 'tplv-test',
    },
    'lyric_info': {
      'lyric_entity': id == _first
          ? {'content': '[00:01.250]副歌'}
          : {
              'type': 'krc',
              'content': '[1500,600]<0,200,0>副<200,400,0>歌\u0000',
            },
    },
  },
};

Future<void> main(List<String> args) async {
  if (args.isNotEmpty) {
    await _verifyDirect(File(args.first), live: args.contains('--live'));
    return;
  }
  final upstream = _Qishui();
  await verifyCatalogFixture(
    spec: catalog,
    create: createRelay,
    upstream: MockClient(upstream.request),
    trackId: _first,
    otherTrackId: _second,
    artistId: _artistId,
    expectedTitle: '测试曲目 $_first',
  );
  _expect(upstream.tokens == 2, 'Visitor token must refresh exactly once');
}

class _Qishui {
  int tokens = 0;
  String? _device;
  String? _searchId;

  Future<http.Response> request(http.Request request) async {
    final uri = request.url;
    final device = uri.queryParameters['device_id'];
    _device ??= device;
    _expect(
      device?.length == 19 &&
          device == _device &&
          request.headers['user-agent'] == 'LunaOpenSDK/1.0.10',
      'Visitor metadata',
    );
    const prefix = '/api/luna/v1/platform';
    if (uri.host == 'open.qishui.com') {
      _expect(
        request.method == 'GET' && uri.path == '$prefix/client/token/get/',
        'Token request',
      );
      return _json({'client_token': 'fixture-${++tokens}'});
    }
    _expect(
      uri.host == 'open.douyin.com' &&
          request.method == 'POST' &&
          request.headers['access-token'] == 'fixture-$tokens',
      'Visitor request',
    );
    if (tokens == 1) return _json({'err_no': 28001008});
    final params = jsonDecode(request.body) as Map;
    _expect(
      (params['common_params'] as Map).isEmpty,
      'Unexpected account metadata',
    );
    switch (uri.path) {
      case '$prefix/feed/song-tab/':
        return _result({
          'items': [
            for (final id in [_first, _first, _second])
              {
                'entity': {
                  'media': {'track_entity': _track(id)},
                },
              },
          ],
        });
      case '$prefix/search/':
        final kind = params['search_type'];
        _expect(['周 杰伦', '华语流行'].contains(params['q']), 'Search encoding');
        if (kind == 'artist')
          return _result({
            'result_groups': [
              {
                'id': 'artists',
                'data': [
                  {
                    'entity': {'artist': _artist},
                  },
                ],
              },
            ],
          });
        _searchId ??= params['search_id'] as String;
        _expect(
          params['search_id'] == _searchId &&
              params['from_search_id'] == _searchId,
          'Search ID changed between pages',
        );
        final first = params['cursor'] == '0';
        _expect(first || params['cursor'] == '20', 'Wrong service cursor');
        return _result({
          'result_groups': [
            {
              'id': 'tracks',
              'data': [
                {
                  'entity': {'track': _track(first ? _first : _second)},
                },
              ],
              'has_more': first,
              if (first) 'next_cursor': '20',
            },
          ],
        });
      case '$prefix/artist/detail/':
        _expect(params['artist_id'] == _artistId, 'Wrong artist ID');
        return _result({'artist_info': _artist});
      case '$prefix/artist/tracks/':
        _expect(params['artist_id'] == _artistId, 'Wrong parent ID');
        return _result({
          'tracks': [_track(_first)],
        });
      case '$prefix/media/mget/':
        final id = (params['media_list'] as List).single['id'] as String;
        return _result({
          'media_list': [
            {'media_id': id, 'track_entity': _track(id)},
          ],
        });
      default:
        throw StateError('Unexpected request path ${uri.path}');
    }
  }
}

http.Response _result(Map<String, Object?> content) => _json({'data': content});

http.Response _json(Map<String, Object?> content) => http.Response.bytes(
  utf8.encode(jsonEncode(content)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void _expect(bool condition, String description) {
  if (!condition) throw StateError(description);
}

Future<void> _verifyDirect(File package, {required bool live}) async {
  final artifact = await compileSourcePackage(
    await ExtensionArtifact.read(package),
  );
  final upstream = _Qishui();
  final runtime = FlutterEvalRuntime(timeout: const Duration(seconds: 30));
  ExtensionHost createHost(_Qishui upstream) => ExtensionHost(
    artifact,
    logger: (_, _) {},
    requestTransport: live
        ? null
        : (method, uri, headers, body, recheck) async {
            recheck();
            final request = http.Request(method, uri)..headers.addAll(headers);
            if (body != null) request.bodyBytes = utf8.encode(body);
            final response = await upstream.request(request);
            final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
            if (uri.path.endsWith('/search/'))
              data['extra'] = 'x' * (384 * 1024);
            return NetworkReply(response.statusCode, jsonEncode(data));
          },
  );
  final host = createHost(upstream);
  try {
    await runtime.initialize();
    final instance = await runtime.load(artifact, host);
    final text = live ? '周杰伦' : '周 杰伦';
    Future<Page<Track>> search({String? cursor}) async =>
        (await instance.searchMusicPage(
          SearchPageRequest(text, limit: 1, cursor: cursor),
        )).tracks;
    if (!live) {
      try {
        await search();
        throw StateError('Expected network denial');
      } on ExtensionRuntimeException catch (e) {
        _expect(
          e.toString().contains('Network denied') && upstream.tokens == 0,
          'No traffic before grant',
        );
      }
    }
    host.network.grant(0);
    host.network.grant(1);
    host.network.grant(2);
    const home = CatalogQuery(limit: 1);
    final featured = await instance.queryTracks(home);
    _expect(featured.nextCursor != null, 'Expected home songs');
    if (!live)
      _expect(
        ArtworkReference.fromWire(
              'qishui',
              featured.items.single.extra['artwork'],
            ).url ==
            'https://p3-luna.douyinpic.com/img/sample~tplv-test-image.webp',
        'Request WebP cover',
      );
    if (!live) await verifyRenewal(instance, featured.items.single);
    final next = await instance.queryTracks(
      CatalogQuery(limit: 1, cursor: featured.nextCursor!),
    );
    _expect(
      next.items.single.ref.id != featured.items.single.ref.id,
      'Home paging',
    );
    _expect(
      (await instance.queryArtists(home)).items.isNotEmpty,
      'Home artists',
    );
    final first = await search();
    _expect(
      (await instance.queryTracks(home)).items.single.ref.id ==
          featured.items.single.ref.id,
      'Restore recommendations',
    );
    final song = first.items.single;
    final second = await search(cursor: first.nextCursor!);
    _expect(second.items.single.ref.id != song.ref.id, 'Search page repeated');
    if (!live) {
      _expect(upstream.tokens == 2, 'Refresh the visitor token once');
      _expect(
        song.ref.id == _first && second.items.single.ref.id == _second,
        'Search IDs',
      );
      try {
        await instance.searchMusicPage(
          SearchPageRequest('other', limit: 1, cursor: first.nextCursor),
        );
        throw StateError('Expected cursor denial');
      } on ExtensionRuntimeException catch (e) {
        _expect(
          e.toString().contains('cursor'),
          'Reject cursor for another query',
        );
      }
    }
    final exact = (await instance.queryTracks(
      CatalogQuery(item: song.ref),
    )).items.single;
    _expect(exact.ref.id == song.ref.id, 'Track ID');
    final lyrics = await ExtensionLyricsCalls(
      instance,
    ).fetchLyrics(song.ref.id);
    final lines = const LineSplitter()
        .convert(lyrics?.text ?? '')
        .where((line) => RegExp(r'^\[\d+[:,]\d+').hasMatch(line))
        .length;
    _expect(
      ['lrc', 'yrc'].contains(lyrics?.format) && lines > 0,
      'Expected timed lyrics',
    );
    if (!live) {
      _expect(
        lyrics?.format == 'lrc' && lyrics?.text == '[00:01.250]副歌',
        'Preserve LRC',
      );
      final timed = await ExtensionLyricsCalls(instance).fetchLyrics(_second);
      _expect(
        timed?.format == 'yrc' &&
            timed?.text == '[1500,600](1500,200,0)副(1700,400,0)歌',
        'KRC word offsets to YRC',
      );
    }
    print(
      'Qishui direct: ${song.title}, ${second.items.single.title}, $lines lines',
    );
    final artist = (await instance.queryArtists(
      CatalogQuery(text: text, limit: 1),
    )).items.single;
    final details = (await instance.queryArtists(
      CatalogQuery(item: artist.ref),
    )).items.single;
    _expect(details.ref.id == artist.ref.id, 'Artist ID');
    final tracks = await instance.queryTracks(
      CatalogQuery(parent: artist.ref, limit: 2),
    );
    _expect(tracks.items.isNotEmpty, 'Artist tracks');
    if (!live) {
      final oldGrants = createHost(_Qishui())
        ..network.grant(0)
        ..network.grant(1);
      try {
        final updated = await runtime.load(artifact, oldGrants);
        _expect(
          (await updated.queryTracks(home)).items.isNotEmpty &&
              (await updated.queryArtists(home)).items.isNotEmpty,
          'Old grants without feed access',
        );
      } finally {
        oldGrants.close();
      }
    }
    print(
      'Qishui direct: ${details.title}, ${tracks.items.length} artist tracks',
    );
  } finally {
    await runtime.dispose();
    host.close();
  }
}
