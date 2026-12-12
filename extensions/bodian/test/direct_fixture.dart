import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:musaic_bodian/protocol.dart';
import 'package:musaic_bodian_extension/direct_sources.dart';
import 'package:musaic_extension_compiler/musaic_extension_compiler.dart';
import 'package:musaic_extension_runtime/musaic_extension_runtime.dart';
import 'package:musaic_extension_runtime_flutter_eval/musaic_extension_runtime_flutter_eval.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

Future<void> main(List<String> args) async {
  final live = args.isNotEmpty;
  final signed = live
      ? await ExtensionArtifact.read(File(args.single))
      : await _fixtureArtifact();
  final artifact = await compileSourcePackage(signed);
  final sessions = _Sessions();
  final account = await ExtensionAccount.open(
    artifact.config.id,
    artifact.config.account!,
    sessions,
    (_, _) => throw StateError('Unexpected browser login'),
  );
  final upstream = _Bodian();
  final host = ExtensionHost(
    artifact,
    account: account,
    logger: (_, _) {},
    requestTransport: live ? null : upstream.request,
    transport: live
        ? null
        : (_, uri, recheck) async {
            recheck();
            _expect(
              uri.origin == 'https://ga-sycdn.kuwo.cn',
              'Unexpected media origin',
            );
            return NetworkReply(200, '', media: Uint8List.fromList([1, 2, 3]));
          },
  );
  final runtime = FlutterEvalRuntime(timeout: const Duration(seconds: 20));
  try {
    await runtime.initialize();
    final instance = await runtime.load(artifact, host);
    final search = SearchPageRequest('周杰伦', limit: 2);
    await _reject(() => instance.searchMusicPage(search));
    _expect(upstream.requests == 0, 'Search bypassed permission');
    host.network.grant(0);
    final page = (await instance.searchMusicPage(search)).tracks;
    _expect(page.items.length == 2, 'Expected two search results');
    final cursor = page.nextCursor!;
    final requests = upstream.requests;
    await _reject(
      () => instance.searchMusicPage(
        SearchPageRequest('其他', limit: 2, cursor: cursor),
      ),
    );
    _expect(upstream.requests == requests, 'Reused cursor reached upstream');
    final next = (await instance.searchMusicPage(
      SearchPageRequest(search.query, limit: 2, cursor: cursor),
    )).tracks;
    _expect(
      next.items.isNotEmpty &&
          next.items.first.ref.id != page.items.first.ref.id,
      'Search did not advance to another page',
    );
    if (!live) _expect(next.nextCursor == null, 'Short final song page');
    final track = page.items.first.ref;
    final detail = await instance.queryTracks(CatalogQuery(item: track));
    _expect(detail.items.single.ref.id == track.id, 'Wrong track detail');
    final artists = await instance.queryArtists(
      const CatalogQuery(text: '周杰伦', limit: 2),
    );
    final artist = artists.items.firstWhere((item) => item.title == '周杰伦').ref;
    final artistDetails = await instance.queryArtists(
      CatalogQuery(item: artist),
    );
    _expect(
      artistDetails.items.single.ref.id == artist.id,
      'Wrong artist detail',
    );
    final artistTracks = await instance.queryTracks(
      CatalogQuery(parent: artist, limit: 2),
    );
    _expect(artistTracks.items.isNotEmpty, 'No artist tracks');
    final albums = await instance.queryAlbums(
      CatalogQuery(parent: artist, limit: 2),
    );
    final album = albums.items.first.ref;
    final albumDetails = await instance.queryAlbums(CatalogQuery(item: album));
    _expect(albumDetails.items.single.ref.id == album.id, 'Wrong album detail');
    final albumTracks = await instance.queryTracks(
      CatalogQuery(parent: album, limit: 2),
    );
    _expect(albumTracks.items.isNotEmpty, 'No album tracks');
    if (!live) {
      _expect(
        artistTracks.items.single.ref.id == track.id,
        'Wrong artist tracks',
      );
      _expect(
        albumTracks.items.single.album?.id == album.id,
        'Wrong album tracks',
      );
    }
    host.network.grant(1);
    final lyricsCalls = ExtensionLyricsCalls(instance);
    final candidates = await lyricsCalls.queryLyrics(
      LyricsQuery(
        kind: LyricsQueryKind.lookup,
        recording: LyricsRecording(identifiers: {'bodian': track.id}),
      ),
    );
    _expect(candidates.single.id == track.id, 'Wrong lyric candidate');
    final lyrics = await lyricsCalls.fetchLyrics(track.id);
    final lines = const LineSplitter().convert(lyrics?.text ?? '');
    _expect(lines.isNotEmpty, 'No lyrics');
    if (!live) {
      _expect(
        lyrics?.format == 'yrc' && lines.single == '[1000,30](1020,10,0)晴天',
        'Wrong absolute timing in lyrics',
      );
    }
    host.network.grant(2);
    final playable = await instance.resolveTrack(track);
    _expect(playable.kind == PlaybackKind.preview, 'Expected visitor preview');
    await _reject(() => host.network.loadAudio(playable.url).bytes);
    host.network.grant(3);
    final audio = await host.network.loadAudio(playable.url).bytes;
    _expect(audio.isNotEmpty, 'No preview bytes');
    if (!live) {
      upstream.preview = false;
      final full = await instance.resolveTrack(track);
      _expect(full.kind == PlaybackKind.fullTrack, 'Wrong full track type');
    }

    host.network.grant(4);
    final flow = ExtensionQrLogin(instance, account);
    final challenge = await flow.start();
    _expect(
      Uri.parse(challenge.url).origin == 'https://bodian-oia.kuwo.cn',
      'Wrong QR origin',
    );
    _expect(await flow.poll() == QrLoginStatus.waiting, 'Expected QR waiting');
    _expect(
      !account.signedIn && sessions.values.isEmpty,
      'Unexpected saved account',
    );
    if (live) {
      await flow.cancel();
      stdout.writeln(
        'Live direct: search (${page.items.length} results), track details, artist and album catalogs, '
        '${lyrics?.format} lyrics (${lines.length} lines), preview '
        '(${audio.length} bytes), QR waiting and cancellation',
      );
    } else {
      host.network.grant(5);
      upstream.qrStatus = 3;
      _expect(
        await flow.poll() == QrLoginStatus.scanned,
        'Expected scanned without credentials',
      );
      _expect(!account.signedIn, 'Saved unconfirmed account');
      upstream.confirmed = true;
      _expect(
        await flow.poll() == QrLoginStatus.confirmed,
        'Expected QR confirmation',
      );
      _expect(
        account.userId == '41' && sessions.values.isNotEmpty,
        'Wrong host account',
      );
      _expect(
        (await instance.currentUser()).id == '41',
        'Wrong extension profile',
      );
      await account.signOut();
      await _reject(instance.currentUser);
      _expect(sessions.values.isEmpty, 'Credentials remain after sign-out');
      final expires = ExtensionQrLogin(instance, account);
      await expires.start();
      upstream.qrStatus = 2;
      _expect(
        await expires.poll() == QrLoginStatus.expired,
        'Expected QR expiry',
      );
      stdout.writeln('Signed direct extension fixture passed');
    }
  } finally {
    await runtime.dispose();
    host.close();
  }
}

