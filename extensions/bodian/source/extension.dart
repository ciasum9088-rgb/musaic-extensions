import 'dart:convert';

import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const _origin = 'https://bodian.example.org';
const _mediaOrigins = <String>[];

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
        ArtistsCapability,
        LyricsCapability,
        PlaybackCapability {
  late ExtensionContext _context;

  @override
  Future<void> initialize(ExtensionContext context) async {
    _context = context;
  }

  @override
  Future<void> dispose() async {}

  Future<Map?> _read(
    String path, [
    Map<String, String> query = const {},
  ]) async {
    final uri = Uri.parse(
      '$_origin$path',
    ).replace(queryParameters: query.isEmpty ? null : query);
    final response = await _context.request('GET', uri.toString());
    if (response.status == 404) return null;
    final value = jsonDecode(response.body);
    if (value is! Map) throw const FormatException('Invalid Bodian response');
    if (response.status != 200) {
      throw StateError(
        'Bodian request failed: ${value['error'] ?? response.status}',
      );
    }
    return value;
  }

  ResourceId _ref(MusicResourceKind kind, String id) =>
      ResourceId('bodian', kind, id, scope: ResourceScope.catalog);

  String _checkedId(ResourceId ref, MusicResourceKind kind) {
    if (ref.sourceId != 'bodian' ||
        ref.scope == ResourceScope.account ||
        ref.kind != kind) {
      throw const FormatException('Invalid Bodian resource');
    }
    return _id(ref.id);
  }

  String _id(String id) {
    if (!RegExp(r'^[1-9][0-9]{0,17}$').hasMatch(id)) {
      throw const FormatException('Invalid Bodian media id');
    }
    return id;
  }

  Track _track(Map row) {
    final album = row['albumId'];
    final ref = _ref(MusicResourceKind.track, row['id'] as String);
    return Track(
      ref,
      row['title'] as String,
      album: album is String ? _ref(MusicResourceKind.album, album) : null,
      extra: {
        'artist': row['artist'],
        'durationMs': row['durationMs'],
        'artwork': _cover(ref, row['artworkUrl']),
      },
    );
  }

  Artist _artist(Map row) {
    final ref = _ref(MusicResourceKind.artist, row['id'] as String);
    return Artist(
      ref,
      row['title'] as String,
      extra: {'artwork': _cover(ref, row['artworkUrl'])},
    );
  }

  Album _album(Map row) {
    final ref = _ref(MusicResourceKind.album, row['id'] as String);
    return Album(
      ref,
      row['title'] as String,
      extra: {
        'artist': row['artist'],
        'artwork': _cover(ref, row['artworkUrl']),
      },
    );
  }

  Future<Page<T>> _page<T>(
    String path,
    String text,
    int limit,
    String? cursor,
    T Function(Map) convert,
  ) async {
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
    final value = await _read(path, {
      'q': text,
      'limit': '$limit',
      'offset': '$offset',
    });
    final items = <T>[];
    final raw = value?['items'];
    if (raw is List) {
      for (final row in raw.take(limit)) {
        if (row is Map && row['id'] is String && row['title'] is String) {
          items.add(convert(row));
        }
      }
    }
    final next = value?['nextOffset'];
    return Page<T>(
      items,
      nextCursor: next is int && next > offset && next <= 10000
          ? jsonEncode([key, next])
          : null,
    );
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
        '/v1/tracks',
        text,
        request.limit,
        request.cursor,
        _track,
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
      final key = _checkedId(item, MusicResourceKind.track);
      final row = await _read('/v1/tracks/$key');
      return Page<Track>(row == null || row['id'] != key ? [] : [_track(row)]);
    }
    final parent = query.parent;
    if (parent != null) {
      if (parent.kind == MusicResourceKind.artist ||
          parent.kind == MusicResourceKind.album) {
        final key = _checkedId(parent, parent.kind);
        return _page<Track>(
          '/v1/${parent.kind.name}s/$key/tracks',
          query.text.trim(),
          query.limit,
          query.cursor,
          _track,
        );
      }
      return const Page<Track>([]);
    }
    return (await searchPage(
      SearchPageRequest(query.text, limit: query.limit, cursor: query.cursor),
    )).tracks;
  }

  @override
  Future<Page<Artist>> queryArtists(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final key = _checkedId(item, MusicResourceKind.artist);
      final row = await _read('/v1/artists/$key');
      return Page<Artist>(
        row == null || row['id'] != key ? [] : [_artist(row)],
      );
    }
    final text = query.text.trim();
    if (query.parent != null || text.isEmpty) return const Page<Artist>([]);
    return _page<Artist>(
      '/v1/artists',
      text,
      query.limit,
      query.cursor,
      _artist,
    );
  }

  @override
  Future<Page<Album>> queryAlbums(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final key = _checkedId(item, MusicResourceKind.album);
      final row = await _read('/v1/albums/$key');
      return Page<Album>(row == null || row['id'] != key ? [] : [_album(row)]);
    }
    final parent = query.parent;
    if (parent == null || parent.kind != MusicResourceKind.artist) {
      return const Page<Album>([]);
    }
    final key = _checkedId(parent, MusicResourceKind.artist);
    return _page<Album>(
      '/v1/artists/$key/albums',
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
      final row = await _read('/v1/tracks/${_id(key)}');
      return row == null || row['id'] != key ? [] : [_candidate(_track(row))];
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
    final row = await _read('/v1/lyrics/${_id(id)}');
    return row == null
        ? null
        : LyricsPayload.canonical(LyricsDocument.fromWire(row));
  }

  // Playback implementation.
  @override
  Future<PlayableResource> resolve(ResourceId track) async {
    final key = _checkedId(track, MusicResourceKind.track);
    final row = await _read('/v1/playback/$key');
    final value = row?['url'];
    final media = value is String ? Uri.tryParse(value) : null;
    if (media == null ||
        media.scheme != 'https' ||
        media.userInfo.isNotEmpty ||
        media.hasFragment ||
        !_mediaOrigins.contains(media.origin)) {
      throw StateError(
        'Bodian returned no playable URL on an approved media origin',
      );
    }
    return PlayableResource(track, value as String);
  }
}
