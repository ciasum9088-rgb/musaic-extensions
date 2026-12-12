import 'dart:async';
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

part 'src/client.dart';
part 'src/app_login.dart';
part 'src/login.dart';
part 'src/catalog.dart';
part 'src/library.dart';
part 'src/qrc.dart';

/// QQ Music catalog, playback addresses and account operations.
final class QqMusicSdk extends MusicProvider with _QqLibrary {
  QqMusicSdk(MusicSdk sdk)
    : _client = _Client(sdk),
      super(sdk, id: 'qq', displayName: 'QQ 音乐');

  @override
  final _Client _client;
  final Set<String> _usedAnonymousSearch = {};
  ({String key, String method, String remoteId})? _login;
  _AppChannel? _app;
  int _round = 0;
  Future<LoginResult>? _poll;

  @override
  Future<ProviderCapabilities> capabilities() async =>
      const ProviderCapabilities(
        artistSearch: true,
        artists: true,
        albums: true,
        likes: true,
        playlistTrackMutations: true,
        createPlaylist: true,
        dailySongs: true,
        audioQualities: [
          AudioQuality.standard,
          AudioQuality.high,
          AudioQuality.lossless,
        ],
      );

  @override
  Future<List<LoginMethod>> loginMethods() async => const [
    LoginMethod(id: 'qqmusic', labelKey: 'home.qqLoginMethodQqMusic'),
    LoginMethod(id: 'qq', labelKey: 'home.qqLoginMethodQq'),
    LoginMethod(id: 'wechat', labelKey: 'home.qqLoginMethodWechat'),
  ];

  @override
  Future<LoginChallenge> beginLogin({String method = ''}) async {
    method = method.isEmpty ? 'qqmusic' : method;
    if (method != 'qqmusic' && method != 'qq' && method != 'wechat')
      unsupported('QQ Music login method $method');
    final round = ++_round;
    _login = null;
    _poll = null;
    await _closeApp();
    final String remoteId;
    final List<int> image;
    _AppChannel? app;
    if (method == 'qqmusic') {
      (remoteId, image, app) = await _beginApp(_client);
    } else {
      (remoteId, image) = await (method == 'qq'
          ? _beginQq(_client)
          : _beginWechat(_client));
    }
    if (_round != round) {
      await app?.close();
      throw const MusicSdkException(
        'cancelled',
        'QQ Music login was superseded',
      );
    }
    final key = randomHex(16);
    _app = app;
    _login = (key: key, method: method, remoteId: remoteId);
    return LoginChallenge(key: key, imageBytes: image);
  }

  @override
  Future<LoginResult> checkLogin(String key) async {
    final current = _login;
    if (current == null || current.key != key)
      return const LoginResult(status: LoginStatus.expired);
    if (_poll case final pending?) return pending;
    final round = _round;
    final pending = _pollLogin(current.method, current.remoteId, round);
    _poll = pending;
    try {
      return await pending;
    } finally {
      if (identical(_poll, pending)) _poll = null;
    }
  }

  Future<LoginResult> _pollLogin(
    String method,
    String remoteId,
    int round,
  ) async {
    final (result, credential) = await (method == 'qqmusic'
        ? _pollApp(remoteId)
        : method == 'qq'
        ? _pollQq(_client, remoteId)
        : _pollWechat(_client, remoteId));
    if (round != _round) return const LoginResult(status: LoginStatus.expired);
    if (credential != null) {
      _client.credential = credential;
      _usedAnonymousSearch.clear();
    }
    if (result.status != LoginStatus.scanned &&
        result.status != LoginStatus.waiting) {
      _login = null;
      await _closeApp();
    }
    return result;
  }

  Future<(LoginResult, JsonObject?)> _pollApp(String remoteId) async {
    final app = _app;
    if (app == null)
      return (const LoginResult(status: LoginStatus.expired), null);
    if (app.authorization case final authorization?) {
      final credential = await _finishApp(_client, remoteId, authorization);
      return (const LoginResult(status: LoginStatus.confirmed), credential);
    }
    return (app.status, null);
  }

  Future<void> _closeApp() async {
    final app = _app;
    _app = null;
    await app?.close();
  }

  @override
  Future<void> cancelLogin() async {
    _round++;
    _login = null;
    _poll = null;
    await _closeApp();
  }

