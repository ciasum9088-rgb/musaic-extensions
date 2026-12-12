import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:musaic_extension_compiler/musaic_extension_compiler.dart';
import 'package:musaic_extension_runtime/musaic_extension_runtime.dart';
import 'package:musaic_extension_runtime_flutter_eval/musaic_extension_runtime_flutter_eval.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';
import 'package:musaic_sdk/musaic_sdk.dart' as music;

import 'catalog.dart';

/// Compiles, signs and loads an extension against its real relay and mock upstream.
Future<void> verifyCatalogFixture({
  required CatalogSpec spec,
  required CatalogRelay Function(music.MusicSdk) create,
  required http.Client upstream,
  required String trackId,
  required String otherTrackId,
  required String artistId,
  String? albumId,
  String keyword = '周 杰伦',
  String? audioUrl,
  String? previewUrl,
  String? expectedTitle,
  String lyricText = '副歌',
  int lyricStartUs = 1250000,
}) async {
  const relayOrigin = 'https://relay.example.org';
  final mediaOrigin = audioUrl == null ? null : Uri.parse(audioUrl).origin;
  final staged = await Directory.systemTemp.createTemp('${spec.id}_fixture_');
  final sdk = music.MusicSdk(httpClient: upstream);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(create(sdk).handle);
  final client = HttpClient();
  final runtime = FlutterEvalRuntime();
  ExtensionHost? host;
  try {
    await stageCatalog(
      spec,
      staged,
      relayOrigin,
      mediaOrigins: [if (mediaOrigin != null) mediaOrigin],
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
      transport: (method, url, _) async {
        requests++;
        if (url.origin == mediaOrigin) {
          return NetworkReply(200, '', media: Uint8List.fromList([1, 2, 3]));
        }
        _expect(method == 'GET' && url.origin == relayOrigin, 'Relay target');
        final target = Uri(
          scheme: 'http',
          host: '127.0.0.1',
          port: server.port,
          path: url.path,
          query: url.hasQuery ? url.query : null,
        );
        final reply = await (await client.getUrl(target)).close();
        return NetworkReply(
          reply.statusCode,
          await utf8.decoder.bind(reply).join(),
        );
      },
    );
    await runtime.initialize();
    final instance = await runtime.load(artifact, host);
    await _reject(() => instance.searchMusicPage(SearchPageRequest(keyword)));
    _expect(requests == 0, 'Called relay before authorization');
    host.network.grant(0);

    final first = (await instance.searchMusicPage(
      SearchPageRequest(keyword, limit: 1),
    )).tracks;
    final track = first.items.single;
    _expect(track.ref.id == trackId && first.nextCursor != null, 'First page');
    if (expectedTitle != null)
      _expect(track.title == expectedTitle, 'Track title');
    final before = requests;
    await _reject(
      () => instance.searchMusicPage(
        SearchPageRequest('other', limit: 1, cursor: first.nextCursor),
      ),
    );
    _expect(requests == before, 'Unrelated cursor reached the relay');
    final next = (await instance.searchMusicPage(
      SearchPageRequest(keyword, limit: 1, cursor: first.nextCursor),
    )).tracks;
    _expect(
      next.items.single.ref.id == otherTrackId && next.nextCursor == null,
      'Second page',
    );

    final exact = await instance.queryTracks(CatalogQuery(item: track.ref));
    _expect(exact.items.single.ref.id == trackId, 'Exact track ID');
    final artists = await instance.queryArtists(CatalogQuery(text: keyword));
    final artist = artists.items.single.ref;
    _expect(artist.id == artistId, 'Artist ID');
    if (spec.supportsAlbums) {
      final albums = await instance.queryAlbums(CatalogQuery(parent: artist));
      final album = albums.items.single.ref;
      _expect(album.id == albumId, 'Artist album ID');
      final tracks = await instance.queryTracks(CatalogQuery(parent: album));
      _expect(
        tracks.items.single.ref.id == trackId &&
            tracks.items.single.album?.id == albumId,
        'Album tracks',
      );
    } else {
      _expect(
        !sources.config.capabilities.contains(MusicCapability.albums),
        'Albums declared',
      );
      final details = await instance.queryArtists(CatalogQuery(item: artist));
      _expect(details.items.single.ref.id == artistId, 'Exact artist ID');
      final tracks = await instance.queryTracks(CatalogQuery(parent: artist));
      _expect(tracks.items.single.ref.id == trackId, 'Artist tracks');
    }

    final lyrics = ExtensionLyricsCalls(instance);
    final candidates = await lyrics.queryLyrics(
      LyricsQuery(
        kind: LyricsQueryKind.lookup,
        recording: LyricsRecording(identifiers: {spec.id: trackId}),
      ),
    );
    _expect(candidates.single.id == trackId, 'Lyric lookup');
    final document = (await lyrics.fetchLyrics(trackId))?.document;
    final line = document?.lines.single;
    _expect(
      line?.text == lyricText && line?.timing.startUs == lyricStartUs,
      'Canonical timed lyric',
    );

    if (audioUrl != null) {
      final audio = await instance.resolveTrack(track.ref);
      _expect(
        audio.url == audioUrl && audio.kind == PlaybackKind.fullTrack,
        'Full audio',
      );
      final other = next.items.single.ref;
      if (previewUrl == null) {
        await _reject(() => instance.resolveTrack(other));
      } else {
        final preview = await instance.resolveTrack(other);
        _expect(
          preview.url == previewUrl && preview.kind == PlaybackKind.preview,
          'Preview audio',
        );
      }
      await _reject(() => host!.network.loadAudio(audio.url).bytes);
      host.network.grant(1);
      _expect(
        (await host.network.loadAudio(audio.url).bytes).length == 3,
        'Approved audio',
      );
    } else {
      await _reject(() => instance.resolveTrack(track.ref));
    }
    print('${spec.name} signed runtime fixture passed');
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

void _expect(bool condition, String description) {
  if (!condition) throw StateError(description);
}

Future<void> _reject(Future<Object?> Function() action) async {
  try {
    await action();
  } on Exception {
    return;
  } on StateError {
    return;
  } on UnsupportedError {
    return;
  }
  throw StateError('Expected rejection');
}
