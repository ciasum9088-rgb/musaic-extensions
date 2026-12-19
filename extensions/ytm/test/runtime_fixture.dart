import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:musaic_extension_compiler/musaic_extension_compiler.dart';
import 'package:musaic_extension_runtime/musaic_extension_runtime.dart';
import 'package:musaic_extension_runtime_flutter_eval/musaic_extension_runtime_flutter_eval.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

import '../../_public_catalog/test/artwork_fixture.dart';

const _song = '5NV6Rdv1a3I';
const _secondSong = 'NF-kLy44Hls';
const _thirdSong = 'zKSsP2084nU';
const _artist = 'UC_kRDKYrUlrbtrSiyu5Tflg';
const _album = 'MPREb_zAFGQ009nW';

Future<void> main(List<String> args) async {
  final live = args.contains('--live');
  final input = args.where((arg) => arg != '--live').toList();
  Future<ExtensionArtifact> sourceArtifact() async {
    final sources = await analyzeExtension(
      Directory.fromUri(Platform.script.resolve('../source/')),
    );
    final key = await Ed25519().newKeyPair();
    final bytes = await signExtension(
      sources.config,
      sources.entrySource,
      key,
      iconBytes: sources.iconBytes,
    );
    return ExtensionArtifact.verify(bytes, await key.extractPublicKey());
  }

  final artifact = await compileSourcePackage(
    input.isEmpty
        ? await sourceArtifact()
        : await ExtensionArtifact.read(File(input.single)),
  );
  _check(artifact.config.id == 'ytm', 'Expected a YouTube Music package');
  final runtime = FlutterEvalRuntime(timeout: const Duration(seconds: 20));
  var requests = 0;
  final host = ExtensionHost(
    artifact,
    logger: (_, _) {},
    requestTransport: live
        ? null
        : (method, uri, headers, body, recheck) async {
            recheck();
            requests++;
            _check(
              method == 'POST' && uri.origin == 'https://music.youtube.com',
              'Signed origin or method',
            );
            _check(
              headers['origin'] == uri.origin &&
                  headers['content-type'] == 'application/json',
              'Signed headers',
            );
            final payload = jsonDecode(body!) as Map;
            final response = _respond(uri.pathSegments.last, payload) as Map;
            return NetworkReply(
              200,
              jsonEncode({
                ...response,
                if (uri.pathSegments.last == 'browse')
                  'largeFrameworkField': 'x' * (411 * 1024),
              }),
            );
          },
  );
  try {
    await runtime.initialize();
    final instance = await runtime.load(artifact, host);
    await _reject(
      () => instance.searchMusicPage(SearchPageRequest('Daft Punk')),
    );
    _check(requests == 0, 'Unauthorized request sent');
    host.network.grant(0);
    const song = ResourceId('ytm', MusicResourceKind.track, _song);
    const artist = ResourceId('ytm', MusicResourceKind.artist, _artist);
    final lyrics = ExtensionLyricsCalls(instance);
    if (live) {
      await _probe(
        'track',
        () async => (await instance.queryTracks(
          const CatalogQuery(item: song),
        )).items.map((track) => track.title).toList(),
      );
      await _probe(
        'search',
        () async => (await instance.searchMusicPage(
          SearchPageRequest('Daft Punk', limit: 3),
        )).tracks.items.map((track) => track.title).toList(),
      );
      await _probe(
        'artist',
        () async => (await instance.queryArtists(
          const CatalogQuery(text: 'Daft Punk', limit: 3),
        )).items.map((artist) => artist.title).toList(),
      );
      await _probe(
        'albums',
        () async => (await instance.queryAlbums(
          const CatalogQuery(parent: artist, limit: 3),
        )).items.map((album) => album.title).toList(),
      );
      await _probe(
        'lyrics',
        () async => (await lyrics.fetchLyrics(_song))?.document?.lines.length,
      );
      return;
    }

    const home = CatalogQuery(limit: 1);
    final firstHome = await instance.queryTracks(home);
    final secondHome = await instance.queryTracks(
      CatalogQuery(limit: 1, cursor: firstHome.nextCursor!),
    );
    _check(
      firstHome.items.single.ref.id == _song &&
          secondHome.items.single.ref.id == _secondSong,
      'Home tracks',
    );
    _check(
      (await instance.queryAlbums(home)).items.single.ref.id == _album &&
          (await instance.queryArtists(home)).items.single.ref.id == _artist &&
          requests == 1,
      'Shared home response',
    );
    final renewed = await verifyRenewal(instance, firstHome.items.single);
    _check(renewed.url.endsWith('?sig=new'), 'Fresh signed URL');
    for (final link in [
      'https://music.youtube.com/watch?v=$_song&si=discard',
      'https://youtu.be/$_song',
    ]) {
      final exact = (await instance.searchMusicPage(
        SearchPageRequest(link),
      )).tracks;
      _check(
        exact.items.single.ref.id == _song && exact.nextCursor == null,
        'Direct track URL',
      );
    }
    final first = (await instance.searchMusicPage(
      SearchPageRequest('Daft Punk', limit: 1),
    )).tracks;
    _check(
      first.items.single.ref.id == _song && first.nextCursor != null,
      'First search page',
    );
    final before = requests;
    await _reject(
      () => instance.searchMusicPage(
        SearchPageRequest('Other', limit: 1, cursor: first.nextCursor),
      ),
    );
    _check(requests == before, 'Foreign cursor queried the upstream');
    final second = (await instance.searchMusicPage(
      SearchPageRequest('Daft Punk', limit: 1, cursor: first.nextCursor),
    )).tracks;
    _check(
      second.items.single.ref.id == _secondSong && second.nextCursor != null,
      'Remaining items in the same upstream page',
    );
    final third = (await instance.searchMusicPage(
      SearchPageRequest('Daft Punk', limit: 1, cursor: second.nextCursor),
    )).tracks;
    _check(
      third.items.single.ref.id == _thirdSong && third.nextCursor == null,
      'Upstream continuation',
    );

    final exact = await instance.queryTracks(const CatalogQuery(item: song));
    _check(
      exact.items.single.title == 'Get Lucky' &&
          exact.items.single.extra['durationMs'] == 249000,
      'Exact track metadata',
    );
    final artists = await instance.queryArtists(
      const CatalogQuery(text: 'Daft Punk'),
    );
    _check(artists.items.single.ref.id == _artist, 'Artist search');
    final albums = await instance.queryAlbums(
      const CatalogQuery(parent: artist),
    );
    final album = albums.items.single.ref;
    _check(album.id == _album, 'Artist album browse');
    _check(
      (await instance.queryAlbums(
            CatalogQuery(item: album),
          )).items.single.title ==
          'Random Access Memories',
      'Exact album',
    );
    _check(
      (await instance.queryTracks(
            CatalogQuery(parent: album),
          )).items.single.album?.id ==
          _album,
      'Album tracks',
    );

    final candidates = await lyrics.queryLyrics(
      LyricsQuery(
        kind: LyricsQueryKind.lookup,
        recording: LyricsRecording(identifiers: {'ytm': _song}),
      ),
    );
    _check(candidates.single.id == _song, 'Exact lyric candidate');
    final payload = await lyrics.fetchLyrics(_song);
    final line = payload?.document?.lines.single;
    _check(
      line?.text == 'Fixture lyric' && line?.timing.startUs == 1250000,
      'Canonical timed lyric',
    );
    final plain = (await lyrics.fetchLyrics(_thirdSong))?.document?.lines;
    _check(
      plain?.length == 2 &&
          plain?.first.text == 'First line' &&
          plain?.first.timing.startUs == null,
      'Plain lyric fallback',
    );
    _check(await lyrics.fetchLyrics(_secondSong) == null, 'Missing lyrics');
    print('YouTube Music signed runtime fixture passed.');
  } finally {
    await runtime.dispose();
    host.close();
  }
}

