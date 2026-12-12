import 'dart:convert';
import 'dart:math' as math;

import 'package:musaic_bodian/lyrics_text.dart';
import 'package:musaic_bodian/protocol.dart';
import 'package:musaic_bodian_extension/md5.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const _mediaOrigin = 'https://ga-sycdn.kuwo.cn';

class BodianExtension
    implements
        MusicSourceExtension,
        PagedSearchCapability,
        TracksCapability,
        AlbumsCapability,
        ArtistsCapability,
        LyricsCapability,
        PlaybackCapability,
        AccountCapability,
        QrLoginCapability {
  late ExtensionContext _context;
  late String _device;
  int _loginGeneration = 0;
  String? _qrKey;
  ExtensionUser? _profile;

  @override
  Future<void> initialize(ExtensionContext context) async {
    _context = context;
    final random = math.Random();
    final device = StringBuffer();
    for (var i = 0; i < 16; i++) {
      device.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    _device = device.toString();
  }

  @override
  Future<void> dispose() => cancelQrChallenge();

  Future<Map?> _request(
    String path, {
    Map<String, String> query = const {},
    Map<String, Object?>? body,
    bool signed = false,
    bool post = false,
    bool lyrics = false,
    int? emptyCode,
  }) async {
    final params = <String, String>{...query, 'uid': '-1', 'token': ''};
    final text = body == null ? null : jsonEncode(body);
    if (signed) {
      params['timestamp'] = DateTime.now().millisecondsSinceEpoch.toString();
      params['sign'] = bodianSignature(path, params, text ?? '', bodianMd5);
    }
    final uri = Uri.https(
      lyrics ? bodianLyricsHost : bodianApiHost,
      path,
      params,
    );
    final response = await _context.request(
      post ? 'POST' : 'GET',
      uri.toString(),
      headers: bodianHeaders(_device),
      body: text,
    );
    if (response.status == 404 && emptyCode == 20018) return null;
    if (response.status < 200 || response.status >= 300) {
      throw StateError('Bodian returned HTTP ${response.status}');
    }
    final value = jsonDecode(response.body);
    if (value is! Map) throw const FormatException('Invalid Bodian response');
    final code = _int(value['code']);
    if (emptyCode != null && code == emptyCode) return null;
    if (code != 200) throw StateError('Bodian request failed (code $code)');
    return value['data'] is Map ? value['data'] as Map : null;
  }

  int? _int(Object? value) => int.tryParse(bodianString(value) ?? '');

  String _checkedId(ResourceId ref, MusicResourceKind kind) {
    if (ref.sourceId != 'bodian' ||
        ref.scope != ResourceScope.catalog ||
        ref.kind != kind) {
      throw const FormatException('Invalid Bodian resource');
    }
    return _id(ref.id);
  }

  String _id(String id) {
    if (id.length > 18 || !bodianValidId(id)) {
      throw const FormatException('Invalid Bodian media ID');
    }
    return id;
  }

  ResourceId? _ref(MusicResourceKind kind, Object? value) {
    final id = bodianString(value);
    if (id == null || id.length > 18 || !bodianValidId(id)) return null;
    return ResourceId('bodian', kind, id, scope: ResourceScope.catalog);
  }

  String? _artwork(Object? value) {
    final url = bodianString(value);
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    return uri.replace(scheme: 'https').toString();
  }

  String? _credits(Map row) {
    final artists = row['artists'];
    if (artists is! List) return bodianString(row['artist']);
    final names = <String>[];
    for (final artist in artists) {
      final name = artist is Map ? bodianString(artist['name']) : null;
      if (name != null) names.add(name);
    }
    return names.isEmpty ? null : names.join(' / ');
  }

  Track? _track(Map row) {
    final ref = _ref(MusicResourceKind.track, row['id']);
    final title = bodianString(row['songName'] ?? row['name']);
    if (ref == null || title == null) return null;
    final duration = row['duration'];
    return Track(
      ref,
      title,
      album: _ref(MusicResourceKind.album, row['albumId']),
      extra: {
        'artist': _credits(row),
        'albumTitle': bodianString(row['album']),
        'durationMs':
            duration is num &&
                duration.isFinite &&
                duration >= 0 &&
                duration <= 9007199254
            ? (duration * 1000).round()
            : null,
        'artworkUrl': _artwork(row['albumPic']),
      },
    );
  }

  Artist? _artist(Map row) {
    final ref = _ref(MusicResourceKind.artist, row['artistId'] ?? row['id']);
    final title = bodianString(row['name']);
    if (ref == null || title == null) return null;
    return Artist(ref, title, extra: {'artworkUrl': _artwork(row['pic'])});
  }

  Album? _album(Map row) {
    final ref = _ref(MusicResourceKind.album, row['albumId'] ?? row['id']);
    final title = bodianString(row['name']);
    if (ref == null || title == null) return null;
    return Album(
      ref,
      title,
      extra: {
        'artist': _credits(row) ?? bodianString(row['creatorName']),
        'trackCount': _int(row['musicCount'] ?? row['musicCnt']),
        'artworkUrl': _artwork(row['pic']),
      },
    );
  }

  Future<Page<T>> _page<T extends MusicEntity>(
    String path,
    String text,
    int limit,
    String? cursor,
    T? Function(Map) convert, {
    bool search = false,
  }) async {
    final key = jsonEncode([path, text, limit]);
    var offset = 0;
    if (cursor != null) {
      final state = jsonDecode(cursor);
      if (state is! List ||
          state.length != 2 ||
          state[0] != key ||
          state[1] is! int ||
          (state[1] as int) <= 0 ||
          (state[1] as int) > 10000) {
        throw const FormatException('Invalid Bodian page cursor');
      }
      offset = state[1] as int;
    }
    final page = offset ~/ limit;
    final data = await _request(
      path,
      query: {
        'pn': (search ? page : page + 1).toString(),
        'rn': '$limit',
        if (search) 'keyword': text,
        if (search) 'correct': '1',
      },
    );
    final rows = data?['resultList'];
    if (rows is! List)
      throw const FormatException('Missing Bodian catalog results');
    final items = <T>[];
    final keyword = text.toLowerCase();
    for (final row in rows.skip(offset % limit).take(limit)) {
      final item = row is Map ? convert(row) : null;
      if (item == null) continue;
      if (search ||
          keyword.isEmpty ||
          item.title.toLowerCase().contains(keyword) ||
          (bodianString(item.extra['artist']) ?? '').toLowerCase().contains(
            keyword,
          )) {
        items.add(item);
      }
    }
    var next = (page + 1) * limit;
    // The song search API reports this page's row count as total.
    // Artist search and the catalog endpoints report a collection total.
    final songSearch = path == '/api/search/music/list';
    final reported = _int(data?['total']);
    final total = songSearch && reported == rows.length ? null : reported;
    var more =
        rows.isNotEmpty &&
        (total == null ? rows.length >= limit : next < total);
    final pagination = data?['bodianPagination'];
    if (songSearch && pagination is Map) {
      final nextOffset = _int(pagination['nextOffset']);
      final hasMore = pagination['hasMore'];
      if (nextOffset != null &&
          nextOffset >= offset + items.length &&
          hasMore is bool &&
          (!hasMore || nextOffset > offset)) {
        next = nextOffset;
        more = hasMore;
      }
    }
    return Page<T>(
      items,
      nextCursor: more && next <= 10000 ? jsonEncode([key, next]) : null,
    );
  }

  Future<Track?> _trackDetails(String id) async {
    final row = await _request(
      '/api/service/music/info',
      query: {'musicId': id},
      emptyCode: 20018,
    );
    final track = row == null ? null : _track(row);
    return track?.ref.id == id ? track : null;
  }

  @override
  Future<SearchResult> search(String query) =>
      searchPage(SearchPageRequest(query));

  @override
  Future<SearchResult> searchPage(SearchPageRequest request) async {
    final text = request.query.trim();
    if (text.isEmpty) return const SearchResult(Page<Track>([]));
    return SearchResult(
      await _page<Track>(
        '/api/search/music/list',
        text,
        request.limit,
        request.cursor,
        _track,
        search: true,
      ),
    );
  }

  @override
  Future<Page<Track>> queryTracks(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final track = await _trackDetails(
        _checkedId(item, MusicResourceKind.track),
      );
      return Page<Track>(track == null ? [] : [track]);
    }
    final parent = query.parent;
    if (parent == null) {
      return (await searchPage(
        SearchPageRequest(query.text, limit: query.limit, cursor: query.cursor),
      )).tracks;
    }
    if (parent.kind != MusicResourceKind.artist &&
        parent.kind != MusicResourceKind.album) {
      return const Page<Track>([]);
    }
    final id = _checkedId(parent, parent.kind);
    return _page<Track>(
      '/api/service/${parent.kind.name}/music/$id',
      query.text.trim(),
      query.limit,
      query.cursor,
      _track,
    );
  }

  @override
  Future<Page<Artist>> queryArtists(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final id = _checkedId(item, MusicResourceKind.artist);
      final data = await _request('/api/service/artist/$id', emptyCode: 20018);
      final row = data?['artistInfo'];
      final artist = row is Map ? _artist(row) : null;
      return Page<Artist>(
        artist != null && artist.ref.id == id ? [artist] : [],
      );
    }
    final text = query.text.trim();
    if (query.parent != null || text.isEmpty) return const Page<Artist>([]);
    return _page<Artist>(
      '/api/search/artist/list',
      text,
      query.limit,
      query.cursor,
      _artist,
      search: true,
    );
  }

  @override
  Future<Page<Album>> queryAlbums(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final id = _checkedId(item, MusicResourceKind.album);
      final data = await _request('/api/service/album/$id', emptyCode: 20018);
      final row = data?['albumInfo'];
      final album = row is Map ? _album(row) : null;
      return Page<Album>(album != null && album.ref.id == id ? [album] : []);
    }
    final parent = query.parent;
    if (parent == null || parent.kind != MusicResourceKind.artist) {
      return const Page<Album>([]);
    }
    final id = _checkedId(parent, MusicResourceKind.artist);
    return _page<Album>(
      '/api/service/artist/album/$id',
      query.text.trim(),
      query.limit,
      query.cursor,
      _album,
    );
  }

  @override
  Future<LyricsSupport> lyricsSupport() async =>
      const LyricsSupport(lookup: true, search: true);

  LyricsCandidate _candidate(Track track) => LyricsCandidate(
    track.ref.id,
    LyricsRecording(
      title: track.title,
      artist: track.extra['artist'] as String?,
      identifiers: {'bodian': track.ref.id},
    ),
    origin: const LyricsOrigin(name: '波点音乐', id: 'bodian'),
  );

  @override
  Future<List<LyricsCandidate>> queryLyrics(LyricsQuery query) async {
    final key = query.recording?.identifiers['bodian'];
    if (query.kind == LyricsQueryKind.lookup && key != null) {
      final track = await _trackDetails(_id(key));
      return track == null ? [] : [_candidate(track)];
    }
    var text = query.text?.trim() ?? '';
    if (text.isEmpty) {
      final title = query.recording?.title ?? '';
      final artist = query.recording?.artist ?? '';
      text = '$title $artist'.trim();
    }
    if (text.isEmpty) return [];
    if (text.length > 256) text = text.substring(0, 256);
    final page = await searchPage(SearchPageRequest(text, limit: query.limit));
    return page.tracks.items.map(_candidate).toList();
  }

  @override
  Future<LyricsPayload?> fetchLyrics(String id) async {
    final data = await _request(
      '/mobi.s',
      query: bodianLyricsQuery(_id(id)),
      lyrics: true,
      emptyCode: 20018,
    );
    final content = data?['content'];
    if (content is! String || content.isEmpty) return null;
    final lyrics = BodianLyricsText.fromBase64(content);
    final timed = lyrics.timed(yrc: true);
    return timed == null
        ? LyricsPayload.raw('lrc', lyrics.lrc)
        : LyricsPayload.raw('yrc', timed);
  }

  @override
  Future<PlayableResource> resolve(ResourceId track) async {
    final id = _checkedId(track, MusicResourceKind.track);
    final right = await _request(
      '/api/play/music/v2/checkRight',
      query: {'musicId': id, 'freeSign': ''},
      body: {'musicId': int.parse(id), 'freeSign': ''},
      signed: true,
    );
    final status = _int(right?['status']);
    final preview = status == 3;
    String? value;
    if (preview) {
      final audition = right?['audition'];
      if (audition is Map)
        value = bodianString(audition['https'] ?? audition['url']);
    } else if (status != null && status != 7) {
      final query = {
        'devId': _device,
        'musicId': id,
        'format': 'mp3',
        'br': '128kmp3',
        'freeSign': '',
      };
      final data = await _request(
        '/api/play/music/v2/audioUrl',
        query: query,
        body: {...query, 'musicId': int.parse(id)},
        signed: true,
      );
      value = bodianString(data?['audioHttpsUrl'] ?? data?['audioUrl']);
    }
    final media = value == null ? null : Uri.tryParse(value);
    if (media == null ||
        media.scheme != 'https' ||
        media.userInfo.isNotEmpty ||
        media.hasFragment ||
        media.origin != _mediaOrigin) {
      throw StateError(
        'Bodian returned no playable URL on the approved media origin',
      );
    }
    return PlayableResource(
      track,
      media.toString(),
      kind: preview ? PlaybackKind.preview : PlaybackKind.fullTrack,
    );
  }

  @override
  Future<QrLoginChallenge> createQrChallenge() async {
    if (await _context.isSignedIn())
      throw StateError('Sign out before starting a new Bodian login');
    final generation = ++_loginGeneration;
    _qrKey = null;
    _profile = null;
    final data = await _request('/api/ucenter/login/qrCode', signed: true);
    final key = bodianString(data?['qrCode']);
    if (generation != _loginGeneration)
      throw StateError('Bodian login cancelled');
    if (key == null) throw const FormatException('Missing Bodian QR key');
    _qrKey = key;
    return QrLoginChallenge(bodianQrUrl(key).toString());
  }

  @override
  Future<QrLoginStatus> pollQrChallenge() async {
    final key = _qrKey;
    if (key == null) return QrLoginStatus.cancelled;
    final generation = _loginGeneration;
    final data = await _request(
      '/api/ucenter/login/qrCodeStatus',
      query: {'qrCode': key},
      signed: true,
    );
    if (generation != _loginGeneration) return QrLoginStatus.cancelled;
    final status = _int(data?['status']);
    if (status == 1) return QrLoginStatus.waiting;
    if (status == 2) return QrLoginStatus.expired;
    if (status == 3) return QrLoginStatus.confirmed;
    throw const FormatException('Unrecognized Bodian QR status');
  }

  @override
  Future<QrLoginCredentials?> exchangeQrCredentials() async {
    final key = _qrKey;
    if (key == null) return null;
    final generation = _loginGeneration;
    final login = await _request(
      '/api/ucenter/users/login',
      body: {'authType': 10, 'qrCode': key},
      signed: true,
      post: true,
      emptyCode: 11027,
    );
    if (login == null || generation != _loginGeneration) return null;
    final account = login['userInfo'] ?? login['user'];
    final user = account is Map ? account : <String, Object?>{};
    final id = bodianAccountId(login, user);
    final token = login['token'];
    if (id == null || token is! String || token.trim().isEmpty) {
      throw const FormatException('Invalid Bodian login session');
    }
    _qrKey = null;
    _profile = ExtensionUser(
      id,
      bodianString(user['nickname']) ?? id,
      avatarUrl: _artwork(user['headImg'] ?? user['avatarUrl']),
    );
    return QrLoginCredentials(id, {'uid': id, 'token': token});
  }

  @override
  Future<void> cancelQrChallenge() async {
    _loginGeneration++;
    _qrKey = null;
    _profile = null;
  }

  @override
  Future<ExtensionUser> currentUser() async {
    final profile = _profile;
    if (profile == null ||
        !await _context.isSignedIn() ||
        !identical(profile, _profile)) {
      throw StateError('Bodian profile unavailable in this extension instance');
    }
    return profile;
  }
}
