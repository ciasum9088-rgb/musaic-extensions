import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musaic_bodian/musaic_bodian.dart' as bodian;
import 'package:musaic_bodian_extension/bodian_relay.dart';
import 'package:musaic_bodian_extension/plugin_sources.dart';
import 'package:musaic_extension_compiler/musaic_extension_compiler.dart';
import 'package:musaic_extension_runtime/musaic_extension_runtime.dart';
import 'package:musaic_extension_runtime_flutter_eval/musaic_extension_runtime_flutter_eval.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const _relayOrigin = 'https://relay.example.org';
const _mediaOrigin = 'https://media.example.org';
const _song = {
  'id': 41,
  'songName': '晴天',
  'artist': '周杰伦',
  'albumId': 81,
  'duration': 269,
};
const _artist = {'artistId': 71, 'name': '周杰伦'};
const _album = {'albumId': 81, 'name': '叶惠美', 'artist': '周杰伦'};

Future<void> main() async {
  final staged = await Directory.systemTemp.createTemp('bodian_fixture_');
  final upstream = MockClient(_upstream);
  final sdk = bodian.MusicSdk(httpClient: upstream);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final relay = BodianRelay(bodian.BodianSdk(sdk));
  server.listen(relay.handle);
  final client = HttpClient();
  final runtime = FlutterEvalRuntime();
  ExtensionHost? host;
  try {
    await stageBodianSources(
      templates: Directory.fromUri(Platform.script.resolve('../source/')),
      output: staged,
      relayOrigin: _relayOrigin,
      mediaOrigins: [_mediaOrigin],
    );
    final sources = await analyzeExtension(staged);
    final signingKey = await Ed25519().newKeyPair();
    final bytes = await signExtension(
      sources.config,
      sources.entrySource,
      signingKey,
      iconBytes: sources.iconBytes,
    );
    final artifact = await compileSourcePackage(
      await ExtensionArtifact.verify(
        bytes,
        await signingKey.extractPublicKey(),
      ),
    );
    var requests = 0;
    host = ExtensionHost(
      artifact,
      logger: (_, _) {},
      transport: (method, uri, _) async {
        requests++;
        if (uri.origin == _mediaOrigin) {
          return NetworkReply(200, '', media: Uint8List.fromList([1, 2, 3]));
        }
        _expect(
          method == 'GET' && uri.origin == _relayOrigin,
          'Unexpected origin or HTTP method',
        );
        final target = Uri(
          scheme: 'http',
          host: '127.0.0.1',
          port: server.port,
          path: uri.path,
          query: uri.hasQuery ? uri.query : null,
        );
        final response = await (await client.getUrl(target)).close();
        return NetworkReply(
          response.statusCode,
          await utf8.decoder.bind(response).join(),
        );
      },
    );
    await runtime.initialize();
    final instance = await runtime.load(artifact, host);
    await _reject(() => instance.searchMusicPage(SearchPageRequest('周 杰伦')));
    _expect(
      requests == 0,
      'Relay called before network permission was granted',
    );
    host.network.grant(0);

    final first = (await instance.searchMusicPage(
      SearchPageRequest('周 杰伦', limit: 1),
    )).tracks;
    _expect(
      first.items.single.title == '晴天' && first.nextCursor != null,
      'First search page',
    );
    final cursor = first.nextCursor!;
    final before = requests;
    await _reject(
      () => instance.searchMusicPage(
        SearchPageRequest('其他', limit: 1, cursor: cursor),
      ),
    );
    _expect(requests == before, 'Cursor from another query called the relay');
    final next = (await instance.searchMusicPage(
      SearchPageRequest('周 杰伦', limit: 1, cursor: cursor),
    )).tracks;
    _expect(
      next.items.single.ref.id == '42' && next.nextCursor == null,
      'Second search page',
    );
    final track = first.items.single.ref;
    final exact = await instance.queryTracks(CatalogQuery(item: track));
    _expect(exact.items.single.ref.id == '41', 'Exact track query');
    final artists = await instance.queryArtists(
      const CatalogQuery(text: '周杰伦'),
    );
    final artist = artists.items.single.ref;
    final albums = await instance.queryAlbums(CatalogQuery(parent: artist));
    final album = albums.items.single.ref;
    final albumTracks = await instance.queryTracks(CatalogQuery(parent: album));
    _expect(
      albumTracks.items.single.album?.id == album.id,
      'Artist, album and track drill-down',
    );

    final lyrics = ExtensionLyricsCalls(instance);
    final candidates = await lyrics.queryLyrics(
      LyricsQuery(
        kind: LyricsQueryKind.lookup,
        recording: LyricsRecording(identifiers: {'bodian': '41'}),
      ),
    );
    _expect(candidates.single.id == '41', 'Exact lyric lookup');
    final lyric = (await lyrics.fetchLyrics('41'))!.document!.lines.single;
    _expect(
      lyric.text == '副歌' && lyric.timing.startUs == 1250000,
      'Canonical timed lyric',
    );

    final playback = await instance.resolveTrack(track);
    _expect(
      playback.url == '$_mediaOrigin/audio.mp3',
      'HTTPS playback address',
    );
    await _reject(() => instance.resolveTrack(next.items.single.ref));
    await _reject(() => host!.network.loadAudio(playback.url).bytes);
    host.network.grant(1);
    _expect(
      (await host.network.loadAudio(playback.url).bytes).length == 3,
      'Approved media access',
    );
    print(
      'Signed Bodian extension: permissions, pagination, exact lookup, lyrics and playback passed.',
    );
  } finally {
    await runtime.dispose();
    host?.close();
    client.close(force: true);
    await server.close(force: true);
    await sdk.close();
    upstream.close();
    await staged.delete(recursive: true);
  }
}

