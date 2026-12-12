import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:musaic_sdk/musaic_sdk.dart';
import 'package:musaic_sdk/provider_support.dart';
import 'package:pointycastle/export.dart';

export 'package:musaic_sdk/musaic_sdk.dart';

part 'src/catalog.dart';
part 'src/gateway.dart';
part 'src/library.dart';

/// KuGou lite-client operations translated from Folia-rust.
final class KugouSdk extends MusicProvider {
  KugouSdk(MusicSdk sdk)
    : _client = _Gateway(sdk),
      super(sdk, id: 'kugou', displayName: '酷狗音乐');

  final _Gateway _client;
  String? _loginKey;
  int _loginGeneration = 0;
  final Map<String, bool> _anonymous = {};

  @override
  Future<ProviderCapabilities> capabilities() async =>
      const ProviderCapabilities(
        artistSearch: true,
        artists: true,
        albums: true,
        dailySongs: true,
        audioQualities: [
          AudioQuality.standard,
          AudioQuality.high,
          AudioQuality.lossless,
          AudioQuality.hires,
        ],
      );

  @override
  Future<List<LoginMethod>> loginMethods() async => const [
    LoginMethod(id: 'qr', labelKey: 'login.qr'),
  ];

  @override
  Future<LoginChallenge> beginLogin({String method = ''}) async {
    if (method.isNotEmpty && method != 'qr')
      unsupported('KuGou login method $method');
    final generation = ++_loginGeneration;
    _loginKey = null;
    final reply = await _client.call(
      '/v2/qrcode',
      base: 'https://login-user.kugou.com',
      web: true,
      params: {
        'appid': '1001',
        'type': '1',
        'plat': '4',
        'srcappid': _sourceAppId,
        'qrcode_txt':
            'https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=$_appid&',
      },
    );
    final key = _text(_data(reply), ['qrcode', 'qrkey', 'key', 'ticket']);
    if (key == null)
      throw const MusicSdkException(
        'invalidResponse',
        'KuGou QR key is missing',
      );
    if (generation != _loginGeneration)
      throw const MusicSdkException('cancelled', 'KuGou login was superseded');
    _loginKey = key;
    return LoginChallenge(
      key: key,
      qrUrl: Uri.https('h5.kugou.com', '/apps/loginQRCode/html/index.html', {
        'qrcode': key,
      }),
    );
  }

  @override
  Future<LoginResult> checkLogin(String key) async {
    if (_loginKey != key) return const LoginResult(status: LoginStatus.expired);
    final generation = _loginGeneration;
    final reply = await _client.call(
      '/v2/get_userinfo_qrcode',
      base: 'https://login-user.kugou.com',
      web: true,
      acceptStatusZero: true,
      params: {
        'plat': '4',
        'appid': _appid,
        'srcappid': _sourceAppId,
        'qrcode': key,
      },
    );
    if (generation != _loginGeneration || _loginKey != key) {
      return const LoginResult(status: LoginStatus.expired);
    }
    final data = obj(_data(reply));
    final status = integer(data['status']) ?? integer(reply['status']) ?? -1;
    final token = str(data['token']);
    switch (status) {
      case 0:
        _loginKey = null;
        return const LoginResult(status: LoginStatus.expired);
      case 1:
        return const LoginResult(status: LoginStatus.waiting);
      case 2 || 3:
        return const LoginResult(status: LoginStatus.scanned);
      case _:
        final userId = _text(data, ['userid', 'user_id']);
        if (token != null && userId != null && userId != '0') {
          _client.token = token;
          _client.userId = userId;
          _client.dfid = str(data['dfid']) ?? _client.dfid;
          _anonymous.clear();
          _loginKey = null;
          return const LoginResult(status: LoginStatus.confirmed);
        }
        _loginKey = null;
        return LoginResult(
          status: LoginStatus.failed,
          code: status,
          message:
              _text(data, ['message', 'msg', 'error']) ??
              'KuGou did not return login credentials',
        );
    }
  }

  @override
  Future<void> cancelLogin() async {
    _loginGeneration++;
    _loginKey = null;
  }

