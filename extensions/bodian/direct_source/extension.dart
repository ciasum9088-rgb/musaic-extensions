import 'dart:convert';

import 'package:musaic_bodian/lyrics_text.dart';
import 'package:musaic_bodian/protocol.dart';
import 'package:musaic_bodian_extension/md5.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

// Keep rotating query credentials out of the persisted cover identity.
Object? _cover(ResourceId owner, Object? url) {
  if (url is! String || owner.scope != ResourceScope.catalog) return url;
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.path.length < 2) return url;
  final version = base64Url.encode(utf8.encode(uri.path)).replaceAll('=', '');
  if (version.length > 256) return url;
  return ArtworkReference(
    ResourceId(
      owner.sourceId,
      MusicResourceKind.artwork,
      '${owner.kind.name}:${owner.id}',
      scope: ResourceScope.catalog,
    ),
    url,
    version: version,
    rendition: 'primary',
  ).toWire();
}

class BodianExtension
    implements
        MusicSourceExtension,
        PagedSearchCapability,
        TracksCapability,
        ArtworkCapability,
        AlbumsCapability,
        PlaylistsCapability,
        ArtistsCapability,
        LyricsCapability,
        PlaybackCapability,
        AccountCapability,
        FavoritesCapability,
        QrLoginCapability {
  late ExtensionContext _context;
  static const _collected = '/api/service/collect/4/list';
  late String _device;
  int _loginGeneration = 0;
  String? _qrKey;
  ExtensionUser? _profile;
  final _dailyTracks = <String, Track>{};
  final _dailyAlbums = <String, Album>{};
  final _dailyArtists = <String, Artist>{};
  final _recommended = <String, Playlist>{};

  @override
  Future<void> initialize(ExtensionContext context) async {
    _context = context;
    _device = await context.protocolDevice();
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
    bool authenticated = false,
    int? emptyCode,
  }) async {
    final params = <String, String>{...query};
    if (!authenticated) {
      params['uid'] = '-1';
      params['token'] = '';
    }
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
    final response = authenticated
        ? await _context.requestAuthenticated(
            post ? 'POST' : 'GET',
            uri.toString(),
            headers: bodianHeaders(_device),
            body: text,
          )
        : await _context.request(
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
    final data = value['data'];
    // An empty collection omits the playLists envelope.
    if ((path == _collected || path == '/api/service/playlist/userCreate') &&
        (data is Map && data.isEmpty || data is List && data.isEmpty)) {
      return {'playLists': []};
    }
    if (path == '/api/service/playlist/userCreate' && data is List) {
      return {'playLists': data};
    }
    return data is Map ? data : null;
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
        'artwork': _cover(ref, _artwork(row['albumPic'])),
      },
    );
  }

  Artist? _artist(Map row) {
    final ref = _ref(MusicResourceKind.artist, row['artistId'] ?? row['id']);
    final title = bodianString(row['name']);
    if (ref == null || title == null) return null;
    return Artist(
      ref,
      title,
      extra: {'artwork': _cover(ref, _artwork(row['pic']))},
    );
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
        'artwork': _cover(ref, _artwork(row['pic'])),
      },
    );
  }

  void _addAlbum(Map<String, Album> albums, Track track) {
    final ref = track.album;
    final title = bodianString(track.extra['albumTitle']);
    if (ref == null || title == null || albums.containsKey(ref.id)) return;
    albums[ref.id] = Album(
      ref,
      title,
      extra: {
        'artist': track.extra['artist'],
        'artwork': track.extra['artwork'],
      },
    );
  }

  Future<void> _loadDaily() async {
    if (_dailyTracks.isNotEmpty) return;
    final data = await _request(
      '/api/service/home/aiPlaylistDetail',
      query: {'index': '0'},
    );
    final rows = data?['musicList'];
    if (rows is! List) throw const FormatException('Missing daily tracks');
    for (final row in rows) {
      if (row is! Map) continue;
      final track = _track(row);
      if (track == null) continue;
      _dailyTracks[track.ref.id] = track;
      _addAlbum(_dailyAlbums, track);
      final credits = row['artists'];
      final artists = credits is List && credits.isNotEmpty
          ? credits
          : [
              {
                'id': row['artistId'],
                'name': row['artist'],
                'pic': row['artistPic'],
              },
            ];
      for (final credit in artists) {
        final artist = credit is Map ? _artist(credit) : null;
        if (artist != null && !_dailyArtists.containsKey(artist.ref.id)) {
          _dailyArtists[artist.ref.id] = artist;
        }
      }
    }
  }

  Future<Page<T>> _daily<T extends MusicEntity>(
    CatalogQuery query,
    String kind,
    Map<String, T> items,
  ) async {
    final key = jsonEncode(['daily', kind, query.limit]);
    final offset = _offset(key, query.cursor);
    await _loadDaily();
    final next = offset + query.limit;
    return Page<T>(
      items.values.skip(offset).take(query.limit).toList(),
      nextCursor: next < items.length ? jsonEncode([key, next]) : null,
    );
  }

  int _offset(String key, String? cursor) {
    if (cursor == null) return 0;
    final state = jsonDecode(cursor);
    if (state is! List ||
        state.length != 2 ||
        state[0] != key ||
        state[1] is! int ||
        (state[1] as int) <= 0 ||
        (state[1] as int) > 10000) {
      throw const FormatException('Invalid Bodian page cursor');
    }
    return state[1] as int;
  }

  Future<Page<T>> _page<T extends MusicEntity>(
    String path,
    String text,
    int limit,
    String? cursor,
    T? Function(Map) convert, {
    bool search = false,
    bool authenticated = false,
    String field = 'resultList',
    String? source,
  }) async {
    final key = jsonEncode([path, text, limit, authenticated, source]);
    final offset = _offset(key, cursor);
    final page = offset ~/ limit;
    final data = await _request(
      path,
      authenticated: authenticated,
      query: {
        if (source != null) 'source': source,
        'pn': (search ? page : page + 1).toString(),
        'rn': '$limit',
        if (search) 'keyword': text,
        if (search) 'correct': '1',
      },
    );
    final rows = data?[field];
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
    if (authenticated &&
        total != null &&
        rows.length < limit &&
        offset + rows.length < total) {
      throw StateError('Incomplete Bodian personal library');
    }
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
    // A partial personal list must never be reported as complete to the host.
    if (authenticated && more && next > 10000) {
      throw StateError('Incomplete Bodian personal library');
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
  Future<Page<ArtworkReference>> queryArtwork(CatalogQuery query) async {
    const empty = Page<ArtworkReference>([]);
    final item = query.item;
    if (item == null ||
        item.scope != ResourceScope.catalog ||
        item.sourceId != 'bodian' ||
        item.kind != MusicResourceKind.artwork ||
        query.artworkRendition != 'primary' ||
        query.artworkVersion == null)
      return empty;
    final parts = item.id.split(':');
    if (parts.length != 2 || parts.last.isEmpty) return empty;
    CatalogQuery exact(MusicResourceKind kind) => CatalogQuery(
      item: ResourceId(
        'bodian',
        kind,
        parts.last,
        scope: ResourceScope.catalog,
      ),
    );
    final List<MusicEntity> rows;
    if (parts.first == 'track') {
      rows = (await queryTracks(exact(MusicResourceKind.track))).items;
    } else if (parts.first == 'artist') {
      rows = (await queryArtists(exact(MusicResourceKind.artist))).items;
    } else if (parts.first == 'album') {
      rows = (await queryAlbums(exact(MusicResourceKind.album))).items;
    } else if (parts.first == 'playlist') {
      rows = (await _fetchRecommended()).values.toList();
    } else {
      return empty;
    }
    for (final row in rows) {
      if (row.ref.id != parts.last) continue;
      final data = row.extra['artwork'];
      if (data is! Map) return empty;
      final cover = ArtworkReference.fromWire(item.sourceId, data);
      if (cover.ref.id == item.id &&
          cover.version == query.artworkVersion &&
          cover.rendition == query.artworkRendition)
        return Page<ArtworkReference>([cover]);
    }
    return empty;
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
      if (query.text.trim().isEmpty) {
        return _daily<Track>(query, 'tracks', _dailyTracks);
      }
      return (await searchPage(
        SearchPageRequest(query.text, limit: query.limit, cursor: query.cursor),
      )).tracks;
    }
    if (parent.kind == MusicResourceKind.playlist) {
      final parts = parent.id.split('-');
      final personal = parent.scope == ResourceScope.account;
      if (parent.sourceId != 'bodian' ||
          parent.scope == null ||
          parts.length != 2 ||
          (parts.first != '4' && !(personal && parts.first == '5'))) {
        throw const FormatException('Invalid Bodian playlist');
      }
      return _page<Track>(
        '/api/service/playlist/${_id(parts.last)}/musicList',
        query.text.trim(),
        query.limit,
        query.cursor,
        _track,
        authenticated: personal,
        source: parts.first,
        field: 'list',
      );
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
    if (query.parent != null) return const Page<Artist>([]);
    if (text.isEmpty) return _daily<Artist>(query, 'artists', _dailyArtists);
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
    if (parent == null) {
      if (query.text.trim().isEmpty) {
        return _daily<Album>(query, 'albums', _dailyAlbums);
      }
      final tracks = await queryTracks(query);
      final albums = <String, Album>{};
      for (final track in tracks.items) {
        _addAlbum(albums, track);
      }
      return Page<Album>(albums.values.toList(), nextCursor: tracks.nextCursor);
    }
    if (parent.kind != MusicResourceKind.artist) {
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

  void _addPlaylists(
    Map<String, Playlist> lists,
    Object? rows,
    String source,
    bool personal,
  ) {
    if (rows is! List) throw const FormatException('Missing Bodian playlists');
    for (final row in rows) {
      if (row is! Map || _int(row['sourceType']) == 6 || row['isFond'] == true)
        continue;
      final id = _ref(MusicResourceKind.playlist, row['id']);
      final name = bodianString(row['name']);
      if (id == null || name == null) continue;
      final key = '$source-${id.id}';
      final ref = ResourceId(
        'bodian',
        MusicResourceKind.playlist,
        key,
        scope: personal ? ResourceScope.account : ResourceScope.catalog,
      );
      lists[key] = Playlist(
        ref,
        name,
        extra: {
          'artist': bodianString(row['creatorName']),
          'trackCount': _int(row['musicCount'] ?? row['musicCnt']),
          'artwork': _cover(ref, _artwork(row['pic'])),
        },
      );
    }
  }

  Page<Playlist> _playlistPage(
    CatalogQuery query,
    Map<String, Playlist> playlists,
    bool personal,
  ) {
    final text = query.text.trim().toLowerCase();
    final key = jsonEncode(['playlists', personal, text, query.limit]);
    final offset = _offset(key, query.cursor);
    final matches = playlists.values
        .where(
          (item) => query.item != null
              ? item.ref.id == query.item!.id
              : item.title.toLowerCase().contains(text),
        )
        .toList();
    final next = offset + query.limit;
    return Page<Playlist>(
      matches.skip(offset).take(query.limit).toList(),
      nextCursor: next < matches.length ? jsonEncode([key, next]) : null,
    );
  }

  @override
  Future<Page<Playlist>> queryPlaylists(CatalogQuery query) async {
    if (query.parent != null) return const Page<Playlist>([]);
    if (query.item?.scope == ResourceScope.account) return _myPlaylists(query);
    if (_recommended.isEmpty) _recommended.addAll(await _fetchRecommended());
    return _playlistPage(query, _recommended, false);
  }

  Future<Map<String, Playlist>> _fetchRecommended() async {
    final lists = <String, Playlist>{};
    final data = await _request('/api/service/finds/playlist');
    final groups = data?['lists'];
    if (groups is! List) throw const FormatException('Missing playlist groups');
    for (final group in groups) {
      if (group is Map) _addPlaylists(lists, group['playLists'], '4', false);
    }
    return lists;
  }

  Future<Page<Playlist>> _myPlaylists(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      String? cursor;
      do {
        final page = await _myPlaylists(
          CatalogQuery(limit: 50, cursor: cursor),
        );
        for (final playlist in page.items) {
          if (playlist.ref.id == item.id) return Page<Playlist>([playlist]);
        }
        cursor = page.nextCursor;
      } while (cursor != null);
      return const Page<Playlist>([]);
    }
    final text = query.text.trim().toLowerCase();
    final key = jsonEncode(['personal-playlists', text, query.limit]);
    final String? continuation = query.cursor;
    if (continuation != null && continuation.startsWith('saved:')) {
      final state = jsonDecode(continuation.substring(6));
      if (state is! List || state.length != 2 || state[0] != key) {
        throw const FormatException('Invalid personal playlist cursor');
      }
      final result = await _page<Playlist>(
        _collected,
        text,
        query.limit,
        state[1] as String?,
        (row) {
          final playlists = <String, Playlist>{};
          _addPlaylists(playlists, [row], '4', true);
          return playlists.values.firstOrNull;
        },
        authenticated: true,
        field: 'playLists',
      );
      return Page<Playlist>(
        result.items,
        nextCursor: result.nextCursor == null
            ? null
            : 'saved:${jsonEncode([key, result.nextCursor])}',
      );
    }
    final offset = _offset(key, continuation);
    final owned = await _request(
      '/api/service/playlist/userCreate',
      authenticated: true,
    );
    final lists = <String, Playlist>{};
    _addPlaylists(lists, owned?['playLists'], '5', true);
    final matches = lists.values
        .where((item) => item.title.toLowerCase().contains(text))
        .toList();
    final next = offset + query.limit;
    if (matches.length > offset) {
      return Page<Playlist>(
        matches.skip(offset).take(query.limit).toList(),
        nextCursor: next < matches.length
            ? jsonEncode([key, next])
            : 'saved:${jsonEncode([key, null])}',
      );
    }
    return _myPlaylists(
      CatalogQuery(
        text: text,
        limit: query.limit,
        cursor: 'saved:${jsonEncode([key, null])}',
      ),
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
        media.host.isEmpty ||
        media.hasPort) {
      throw StateError('Bodian returned no valid HTTPS media URL');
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
    if (!await _context.isSignedIn()) throw StateError('Sign in first');
    final profile = _profile;
    if (profile == null) throw StateError('Bodian profile unavailable');
    _profile = null;
    return profile;
  }

  @override
  Future<Page<CatalogItem>> queryFavorites(
    MusicResourceKind kind,
    CatalogQuery query,
  ) async {
    if (kind == MusicResourceKind.playlist &&
        query.parent == null &&
        query.item == null) {
      return _myPlaylists(query);
    }
    if (query.parent != null ||
        query.item != null ||
        (kind != MusicResourceKind.track && kind != MusicResourceKind.album)) {
      throw const FormatException('Unsupported favorites query');
    }
    final songs = kind == MusicResourceKind.track;
    var path = _collected;
    String? source;
    if (songs) {
      final liked = await _request(
        '/api/service/playlist/fond',
        authenticated: true,
      );
      final id = _id(bodianString(liked?['id']) ?? '');
      source = bodianString(liked?['sourceType']) ?? '5';
      path = '/api/service/playlist/$id/musicList';
    }
    // Saved albums are mixed with playlists. Skip empty batches within one request.
    var cursor = query.cursor;
    for (var batch = 1; ; batch++) {
      final result = await _page<MusicEntity>(
        path,
        query.text.trim(),
        query.limit,
        cursor,
        songs ? _track : _savedAlbum,
        authenticated: true,
        source: source,
        field: songs ? 'list' : 'playLists',
      );
      cursor = result.nextCursor;
      if (result.items.isNotEmpty || cursor == null || batch == 10)
        return result;
    }
  }

  Album? _savedAlbum(Map row) =>
      _int(row['sourceType']) == 6 ? _album(row) : null;

  @override
  Future<bool> isFavorite(ResourceId ref) async {
    final id = _checkedId(ref, MusicResourceKind.track);
    String? cursor;
    do {
      final page = await queryFavorites(
        MusicResourceKind.track,
        CatalogQuery(limit: 50, cursor: cursor),
      );
      if (page.items.any((item) => item.ref.id == id)) return true;
      cursor = page.nextCursor;
    } while (cursor != null);
    return false;
  }

  @override
  Future<void> setFavorite(ResourceId ref, bool favorite) async {
    final id = _checkedId(ref, MusicResourceKind.track);
    final liked = await _request(
      '/api/service/playlist/fond',
      authenticated: true,
    );
    final playlistId = _id(bodianString(liked?['id']) ?? '');
    await _request(
      favorite
          ? '/api/service/playlist/music'
          : '/api/service/playlist/music/delete',
      authenticated: true,
      post: true,
      body: {
        'playListId': int.parse(playlistId),
        'musicIdList': [int.parse(id)],
      },
    );
  }
}