  @override
  Future<Account?> account() async {
    if (_client.credential == null) return null;
    try {
      final reply = await _client.call(
        'music.UserInfo.userInfoServer',
        'GetLoginUserInfo',
        {},
        signedIn: true,
      );
      const names = ['nickname', 'nick', 'name', 'userName'];
      return Account(
        id: _client.user,
        nickname: _text(reply, names) ?? _text(reply['info'], names) ?? '',
        avatarUrl:
            str(reply['avatarUrl']) ??
            _text(reply['info'], ['logo', 'avatarUrl']),
      );
    } on MusicSdkException catch (error) {
      if (error.code == 'signedOut') return null;
      rethrow;
    }
  }

  @override
  Future<void> logout() async {
    await cancelLogin();
    _client.credential = null;
    _usedAnonymousSearch.clear();
    await super.logout();
  }

  @override
  JsonObject? exportSession() => _client.credential == null
      ? null
      : {
          'device': Map<String, Object?>.of(_client.device),
          'credential': Map<String, Object?>.of(_client.credential!),
        };

  @override
  void importSession(JsonObject session) {
    final auth = obj(session['credential']);
    final type = integer(auth['login_type']);
    if (type == null || (type != 1 && type != 2 && type != 6)) {
      throw const MusicSdkException(
        'invalidSession',
        'Invalid QQ Music login type',
      );
    }
    final parsed = _credential({
      ...auth,
      'loginType': type,
      'encryptUin': auth['encrypt_uin'],
    }, type);
    final device = obj(session['device']);
    if ([
      'android_id',
      'imei',
      'fingerprint',
      'open_udid',
      'proc_version',
    ].any((field) => str(device[field]) == null)) {
      throw const MusicSdkException(
        'invalidSession',
        'Invalid QQ Music device record',
      );
    }
    _client.device = Map.of(device);
    _client.credential = parsed;
    _usedAnonymousSearch.clear();
  }

  Future<JsonObject> _search(
    String query,
    int page,
    int limit,
    int type, {
    bool signedIn = false,
  }) {
    const module = 'music.search.SearchCgiService';
    const endpoint = 'DoSearchForQQMusicLite';
    return _client.call(
      module,
      endpoint,
      {
        'search_id': '${Random.secure().nextInt(9) + 1}${_randomDigits(17)}',
        'remoteplace': 'search.android.keyboard',
        'query': query,
        'search_type': type,
        'num_per_page': limit,
        'page_num': page,
        'highlight': 0,
        'nqc_flag': 0,
        'page_id': 1,
        'grp': 1,
      },
      signedIn: signedIn,
      lite: !signedIn,
    );
  }

  @override
  Future<Page<Track>> search(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    final text = String.fromCharCodes(query.trim().runes.take(60));
    final size = limit.clamp(1, 20);
    final page = max(0, offset) ~/ size + 1;
    final next = page * size;
    if (text.isEmpty) return Page(items: [], nextOffset: max(0, offset));
    if (_client.credential != null &&
        (offset == 0 || !_usedAnonymousSearch.contains(text))) {
      try {
        final result = await _search(text, page, size, 0, signedIn: true);
        final rows = arr(at(result, 'body/item_song'));
        if (rows.isNotEmpty || offset > 0) {
          if (offset == 0) _usedAnonymousSearch.remove(text);
          return Page(
            items: _tracks(rows),
            nextOffset: next,
            total: _searchTotal(result),
            hasMore:
                result['more'] == true ||
                (result['more'] == null && rows.length >= size),
          );
        }
      } on MusicSdkException {
        // The anonymous service remains usable if the session search fails.
      }
      _usedAnonymousSearch.add(text);
      if (_usedAnonymousSearch.length > 100)
        _usedAnonymousSearch.remove(_usedAnonymousSearch.first);
    }
    final result = await _search(text, page, size, 7);
    final rows = at(result, 'body/item_song');
    if (rows is! List)
      throw const MusicSdkException(
        'invalidResponse',
        'QQ Music search omitted its song list',
      );
    return Page(
      items: _tracks(rows),
      nextOffset: next,
      total: _searchTotal(result),
      hasMore:
          rows.isNotEmpty && (_qqFlag(result['more']) ?? rows.length >= size),
    );
  }