  @override
  Future<Account?> account() async {
    if (!_client.signedIn) return null;
    final visit = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final token = _client.token!;
    final user = _client.userId!;
    final p = _rsa(
      jsonEncode({'token': token, 'clienttime': visit}),
      padded: false,
    ).toUpperCase();
    try {
      final reply = await _client.call(
        '/v3/get_my_info',
        router: 'usercenter.kugou.com',
        params: {'plat': '1'},
        body: {
          'visit_time': visit,
          'usertype': 1,
          'p': p,
          'userid': int.tryParse(user) ?? 0,
        },
      );
      final data = obj(_data(reply));
      final profile = obj(
        data['user_info'] ?? data['userinfo'] ?? data['profile'] ?? data,
      );
      final name = _text(profile, [
        'nickname',
        'nick_name',
        'username',
        'name',
      ]);
      final vip =
          profile['vip_type'] ?? profile['vipType'] ?? profile['is_vip'];
      return name == null
          ? null
          : Account(
              id: user,
              nickname: name,
              avatarUrl: _cover(profile) ?? _text(profile, ['avatar', 'pic']),
              vip: vip == true || (integer(vip) ?? 0) > 0,
            );
    } on MusicSdkException catch (error) {
      if (error.code == 'signedOut') return null;
      rethrow;
    }
  }

  @override
  Future<void> logout() async {
    await cancelLogin();
    _client.token = null;
    _client.userId = null;
    _anonymous.clear();
    await super.logout();
  }

  @override
  JsonObject? exportSession() => !_client.signedIn
      ? null
      : {
          'guid': _client.guid,
          'mid': _client.mid,
          'dfid': _client.dfid,
          'token': _client.token,
          'userid': _client.userId,
        };

  @override
  void importSession(JsonObject session) {
    final guid = str(session['guid']);
    final token = str(session['token']);
    final user = str(session['userid']);
    if (guid == null ||
        token == null ||
        user == null ||
        !RegExp(r'^[0-9a-f]{32}$', caseSensitive: false).hasMatch(guid) ||
        user == '0' ||
        int.tryParse(user) == null) {
      throw const MusicSdkException('invalidSession', 'Invalid KuGou session');
    }
    _client.guid = guid;
    _client.token = token;
    _client.userId = user;
    _client.dfid = str(session['dfid']);
    _anonymous.clear();
  }

  @override
  Future<Page<Track>> search(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    final keyword = query.trim();
    limit = limit.clamp(1, 100);
    offset = max(0, offset);
    if (keyword.isEmpty) return Page(items: [], nextOffset: offset);
    final page = offset ~/ limit + 1;
    if (_client.signedIn && (offset == 0 || _anonymous[keyword] != true)) {
      final reply = await _client.call(
        '/v3/search/song',
        router: 'complexsearch.kugou.com',
        params: {
          'albumhide': '0',
          'iscorrection': '1',
          'keyword': keyword,
          'nocollect': '0',
          'page': '$page',
          'pagesize': '$limit',
          'platform': 'AndroidFilter',
        },
      );
      if (_rows(reply).isNotEmpty || offset > 0) {
        _anonymous.remove(keyword);
        return _page(reply, limit, offset, _track);
      }
      _anonymous[keyword] = true;
      if (_anonymous.length > 100) _anonymous.remove(_anonymous.keys.first);
    }
    final ms = DateTime.now().millisecondsSinceEpoch;
    final mid = _digest('$ms');
    final params = <String, String>{
      'sorttype': '0',
      'keyword': keyword.split(' - ').first.trim(),
      'pagesize': '$limit',
      'page': '$page',
      'userid': '0',
      'appid': _appid,
      'token': '',
      'clienttime': '${ms ~/ 1000}',
      'iscorrection': '1',
      'uuid': '-',
      'mid': mid,
      'dfid': '-',
      'clientver': '11070',
      'platform': 'AndroidFilter',
    };
    params['signature'] = _signature(params, '', false);
    final reply = obj(
      await sdk.getJson(
        Uri.https('complexsearch.kugou.com', '/v2/search/song', params),
        headers: {
          'user-agent': 'Android14-1070-11070-201-0-SearchSong-wifi',
          'kg-rec': '1',
          'kg-rc': '1',
          'kg-clienttimems': '$ms',
          'mid': mid,
          'x-router': 'complexsearch.kugou.com',
        },
      ),
    );
    final code = integer(reply['error_code']);
    if (code != null && code != 0 && code != 200) throw platformError(code);
    return _page(reply, limit, offset, _track);
  }