Future<http.Response> _upstream(http.Request request) async {
  final uri = request.url;
  _expect(request.headers['plat'] == 'win', 'Relay omitted Bodian headers');
  Object? data;
  switch (uri.path) {
    case '/api/search/music/list':
      _expect(
        uri.queryParameters['keyword'] == '周 杰伦',
        'Corrupted search keyword',
      );
      final first = uri.queryParameters['pn'] == '0';
      data = {
        'resultList': [
          first ? _song : {..._song, 'id': 42, 'songName': '试听曲目'},
        ],
        'total': 2,
      };
    case '/api/service/music/info':
      data = _song;
    case '/api/search/artist/list':
      data = {
        'resultList': [_artist],
        'total': 1,
      };
    case '/api/service/artist/album/71':
      data = {
        'resultList': [_album],
        'total': 1,
      };
    case '/api/service/album/music/81':
      data = {
        'resultList': [_song],
        'total': 1,
      };
    case '/mobi.s':
      data = {'content': base64.encode(utf8.encode('[00:01.250]副歌'))};
    case '/api/play/music/v2/checkRight':
      _expect(
        uri.queryParameters['sign']?.length == 32,
        'Relay omitted signing',
      );
      data = uri.queryParameters['musicId'] == '42'
          ? {
              'status': 3,
              'audition': {'https': '$_mediaOrigin/preview.mp3'},
            }
          : {'status': 0};
    case '/api/play/music/v2/audioUrl':
      data = {'audioHttpsUrl': '$_mediaOrigin/audio.mp3'};
    default:
      throw StateError('Unexpected Bodian path: ${uri.path}');
  }
  return http.Response(
    jsonEncode({'code': 200, 'data': data}),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

void _expect(bool passed, String message) {
  if (!passed) throw StateError(message);
}

Future<void> _reject(Future<Object?> Function() operation) async {
  try {
    await operation();
  } on Exception {
    return;
  } on StateError {
    return;
  }
  throw StateError('Expected rejection');
}