  @override
  Future<AudioSource> audioSource(
    Track track, {
    AudioQuality quality = AudioQuality.high,
  }) async {
    requireTrack(track);
    final song = _songKey(track.id);
    if (song.mid.isEmpty)
      throw const MusicSdkException(
        'invalidArgument',
        'QQ Music song mid is missing',
      );
    final media = song.media.isEmpty ? song.mid : song.media;
    const levels = [
      ('F000', 'flac', AudioQuality.lossless),
      ('M800', 'mp3', AudioQuality.high),
      ('M500', 'mp3', AudioQuality.standard),
    ];
    MusicSdkException? failure;
    for (final (prefix, extension, actual) in levels) {
      if (actual.index > quality.index) continue;
      final filename = '$prefix${song.mid}$media.$extension';
      try {
        final data = _client.credential == null
            ? await _client.guestVkey(filename, song.mid)
            : await _client.call('music.vkey.GetVkey', 'UrlGetVkey', {
                'filename': [filename],
                'guid': randomHex(16),
                'songmid': [song.mid],
                'songtype': [0],
                'uin': _client.user,
                'ctx': 0,
              }, signedIn: true);
        final urls = arr(data['midurlinfo']).map(obj);
        final row =
            urls.where((row) => str(row['songmid']) == song.mid).firstOrNull ??
            urls.firstOrNull;
        final path = str(row?['purl']);
        if (path == null) continue;
        final domains = arr(data['sip']).map(str).nonNulls;
        final base =
            domains.where((url) => !url.startsWith('http://ws')).firstOrNull ??
            domains.firstOrNull ??
            'https://dl.stream.qqmusic.qq.com/';
        final url = Uri.parse(
          base.replaceFirst('http://', 'https://'),
        ).resolve(path);
        if (url.scheme != 'https' && url.scheme != 'http') continue;
        return AudioSource(url: url, extension: extension, quality: actual);
      } on MusicSdkException catch (error) {
        if (error.code == 'signedOut') rethrow;
        failure ??= error;
      }
    }
    throw failure ??
        const MusicSdkException(
          'unavailable',
          'QQ Music returned no playable resource',
        );
  }

  @override
  Future<Lyrics?> lyrics(String songId) async {
    final song = _songKey(songId);
    if (song.mid.isEmpty) return null;
    Track? details;
    try {
      details = await trackDetails(songId);
    } on MusicSdkException {
      // A song ID supplied in the original result is enough for the lyric query.
    }
    final songNumber = int.tryParse(
      song.numeric.isEmpty ? _songKey(details?.id ?? '').numeric : song.numeric,
    );
    if (songNumber == null || songNumber <= 0) return null;
    String base(String? value) => base64Encode(utf8.encode(value ?? ''));
    final data = await _client
        .call('music.musichallSong.PlayLyricInfo', 'GetPlayLyricInfo', {
          'albumName': base(details?.album),
          'crypt': 1,
          'ct': 19,
          'cv': 2111,
          'interval': details?.durationSeconds.toInt() ?? 0,
          'lrc_t': 0,
          'qrc': 1,
          'qrc_t': 0,
          'roma': 1,
          'roma_t': 0,
          'singerName': base(details?.artist?.replaceAll(' / ', ', ')),
          'songID': songNumber,
          'songName': base(details?.title),
          'trans': 1,
          'trans_t': 0,
          'type': 0,
        }, detailedLite: true);
    final raw = str(data['lyric']);
    if (raw == null) return null;
    String? alternate(String field) {
      final value = str(data[field]);
      if (value == null) return null;
      try {
        return _unsealQrc(value);
      } on MusicSdkException {
        return null;
      }
    }

    return parseLyrics(
      _unsealQrc(raw),
      translation: alternate('trans'),
      romanization: alternate('roma'),
    );
  }

  @override
  Future<Page<Artist>> searchArtists(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    final text = String.fromCharCodes(query.trim().runes.take(60));
    final size = limit.clamp(1, 20);
    final page = max(0, offset) ~/ size + 1;
    if (text.isEmpty) return Page(items: [], nextOffset: max(0, offset));
    final data = await _search(text, page, size, 1);
    final rows = arr(at(data, 'body/singer'));
    final total = _searchTotal(data);
    final next = page * size;
    return Page(
      items: rows.map(_artist).nonNulls.toList(),
      nextOffset: next,
      total: total,
      hasMore:
          rows.isNotEmpty &&
          (total == null ? rows.length >= size : next < total),
    );
  }

  Future<JsonObject> _singer(String id, int limit, int offset) => _client.call(
    'music.web_singer_info_svr',
    'get_singer_detail_info',
    {'sort': 5, 'singermid': id, 'sin': offset, 'num': limit},
  );