  @override
  Future<AudioSource> audioSource(
    Track track, {
    AudioQuality quality = AudioQuality.high,
  }) async {
    requireTrack(track);
    final key = _songKey(track.id);
    const tiers = [
      ('128', AudioQuality.standard),
      ('320', AudioQuality.high),
      ('flac', AudioQuality.lossless),
      ('high', AudioQuality.hires),
    ];
    MusicSdkException? failure;
    for (final (code, level) in tiers.reversed.where(
      (tier) => tier.$2.index <= quality.index,
    )) {
      final hasIds = key.album.isNotEmpty || key.audio.isNotEmpty;
      for (final includeIds in [if (hasIds) true, false]) {
        try {
          final reply = await _client.call(
            '/v5/url',
            router: 'trackercdn.kugou.com',
            keyed: true,
            params: {
              'album_id': includeIds && key.album.isNotEmpty ? key.album : '0',
              'album_audio_id': includeIds && key.audio.isNotEmpty
                  ? key.audio
                  : '0',
              'hash': key.hash.toLowerCase(),
              'quality': code,
              'area_code': '1',
              'ssa_flag': 'is_fromtrack',
              'version': '11430',
              'page_id': '967177915',
              'behavior': 'play',
              'pid': '411',
              'cmd': '26',
              'pidversion': '3001',
              'IsFreePart': '0',
              'ppage_id': '356753938,823673182,967485191',
              'cdnBackup': '1',
              'module': '',
              'clientver': '11430',
            },
          );
          final data = _data(reply);
          final entry = obj(data is List ? data.firstOrNull : data);
          final url = _audioUrl(
            entry['play_url'] ?? entry['playUrl'] ?? entry['url'],
          );
          if (url != null) return _audio(url, level);
        } on MusicSdkException catch (error) {
          if (error.code == 'signedOut') rethrow;
          failure ??= error;
        }
      }
    }

    try {
      final reply = obj(
        await sdk.getJson(
          Uri.https('m.kugou.com', '/app/i/getSongInfo.php', {
            'cmd': 'playInfo',
            'hash': key.hash,
          }),
          headers: {
            'user-agent':
                'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/124.0.0.0 Mobile Safari/537.36',
          },
        ),
      );
      final data = obj(_data(reply));
      final url = _audioUrl(
        reply['url'] ??
            reply['backup_url'] ??
            data['url'] ??
            data['backup_url'],
      );
      if (url != null) return _audio(url, AudioQuality.standard);
    } on MusicSdkException catch (error) {
      failure ??= error;
    }
    if (failure != null && failure.code != 'platform') throw failure;
    throw const MusicSdkException(
      'unavailable',
      'KuGou returned no playable resource',
    );
  }

  @override
  Future<Lyrics?> lyrics(String songId) async {
    final key = _songKey(songId);
    final search = await _client.call(
      '/v1/search',
      base: 'https://lyrics.kugou.com',
      bare: true,
      params: {
        'album_audio_id': key.audio.isEmpty ? '0' : key.audio,
        'appid': _appid,
        'clientver': _clientVer,
        'duration': '0',
        'hash': key.hash,
        'keyword': '',
        'lrctxt': '1',
        'man': 'no',
      },
    );
    final row = obj(arr(search['candidates']).firstOrNull);
    final lyricId = str(row['id']);
    final accessKey = str(row['accesskey']);
    if (lyricId == null || accessKey == null) return null;
    final reply = await _client.call(
      '/download',
      base: 'https://lyrics.kugou.com',
      params: {
        'ver': '1',
        'client': 'android',
        'id': lyricId,
        'accesskey': accessKey,
        'fmt': 'krc',
        'charset': 'utf8',
      },
    );
    final encoded = str(reply['content']);
    if (encoded == null) return null;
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
    final bytes = base64Decode(encoded);
    final isPlain = (integer(reply['contenttype']) ?? 0) != 0;
    if (!isPlain && bytes.length < 4) {
      throw const MusicSdkException(
        'invalidResponse',
        'Missing KuGou KRC header',
      );
    }
    final decoded = isPlain
        ? bytes
        : zlib.decode([
            for (var i = 4; i < bytes.length; i++)
              bytes[i] ^ mask[(i - 4) % mask.length],
          ]);
    final parsed = parseLyrics(utf8.decode(decoded, allowMalformed: true));
    if (parsed == null) return null;
    bool notice(String line) => line.contains('纯音乐') || line.contains('没有填词');
    final lines = parsed.lines.map((line) => line.text);
    final pure =
        lines.any(notice) &&
        lines.every(
          (line) =>
              notice(line) ||
              line.trim().isEmpty ||
              line.contains(':') ||
              line.contains('：'),
        );
    return pure ? null : parsed;
  }