Object _respond(String endpoint, Map body) {
  if (endpoint == 'search') {
    if (body['continuation'] == 'more')
      return {
        'rows': [_trackRow(_thirdSong, 'Digital Love')],
      };
    return {
      'rows': [
        _trackRow(_song, 'Get Lucky'),
        _trackRow(_secondSong, 'Lose Yourself to Dance'),
        {
          'musicResponsiveListItemRenderer': {
            'navigationEndpoint': _browse(_artist, 'ARTIST'),
            'flexColumns': [_column('Daft Punk')],
          },
        },
      ],
      'continuations': [
        {
          'nextContinuationData': {'continuation': 'more'},
        },
      ],
    };
  }
  if (endpoint == 'next') {
    final videoId = body['videoId'];
    if (videoId != _song && videoId != _thirdSong) return {};
    return {
      'queue': {
        'playlistPanelVideoRenderer': {
          'videoId': _song,
          'thumbnails': [
            {'url': 'https://i.ytimg.com/vi/$_song/hq.jpg?sig=new'},
          ],
          'title': _text('Get Lucky'),
          'lengthText': _text('4:09'),
        },
      },
      'tabs': [
        {
          'tabRenderer': {
            'endpoint': _browse('MPLYt_yv_$videoId', 'TRACK_LYRICS'),
          },
        },
      ],
    };
  }
  if (body['browseId'] == 'FEmusic_home') {
    return {
      'items': [
        _trackRow(_song, 'Get Lucky'),
        _trackRow(_song, 'Get Lucky'),
        {
          'musicTwoRowItemRenderer': {
            'title': _text('Lose Yourself to Dance'),
            'navigationEndpoint': {
              'watchEndpoint': {'videoId': _secondSong},
            },
          },
        },
        {
          'musicTwoRowItemRenderer': {
            'title': _text('Daft Punk'),
            'navigationEndpoint': _browse(_artist, 'ARTIST'),
          },
        },
        {
          'musicTwoRowItemRenderer': {
            'title': _text('Random Access Memories'),
            'navigationEndpoint': _browse(_album, 'ALBUM'),
          },
        },
      ],
    };
  }
  if (body['browseId'] == _artist) {
    return {
      'items': [
        {
          'musicTwoRowItemRenderer': {
            'title': _text('Random Access Memories'),
            'navigationEndpoint': _browse(_album, 'ALBUM'),
          },
        },
      ],
    };
  }
  if (body['browseId'] == _album) {
    return {
      'header': {
        'musicResponsiveHeaderRenderer': {
          'title': _text('Random Access Memories'),
        },
      },
      'tracks': [_trackRow(_song, 'Get Lucky')],
    };
  }
  if (body['browseId'] == 'MPLYt_yv_$_thirdSong') {
    final client = (body['context'] as Map)['client'] as Map;
    if (client['clientName'] == 'ANDROID_MUSIC') return {};
    return {
      'musicDescriptionShelfRenderer': {
        'description': _text('First line\r\n\r\nSecond line'),
      },
    };
  }
  return {
    'timedLyricsModel': {
      'lyricsData': {
        'timedLyricsData': [
          {
            'lyricLine': 'Fixture lyric',
            'cueRange': {
              'startTimeMilliseconds': '1250',
              'endTimeMilliseconds': '2400',
            },
          },
        ],
      },
    },
  };
}