  @override
  Future<Artist> artist(String artistId) async {
    final data = await _singer(artistId, 1, 0);
    return _artist({
          ...obj(data['singer_info']),
          'singer_brief': data['singer_brief'],
        }) ??
        (throw const MusicSdkException(
          'invalidResponse',
          'QQ Music artist is missing',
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
    final data = await _singer(artistId, limit, offset);
    final rows = arr(data['songlist']);
    final total = integer(data['total_song']);
    final next = offset + rows.length;
    return Page(
      items: _tracks(rows),
      total: total,
      nextOffset: next,
      hasMore:
          rows.isNotEmpty &&
          (total == null ? rows.length >= limit : next < total),
    );
  }

  @override
  Future<Page<Collection>> artistAlbums(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) async {
    limit = limit.clamp(1, 100);
    offset = max(0, offset);
    final data = await _client.call(
      'music.musichallAlbum.AlbumListServer',
      'GetAlbumList',
      {'sort': 5, 'singermid': artistId, 'begin': offset, 'num': limit},
    );
    final rows = arr(data['albumList']);
    final total = integer(data['total']);
    final next = offset + rows.length;
    return Page(
      items: rows.map(_album).nonNulls.toList(),
      total: total,
      nextOffset: next,
      hasMore:
          rows.isNotEmpty &&
          (total == null ? rows.length >= limit : next < total),
    );
  }

  Future<JsonObject> _albumInfo(String id) async {
    final reply = await _client.legacy('/v8/fcg-bin/fcg_v8_album_info_cp.fcg', {
      'albummid': id,
      'format': 'json',
      'outCharset': 'utf-8',
    });
    final code = integer(reply['code']);
    if (code != null && code != 0) throw platformError(code);
    final data = obj(reply['data']);
    return data.isEmpty ? data : {...data, 'albummid': id};
  }

  @override
  Future<Collection> album(String albumId) async =>
      _album(await _albumInfo(albumId)) ??
      (throw const MusicSdkException(
        'invalidResponse',
        'QQ Music album is missing',
      ));

  /// Looks up one public track by its QQ Music MID or compound track ID.
  Future<Track?> trackDetails(String songId) async {
    final mid = _songKey(songId).mid;
    if (mid.isEmpty) return null;
    final reply = await _client.call(
      'music.pf_song_detail_svr',
      'get_song_detail_yqq',
      {'song_type': 0, 'song_mid': mid},
    );
    final track = _track(reply['track_info']);
    return track != null && _songKey(track.id).mid == mid ? track : null;
  }

  @override
  Future<TrackCatalog> trackCatalog(Track track) async {
    requireTrack(track);
    if (track.albumId?.isNotEmpty == true &&
        track.artists.isNotEmpty &&
        track.artists.every((artist) => artist.id.isNotEmpty)) {
      return super.trackCatalog(track);
    }
    final resolved = await trackDetails(track.id);
    if (resolved == null) {
      throw const MusicSdkException(
        'unavailable',
        'QQ Music track details are unavailable',
      );
    }
    return super.trackCatalog(resolved);
  }

  @override
  Future<List<Collection>> userPlaylists(String userId) async {
    final auth = _signedIn();
    final data = await _client.call(
      'music.musicasset.PlaylistBaseRead',
      'GetPlaylistByUin',
      {'uin': _client.user},
      signedIn: true,
    );
    _client._requireSameAccount(auth);
    final collections = <String, Collection>{};
    void collect(Object? raw, {bool owned = false}) {
      for (final value in arr(
        raw,
      ).map((row) => _playlist(row, owned: owned)).nonNulls) {
        collections.putIfAbsent(value.id, () => value);
      }
    }

    collect(data['v_playlist'], owned: true);
    if (str(auth['encrypt_uin']) case final encrypted?) {
      var offset = 0;
      while (offset < 1000) {
        _client._requireSameAccount(auth);
        final page = await _client.call(
          'music.musicasset.PlaylistFavRead',
          'CgiGetPlaylistFavInfo',
          {'uin': encrypted, 'offset': offset, 'size': min(100, 1000 - offset)},
          signedIn: true,
        );
        _client._requireSameAccount(auth);
        final rows = arr(page['v_list']);
        collect(rows.take(1000 - offset).toList());
        if (rows.isEmpty || _qqFlag(page['hasmore']) != true) {
          break;
        }
        offset += rows.length;
      }
    }
    return collections.values.toList();
  }

  @override
  Future<CollectionDetail> collectionDetail(Collection collection) async {
    _requireCollection(collection);
    switch (collection.kind) {
      case CollectionKind.dailySongs:
        return CollectionDetail(tracks: await _dailySongs());
      case CollectionKind.personalFm:
        return CollectionDetail(tracks: await _personalFm());
      case CollectionKind.album:
        final auth = _client.credential;
        final data = await _albumInfo(collection.id);
        final date = _text(data, ['aDate', 'publishDate', 'publictime']);
        final artists = _artists(data);
        if (_text(data, ['singermid', 'singerMid']) case final mid?
            when artists.isEmpty) {
          if (_text(data, ['singername', 'singerName']) case final name?) {
            artists.add(ArtistCredit(id: mid, name: name));
          }
        }
        final subscribed = auth != null && identical(_client.credential, auth)
            ? (await _optionalQq(() => _albumFan(collection.id))).value
            : null;
        return CollectionDetail(
          tracks: _tracks(data['list']),
          artists: artists,
          publishedAt: date == null ? null : DateTime.tryParse(date),
          subscribed: identical(_client.credential, auth) ? subscribed : null,
        );
      case CollectionKind.playlist:
        break;
    }
    final id = collection.id;
    if (id.startsWith('toplist-')) {
      final top = _positiveQqId(id.substring(8));
      if (top == null)
        throw const MusicSdkException(
          'invalidArgument',
          'Invalid QQ Music chart id',
        );
      final data = await _client.call(
        'musicToplist.ToplistInfoServer',
        'GetDetail',
        {'topid': top, 'offset': 0, 'num': 100, 'period': ''},
      );
      return CollectionDetail(tracks: _tracks(data['songInfoList']));
    }
    final dir = id.startsWith('dir-');
    final numericId = _positiveQqId(dir ? id.substring(4) : id);
    if (numericId == null)
      throw const MusicSdkException(
        'invalidArgument',
        'Invalid QQ Music playlist id',
      );
    if (_client.credential case final auth?) {
      final owner = str(auth['encrypt_uin']);
      if (dir && owner == null)
        throw const MusicSdkException(
          'invalidSession',
          'QQ Music directory requires encryptUin',
        );
      final tracks = <String, Track>{};
      var rawOffset = 0;
      String? ownerId;
      for (var page = 0; page < 50; page++) {
        _client._requireSameAccount(auth);
        final reply = dir
            ? await _client.call('music.srfDissInfo.DissInfo', 'CgiGetDiss', {
                'disstid': 0,
                'dirid': numericId,
                'tag': true,
                'song_begin': rawOffset,
                'song_num': 100,
                'userinfo': true,
                'orderlist': true,
                'enc_host_uin': owner,
              }, signedIn: true)
            : await _client.call(
                'music.srfDissInfo.aiDissInfo',
                'uniform_get_Dissinfo',
                {
                  'disstid': numericId,
                  'userinfo': 1,
                  'tag': 1,
                  'orderlist': 1,
                  'song_begin': rawOffset,
                  'song_num': 1000,
                  'onlysonglist': 0,
                  'enc_host_uin': '',
                },
                signedIn: true,
              );
        _client._requireSameAccount(auth);
        final rows = arr(reply['songlist']);
        for (final track in _tracks(rows)) {
          tracks.putIfAbsent(track.id, () => track);
        }
        rawOffset += rows.length;
        ownerId ??=
            str(at(reply, 'dirinfo/creator/musicid')) ??
            str(at(reply, 'dirinfo/host_uin'));
        final total = integer(reply['total_song_num']);
        final more = _qqFlag(reply['hasmore']) ?? (dir && rows.length >= 100);
        if (rows.isEmpty || (total != null ? rawOffset >= total : !more)) {
          break;
        }
      }
      final subscribed = dir
          ? null
          : (await _optionalQq(() => _playlistFan(numericId))).value;
      _client._requireSameAccount(auth);
      return CollectionDetail(
        tracks: tracks.values.toList(),
        owner: dir ? _client.user : ownerId,
        subscribed: subscribed,
      );
    }
    if (dir)
      throw const MusicSdkException(
        'signedOut',
        'QQ Music requires sign-in for this directory',
      );
    final reply = await _client
        .legacy('/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg', {
          'disstid': '$numericId',
          'format': 'json',
          'outCharset': 'utf-8',
          'type': '1',
          'json': '1',
          'utf8': '1',
          'onlysong': '0',
          'new_format': '1',
        });
    final list = obj(arr(reply['cdlist']).firstOrNull);
    return CollectionDetail(
      tracks: _tracks(list['songlist']),
      owner: str(list['uin']),
    );
  }

  @override
  Uri sizedCover(Uri url, int size) {
    if (url.host != 'y.gtimg.cn' && !url.host.endsWith('.gtimg.cn')) return url;
    final path = url.path.replaceFirst(
      RegExp(r'R\d+x\d+M'),
      'R${size}x${size}M',
    );
    return url.replace(path: path);
  }
}
