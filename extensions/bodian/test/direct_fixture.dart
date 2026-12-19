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

import '../../_public_catalog/test/artwork_fixture.dart';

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
    publisher: artifact.publisher!,
  );
  final upstream = _Bodian();
  final host = ExtensionHost(
    artifact,
    account: account,
    logger: (_, _) {},
    requestTransport: live ? null : upstream.request,
    accountTransport: live ? null : upstream.personal,
    transport: live
        ? null
        : (_, uri, recheck) async {
            recheck();
            _expect(
              uri.origin == 'https://stream.example.org' ||
                  uri.origin == 'https://image.example.org',
              'Unexpected media origin',
            );
            return NetworkReply(200, '', media: Uint8List.fromList([1, 2, 3]));
          },
  )..network.allowPublicMedia = true;
  final runtime = FlutterEvalRuntime(timeout: const Duration(seconds: 20));
  try {
    await runtime.initialize();
    final instance = await runtime.load(artifact, host);
    final search = SearchPageRequest('周杰伦', limit: 2);
    const home = CatalogQuery(text: '  ', limit: 2);
    await _reject(() => instance.queryTracks(home));
    await _reject(() => instance.searchMusicPage(search));
    _expect(upstream.requests == 0, 'Denied catalog reached upstream');
    host.network.grant(0);
    final songs = await instance.queryTracks(home);
    final albumsHome = await instance.queryAlbums(home);
    final artistsHome = await instance.queryArtists(home);
    final defaults = await instance.queryPlaylists(home);
    for (final page in [songs, albumsHome, artistsHome, defaults]) {
      _expect(page.items.isNotEmpty, 'Missing default catalog items');
    }
    if (!live) {
      _expect(
        upstream.requests == 2,
        'Default tabs should reuse the daily response',
      );
      final next = await instance.queryTracks(
        CatalogQuery(limit: 2, cursor: songs.nextCursor!),
      );
      _expect(
        next.items.single.ref.id == '43' && next.nextCursor == null,
        'Wrong default catalog next page',
      );
    }
    // The upstream playlist directory has no dedicated keyword search API.
    // Exercise its keyword filter with the deterministic catalog fixture.
    if (!live) {
      final lists = await instance.queryPlaylists(
        const CatalogQuery(text: '推荐', limit: 1),
      );
      final list = lists.items.single;
      _expect(
        list.ref.scope == ResourceScope.catalog &&
            list.extra['artwork'] != null,
        'Public playlist',
      );
      await verifyRenewal(instance, list);
      final moreLists = await instance.queryPlaylists(
        CatalogQuery(text: '推荐', limit: 1, cursor: lists.nextCursor!),
      );
      _expect(
        moreLists.items.single.ref.id != list.ref.id,
        'Playlist page repeated',
      );
      host.network.grant(5);
      final contents = await instance.queryTracks(
        CatalogQuery(parent: list.ref),
      );
      host.network.revoke(5);
      _expect(contents.items.isNotEmpty, 'Empty public playlist');
    }
    final page = (await instance.searchMusicPage(search)).tracks;
    final matchingAlbums = await instance.queryAlbums(
      const CatalogQuery(text: '周杰伦', limit: 2),
    );
    _expect(matchingAlbums.items.isNotEmpty, 'Missing albums for keyword');
    if (!live)
      _expect(
        matchingAlbums.items.single.ref.id == '81',
        'Repeated album in search results',
      );
    final beforeClear = upstream.requests;
    final restored = await instance.queryTracks(home);
    _expect(
      restored.items.first.ref.id == songs.items.first.ref.id,
      'Clearing search must restore default catalog',
    );
    _expect(
      upstream.requests == beforeClear,
      'Clearing search reloaded default catalog',
    );
    _expect(page.items.length == 2, 'Expected two search results');
    final artwork = ArtworkReference.fromWire(
      'bodian',
      page.items.first.extra['artwork'],
    ).url;
    if (!live) await verifyRenewal(instance, page.items.first);
    _expect(
      !host.network.permits('GET', artwork),
      'Guest may not read a cover',
    );
    _expect(
      (await host.network.loadArtwork(artwork)).isNotEmpty,
      'Missing cover',
    );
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
    _expect(
      !host.network.permits('GET', playable.url),
      'Guest may not read audio',
    );
    final audio = await host.network.loadAudio(playable.url).bytes;
    _expect(audio.isNotEmpty, 'No preview bytes');
    if (!live) {
      upstream.preview = false;
      final full = await instance.resolveTrack(track);
      _expect(full.kind == PlaybackKind.fullTrack, 'Wrong full track type');
    }

    host.network.grant(3);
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
      host.network.grant(4);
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
      // Opening details after confirmation must not depend on the login instance.
      final reopened = await ExtensionAccount.open(
        artifact.config.id,
        artifact.config.account!,
        _Sessions()..values.addAll(sessions.values),
        (_, _) => throw StateError('Unexpected browser login'),
        publisher: artifact.publisher!,
      );
      final details = ExtensionHost(
        artifact,
        account: reopened,
        logger: (_, _) {},
      );
      try {
        final fresh = await runtime.load(artifact, details);
        final user = reopened.savedUser!;
        _expect(
          await details.call('protocolDevice', '') ==
              await host.call('protocolDevice', ''),
          'Protocol device changed after reopening',
        );
        _expect(
          user.id == '41' &&
              user.name == 'Fixture' &&
              user.avatarUrl == 'https://image.example.org/avatar?id=41',
          'Missing profile after reopening details',
        );
        await runtime.unload(fresh);
      } finally {
        details.close();
      }
      final support = instance.config.capabilities.favoriteKinds;
      _expect(
        support.length == 3 &&
            support.every(
              (s) =>
                  s.showOnCanvas &&
                  s.canWrite == (s.kind == MusicResourceKind.track),
            ),
        'Expected writable song favorites',
      );
      Future<Page<CatalogItem>> favorites(
        MusicResourceKind kind, {
        String? cursor,
      }) =>
          instance.queryFavorites(kind, CatalogQuery(limit: 1, cursor: cursor));
      await _reject(() => favorites(MusicResourceKind.track));
      host.network.grant(5);
      final liked = await favorites(MusicResourceKind.track);
      _expect(
        (liked.items.single as Track).title == '晴天',
        'Missing liked track',
      );
      final nextLiked = await favorites(
        MusicResourceKind.track,
        cursor: liked.nextCursor!,
      );
      _expect(
        nextLiked.items.single.ref.id == '42' && nextLiked.nextCursor == null,
        'Liked track pagination',
      );
      final track = liked.items.single.ref;
      final other = ResourceId(
        'bodian',
        MusicResourceKind.track,
        '43',
        scope: ResourceScope.catalog,
      );
      _expect(await instance.isFavorite(track), 'Missing favorite state');
      _expect(!await instance.isFavorite(other), 'Unexpected favorite state');
      await _reject(() => instance.setFavorite(other, true));
      host.network.grant(6);
      await instance.setFavorite(other, true);
      _expect(await instance.isFavorite(other), 'Song not favorited');
      await instance.setFavorite(other, false);
      _expect(!await instance.isFavorite(other), 'Song not unfavorited');
      final saved = await favorites(MusicResourceKind.album);
      _expect(
        (saved.items.single as Album).title == '叶惠美',
        'Missing saved album after non-album rows',
      );
      _expect(
        (await instance.queryTracks(
          CatalogQuery(parent: saved.items.single.ref),
        )).items.isNotEmpty,
        'Cannot open saved album',
      );
      final beforePlaylists = upstream.personalPaths.length;
      final created = await favorites(MusicResourceKind.playlist);
      _expect(
        upstream.personalPaths.skip(beforePlaylists).join(',') ==
            '/api/service/playlist/userCreate',
        'First page fetched all saved playlists',
      );
      final mine = created.items.single;
      _expect(
        mine.ref.scope == ResourceScope.account &&
            (mine as Playlist).title == '自建歌单' &&
            mine.extra['artwork'] == 'https://image.example.org/private/555',
        'Missing created playlist',
      );
      final beforeSaved = upstream.personalPaths.length;
      final collected = await favorites(
        MusicResourceKind.playlist,
        cursor: created.nextCursor!,
      );
      _expect(
        collected.items.single.ref.id == '4-82' && collected.nextCursor != null,
        'Mixed playlist and album',
      );
      _expect(
        upstream.personalPaths.skip(beforeSaved).join(',') ==
            '/api/service/collect/4/list',
        'Saved page fetched owned playlists again',
      );
      final tail = await favorites(
        MusicResourceKind.playlist,
        cursor: collected.nextCursor,
      );
      _expect(
        tail.items.isEmpty && tail.nextCursor == null,
        'Filtered album page must finish the playlist traversal',
      );
      final exact = await instance.queryPlaylists(CatalogQuery(item: mine.ref));
      _expect(
        exact.items.single.ref.id == mine.ref.id,
        'Exact private playlist',
      );
      _expect(
        (await instance.queryTracks(
              CatalogQuery(parent: mine.ref),
            )).items.single.ref.id ==
            '41',
        'Missing created playlist tracks',
      );
      for (final empty in [<String, Object?>{}, <Object?>[]]) {
        upstream.collection = empty;
        final page = await favorites(MusicResourceKind.album);
        _expect(
          page.items.isEmpty && page.nextCursor == null,
          'Empty saved albums',
        );
      }
      upstream.collection = {'total': 1};
      await _reject(() => favorites(MusicResourceKind.album));
      upstream.collection = {'total': 2, 'playLists': []};
      await _reject(() => favorites(MusicResourceKind.album));
      _expect(account.savedUser?.id == '41', 'Wrong profile');
      await account.signOut();
      await _reject(() => instance.queryTracks(CatalogQuery(parent: mine.ref)));
      await _reject(() => favorites(MusicResourceKind.track));
      _expect(account.savedUser == null, 'Stale profile after logout');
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
  final personalPaths = <String>[];
  bool confirmed = false, preview = true;
  Object? collection;
  final likedIds = <int>[41, 42];
  static const _song = {
    'id': 41,
    'songName': '晴天',
    'artist': '周杰伦',
    'albumId': 81,
    'album': '叶惠美',
    'albumPic': 'http://image.example.org/art/41?size=700',
    'duration': 269,
  };
  static const _artist = {'artistId': 71, 'name': '周杰伦'};
  static const _album = {'albumId': 81, 'name': '叶惠美'};

  Future<NetworkReply> personal(
    String method,
    Uri uri,
    Map<String, String> headers,
    String? body,
    void Function() recheck,
  ) async {
    recheck();
    personalPaths.add(uri.path);
    final query = uri.queryParameters;
    _expect(
      headers['token'] == 'fixture-token' &&
          query['token'] == 'fixture-token' &&
          query['uid'] == '41',
      'Missing signed-in account',
    );
    if (method == 'POST') {
      _expect(
        uri.path == '/api/service/playlist/music' ||
            uri.path == '/api/service/playlist/music/delete',
        'Unexpected write path',
      );
      final params = Map<String, String>.from(query)..remove('sign');
      _expect(
        params.keys.toSet().length == 3 && params.containsKey('timestamp'),
        'Unexpected signed parameters',
      );
      _expect(
        query['sign'] ==
            bodianSignature(
              uri.path,
              params,
              body!,
              (value) => md5.convert(utf8.encode(value)).toString(),
            ),
        'Invalid authenticated signature',
      );
      final data = jsonDecode(body);
      _expect(
        data['playListId'] == 391 && (data['musicIdList'] as List).single == 43,
        'Wrong mutation target',
      );
      if (uri.path.endsWith('/delete')) {
        likedIds.remove(43);
      } else {
        likedIds.add(43);
      }
      return _ok({});
    }
    _expect(
      method == 'GET' &&
          body == null &&
          query['userId'] == '41' &&
          query['fromUid'] == '41',
      'Wrong read request',
    );
    final first = query['pn'] == '1';
    switch (uri.path) {
      case '/api/service/playlist/userCreate':
        return _ok({
          'playLists': [
            {
              'id': 555,
              'name': '自建歌单',
              'musicCount': 1,
              'pic': 'https://image.example.org/private/555',
            },
          ],
        });
      case '/api/service/playlist/555/musicList':
        _expect(query['source'] == '5', 'Wrong playlist source');
        return _ok({
          'list': [_song],
          'total': 1,
        });
      case '/api/service/playlist/fond':
        return _ok({'id': 391, 'sourceType': 5});
      case '/api/service/playlist/391/musicList':
        _expect(query['source'] == '5', 'Incorrect liked source');
        return _ok({
          'list': [
            for (final id
                in likedIds
                    .skip(
                      (int.parse(query['pn']!) - 1) * int.parse(query['rn']!),
                    )
                    .take(int.parse(query['rn']!)))
              {..._song, 'id': id},
          ],
          'total': likedIds.length,
        });
      case '/api/service/collect/4/list':
        if (collection != null) return _ok(collection!);
        return _ok({
          'playLists': [
            first
                ? {'sourceType': 4, 'id': 82, 'name': 'Playlist'}
                : {..._album, 'sourceType': 6},
          ],
          'total': 2,
        });
      default:
        throw StateError('Unexpected private path');
    }
  }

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
      case '/api/service/finds/playlist':
        const playlist = {
          'id': 301,
          'name': '推荐',
          'pic': 'https://image.example.org/list/301',
        };
        return _ok({
          'lists': [
            {
              'playLists': [
                playlist,
                playlist,
                {...playlist, 'id': 302},
              ],
            },
          ],
        });
      case '/api/service/playlist/301/musicList':
        _expect(query['source'] == '4', 'Wrong public playlist source');
        return _ok({
          'list': [_song],
          'total': 1,
        });
      case '/api/service/home/aiPlaylistDetail':
        _expect(query['index'] == '0', 'Wrong recommendation list');
        const credit = {
          'id': 71,
          'name': '周杰伦',
          'pic': 'https://image.example.org/artist/71',
        };
        return _ok({
          'musicList': [
            {
              ..._song,
              'artists': [credit],
            },
            {
              ..._song,
              'id': 42,
              'artists': [
                credit,
                {'id': 72, 'name': '合唱歌手'},
              ],
            },
            {..._song, 'id': 43, 'albumId': 82, 'album': '七里香', 'artistId': 71},
          ],
        });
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
                  'audition': {
                    'https': 'https://stream.example.org/preview?id=41',
                  },
                }
              : {'status': 1},
        );
      case '/api/play/music/v2/audioUrl':
        _expect(
          method == 'GET' && (jsonDecode(body!) as Map)['musicId'] == 41,
          'Wrong audio body',
        );
        return _ok({'audioHttpsUrl': 'https://stream.example.org/full?id=41'});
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
                'userInfo': {
                  'id': 41,
                  'nickname': 'Fixture',
                  'headImg': 'http://image.example.org/avatar?id=41',
                },
              })
            : const NetworkReply(200, '{"code":11027}');
      default:
        throw StateError('Unexpected path: $path');
    }
  }

  NetworkReply _ok(Object data) =>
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