  @override
  Future<List<ChorusRange>> chorusRanges(String songId) async {
    final hash = _songKey(songId).hash;
    final reply = await _client.call(
      '/v1/audio_climax/audio',
      base: 'https://expendablekmrcdn.kugou.com',
      params: {
        'data': jsonEncode([
          {'hash': hash},
        ]),
      },
    );
    return [
      for (final row in arr(reply['data']).map(obj))
        if ((integer(row['start_time']), integer(row['end_time'])) case (
          final start?,
          final end?,
        ) when end > start)
          ChorusRange(start: start / 1000, end: end / 1000),
    ];
  }

  @override
  Future<Page<Artist>> searchArtists(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    limit = limit.clamp(1, 100);
    offset = max(0, offset);
    if (query.trim().isEmpty) return Page(items: [], nextOffset: offset);
    final reply = await _client.call(
      '/v1/search/author',
      router: 'complexsearch.kugou.com',
      params: {
        'keyword': query,
        'page': '${offset ~/ limit + 1}',
        'pagesize': '$limit',
        'platform': 'AndroidFilter',
        'albumhide': '0',
        'iscorrection': '1',
        'nocollect': '0',
      },
    );
    return _page(reply, limit, offset, _artist);
  }

  @override
  Future<Artist> artist(String artistId) async {
    final reply = await _client.call(
      '/kmr/v3/author',
      router: 'openapi.kugou.com',
      extraHeaders: {'kg-tid': '36'},
      body: {'author_id': artistId},
    );
    return _artist(_data(reply)) ??
        (throw const MusicSdkException(
          'invalidResponse',
          'KuGou artist is missing',
        ));
  }

  @override
  Future<Page<Track>> artistTracks(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) async {
    limit = limit.clamp(1, 100);
    offset = max(0, offset);
    final time = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final reply = await _client.call(
      '/kmr/v1/audio_group/author',
      base: 'https://openapi.kugou.com',
      router: 'openapi.kugou.com',
      extraHeaders: {'kg-tid': '220'},
      body: {
        'appid': _appid,
        'clientver': _clientVer,
        'mid': _client.mid,
        'clienttime': time,
        'key': _paramsKey('$time'),
        'author_id': artistId,
        'pagesize': limit,
        'page': offset ~/ limit + 1,
        'sort': 1,
        'area_code': 'all',
      },
    );
    return _page(reply, limit, offset, _track);
  }

  @override
  Future<Page<Collection>> artistAlbums(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) async {
    limit = limit.clamp(1, 100);
    offset = max(0, offset);
    final reply = await _client.call(
      '/kmr/v1/author/albums',
      router: 'openapi.kugou.com',
      extraHeaders: {'kg-tid': '36'},
      body: {
        'author_id': artistId,
        'pagesize': limit,
        'page': offset ~/ limit + 1,
        'sort': 1,
        'category': 1,
        'area_code': 'all',
      },
    );
    return _page(
      reply,
      limit,
      offset,
      (row) => _collection(row, CollectionKind.album),
    );
  }

  Future<Object?> _albumInfo(String id) async {
    final reply = await _client.call(
      '/kmr/v2/albums',
      router: 'openapi.kugou.com',
      extraHeaders: {'kg-tid': '255'},
      body: {
        'data': [
          {'album_id': id},
        ],
        'is_buy': 0,
        'fields':
            'album_id,album_name,publish_date,sizable_cover,intro,language,is_publish,heat,type,quality,authors,exclusive,author_name,trans_param',
      },
    );
    return _rows(reply).firstOrNull;
  }

  @override
  Future<Collection> album(String albumId) async =>
      _collection(await _albumInfo(albumId), CollectionKind.album) ??
      (throw const MusicSdkException(
        'invalidResponse',
        'KuGou album is missing',
      ));

  /// Uses the platform's album-audio ID to verify the exact search recording.
  /// Hash-only references can still resolve lyrics and playback.
  Future<Track?> trackDetails(String songId) async {
    final key = _songKey(songId);
    final audioId = int.tryParse(key.audio);
    if (audioId == null || audioId <= 0) return null;
    final metadata = await _audioMetadata(audioId);
    if (!_matchesAudioHash(metadata, key.hash)) return null;
    final resolved = _track(metadata);
    if (resolved == null ||
        (key.album.isNotEmpty && resolved.albumId != key.album)) {
      return null;
    }
    return Track.create(
      provider: id,
      id: songId,
      title: resolved.title,
      artist: resolved.artist,
      album: resolved.album,
      albumId: resolved.albumId,
      coverUrl: resolved.coverUrl,
      durationSeconds: resolved.durationSeconds,
      artists: resolved.artists,
      metadata: resolved.metadata,
    );
  }