Map _trackRow(String id, String title) => {
  'musicResponsiveListItemRenderer': {
    'playlistItemData': {'videoId': id},
    'thumbnails': [
      {'url': 'https://i.ytimg.com/vi/$id/hq.jpg?sig=old'},
    ],
    'flexColumns': [
      _column(title),
      {
        'musicResponsiveListItemFlexColumnRenderer': {
          'text': {
            'runs': [
              {
                'text': 'Daft Punk',
                'navigationEndpoint': _browse(_artist, 'ARTIST'),
              },
              {
                'text': 'Random Access Memories',
                'navigationEndpoint': _browse(_album, 'ALBUM'),
              },
            ],
          },
        },
      },
    ],
  },
};

Map _column(String title) => {
  'musicResponsiveListItemFlexColumnRenderer': {'text': _text(title)},
};
Map _text(String value) => {
  'runs': [
    {'text': value},
  ],
};
Map _browse(String id, String type) => {
  'browseEndpoint': {
    'browseId': id,
    'browseEndpointContextSupportedConfigs': {
      'browseEndpointContextMusicConfig': {'pageType': 'MUSIC_PAGE_TYPE_$type'},
    },
  },
};

void _check(bool ok, String what) {
  if (!ok) throw StateError(what);
}

Future<void> _reject(Future<Object?> Function() action) async {
  try {
    await action();
  } catch (_) {
    return;
  }
  throw StateError('Expected operation to be rejected');
}

Future<void> _probe(String label, Future<Object?> Function() action) async {
  try {
    final result = await action();
    _check(
      result is List && result.isNotEmpty || result is int && result > 0,
      'No $label returned',
    );
    print('$label $result');
  } catch (error) {
    stderr.writeln('$label $error');
    exitCode = 1;
  }
}