Future<ExtensionArtifact> _fixtureArtifact() async {
  final staged = await Directory.systemTemp.createTemp('bodian_fixture_');
  late final ExtensionSources sources;
  try {
    await stageDirectSources(
      Directory.fromUri(Platform.script.resolve('../direct_source/')),
      staged,
    );
    sources = await analyzeExtension(staged);
  } finally {
    await staged.delete(recursive: true);
  }
  final key = await Ed25519().newKeyPair();
  return ExtensionArtifact.verify(
    await signExtension(
      sources.config,
      sources.entrySource,
      key,
      iconBytes: sources.iconBytes,
    ),
    await key.extractPublicKey(),
  );
}

class _Bodian {
  int requests = 0, qrStatus = 1;
  bool confirmed = false, preview = true;
  static const _song = {
    'id': 41,
    'songName': '晴天',
    'artist': '周杰伦',
    'albumId': 81,
    'duration': 269,
  };
  static const _artist = {'artistId': 71, 'name': '周杰伦'};
  static const _album = {'albumId': 81, 'name': '叶惠美'};

  Future<NetworkReply> request(
    String method,
    Uri uri,
    Map<String, String> headers,
    String? body,
    void Function() recheck,
  ) async {
    recheck();
    requests++;
    final query = Map<String, String>.from(uri.queryParameters);
    _expect(
      query['uid'] == '-1' && query['token'] == '' && headers['plat'] == 'win',
      'Expected Bodian visitor metadata',
    );
    final path = uri.path;
    if (path.startsWith('/api/play/') || path.startsWith('/api/ucenter/')) {
      final sign = query.remove('sign');
      final expected = bodianSignature(
        path,
        query,
        body ?? '',
        (text) => md5.convert(utf8.encode(text)).toString(),
      );
      _expect(
        query['timestamp'] != null && sign == expected,
        'Wrong signature for $path',
      );
    }
    switch (path) {
      case '/api/search/music/list':
        _expect(query['keyword'] == '周杰伦', 'Keyword encoding');
        return _ok({
          'resultList': query['pn'] == '0'
              ? [
                  _song,
                  {..._song, 'id': 42},
                ]
              : [
                  {..._song, 'id': 43},
                ],
          'total': query['pn'] == '0' ? 2 : 1,
        });
      case '/api/search/artist/list':
        return _ok({
          'resultList': [_artist],
        });
      case '/api/service/artist/71':
        return _ok({'artistInfo': _artist});
      case '/api/service/album/81':
        return _ok({'albumInfo': _album});
      case '/api/service/artist/music/71':
      case '/api/service/album/music/81':
        _expect(query['pn'] == '1', 'Catalog page numbering');
        return _ok({
          'resultList': [_song],
        });
      case '/api/service/artist/album/71':
        return _ok({
          'resultList': [_album],
        });
      case '/api/service/music/info':
        _expect(query['musicId'] == '41', 'Wrong exact ID');
        return _ok(_song);
      case '/mobi.s':
        _expect(
          uri.host == bodianLyricsHost &&
              query['q'] == bodianLyricsQuery('41')['q'],
          'Wrong lyric query',
        );
        return _ok({
          'content': base64Encode(utf8.encode('[00:01.00]<30,10>晴天')),
        });
      case '/api/play/music/v2/checkRight':
        _expect(
          method == 'GET' && body == '{"musicId":41,"freeSign":""}',
          'Wrong rights body',
        );
        return _ok(
          preview
              ? {
                  'status': 3,
                  'audition': {'https': 'https://ga-sycdn.kuwo.cn/preview.mp3'},
                }
              : {'status': 1},
        );
      case '/api/play/music/v2/audioUrl':
        _expect(
          method == 'GET' && (jsonDecode(body!) as Map)['musicId'] == 41,
          'Wrong audio body',
        );
        return _ok({'audioHttpsUrl': 'https://ga-sycdn.kuwo.cn/full.mp3'});
      case '/api/ucenter/login/qrCode':
        return _ok({'qrCode': 'fixture'});
      case '/api/ucenter/login/qrCodeStatus':
        _expect(query['qrCode'] == 'fixture', 'Wrong QR key');
        return _ok({'status': qrStatus});
      case '/api/ucenter/users/login':
        _expect(
          method == 'POST' && body == '{"authType":10,"qrCode":"fixture"}',
          'Wrong credential exchange body',
        );
        return confirmed
            ? _ok({
                'token': 'fixture-token',
                'userInfo': {'id': 41, 'nickname': 'Fixture'},
              })
            : const NetworkReply(200, '{"code":11027}');
      default:
        throw StateError('Unexpected path: $path');
    }
  }

  NetworkReply _ok(Map<String, Object?> data) =>
      NetworkReply(200, jsonEncode({'code': 200, 'data': data}));
}

class _Sessions implements ExtensionSessionStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

Future<void> _reject(Future<Object?> Function() operation) async {
  try {
    await operation();
  } catch (_) {
    return;
  }
  throw StateError('Operation was unexpectedly allowed');
}

void _expect(bool condition, String description) {
  if (!condition) throw StateError(description);
}