  Future<Page<Track>> albumTracks(
    String albumId, {
    int limit = 20,
    int offset = 0,
  }) async {
    final size = limit.clamp(1, 100);
    final position = max(0, offset);
    final reply = await _albumPage(albumId, position ~/ size + 1, size);
    return _page(reply, size, position, _track);
  }

  Future<JsonObject> _albumPage(String id, int page, int size) => _client.call(
    '/v1/album_audio/lite',
    router: 'openapi.kugou.com',
    extraHeaders: {'kg-tid': '255'},
    body: {'album_id': id, 'is_buy': '', 'page': page, 'pagesize': size},
  );

  @override
  Future<TrackCatalog> trackCatalog(Track track) async {
    requireTrack(track);
    final key = _songKey(track.id);
    final hasCredits =
        (track.albumId?.isNotEmpty ?? false) &&
        track.artists.isNotEmpty &&
        track.artists.every((artist) => artist.id.isNotEmpty);
    if (hasCredits || key.audio.isEmpty) return super.trackCatalog(track);
    final audioId = int.tryParse(key.audio);
    if (audioId == null) {
      throw const MusicSdkException(
        'invalidArgument',
        'Invalid KuGou album audio ID',
      );
    }
    final metadata = await _audioMetadata(audioId);
    if (!_matchesAudioHash(metadata, key.hash)) {
      throw const MusicSdkException(
        'invalidResponse',
        'KuGou catalog song hash does not match',
      );
    }
    final resolved = _track(metadata);
    if (resolved == null) {
      throw const MusicSdkException(
        'invalidResponse',
        'KuGou catalog song is missing',
      );
    }
    return super.trackCatalog(resolved);
  }

  Future<Object?> _audioMetadata(int audioId) async {
    final reply = await _client.call(
      '/kmr/v2/audio',
      router: 'openapi.kugou.com',
      extraHeaders: {'kg-tid': '238'},
      body: {
        'data': [
          {'entity_id': audioId},
        ],
        'fields': 'album_info,authors.base,base,audio_info',
      },
    );
    return _rows(reply).firstOrNull;
  }

  bool _matchesAudioHash(Object? metadata, String expected) {
    final row = obj(metadata);
    final audio = obj(row['audio_info'] ?? row['audioInfo']);
    final hash = expected.toUpperCase();
    return [
      'hash',
      'FileHash',
      'fileHash',
      'hash_128',
      'hash128',
    ].any((field) => str(audio[field])?.toUpperCase() == hash);
  }

  @override
  Future<List<Collection>> userPlaylists(String userId) =>
      _ownCollections(CollectionKind.playlist);

  @override
  Future<List<Collection>> favoriteAlbums() =>
      _ownCollections(CollectionKind.album);

  void _requireCollection(Collection collection) {
    if (collection.provider != id) {
      throw const MusicSdkException(
        'invalidArgument',
        'Collection belongs to a different provider',
      );
    }
  }

  @override
  Future<CollectionDetail> collectionDetail(Collection collection) async {
    _requireCollection(collection);
    switch (collection.kind) {
      case CollectionKind.playlist:
        final id = collection.id;
        if (id.startsWith('card-')) {
          final card = int.tryParse(id.substring(5));
          if (card != null) {
            return CollectionDetail(
              tracks: await _cardSongs(card, _recommendationSize),
            );
          }
        }
        return _playlistDetail(id);
      case CollectionKind.album:
        return _albumDetail(collection.id);
      case CollectionKind.dailySongs:
        return CollectionDetail(tracks: await _dailySongs());
      case CollectionKind.personalFm:
        return CollectionDetail(tracks: await _personalFm());
    }
  }

  @override
  Future<void> setSubscribed(
    Collection collection, {
    required bool subscribed,
  }) async {
    _requireCollection(collection);
    await _saveCollection(collection, subscribed);
  }

  @override
  Future<RadioFeed> radioFeed({int limit = 20}) => _radio(limit);

  @override
  Uri sizedCover(Uri url, int size) {
    if (url.host != 'kgimg.com' &&
        url.host != 'kugou.com' &&
        !url.host.endsWith('.kgimg.com') &&
        !url.host.endsWith('.kugou.com')) {
      return url;
    }
    final parts = url.pathSegments.toList();
    final index = parts.indexOf('stdmusic') + 1;
    if (index <= 0 ||
        index >= parts.length - 1 ||
        !RegExp(r'^\d+$').hasMatch(parts[index])) {
      return url;
    }
    parts[index] = '$size';
    return url.replace(pathSegments: parts);
  }
}
