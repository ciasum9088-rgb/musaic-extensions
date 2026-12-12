import 'dart:convert';

import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

import 'relay_api.dart';

const _sourceId = 'public_catalog';
const _sourceName = 'Public Catalog';
const _trackIdPattern = r'[1-9][0-9]{0,17}';
const _artistIdPattern = r'[1-9][0-9]{0,17}';
const _albumIdPattern = r'[1-9][0-9]{0,17}';
const _supportsAlbums = true;
const _mediaOrigins = <String>[];

class PublicCatalogExtension
    implements
        MusicSourceExtension,
        PagedSearchCapability,
        TracksCapability,
        ArtistsCapability,
        AlbumsCapability,
        LyricsCapability,
        PlaybackCapability {
  late CatalogApi _api;

  @override
  Future<void> initialize(ExtensionContext context) async {
    _api = CatalogApi(context);
  }

  @override
  Future<void> dispose() async {}

  ResourceId _ref(MusicResourceKind kind, String id) =>
      ResourceId(_sourceId, kind, id, scope: ResourceScope.catalog);

  String _checkedId(ResourceId ref, MusicResourceKind kind, String pattern) {
    if (ref.sourceId != _sourceId ||
        ref.scope == ResourceScope.account ||
        ref.kind != kind) {
      throw const FormatException('Invalid catalog resource');
    }
    return _id(ref.id, pattern);
  }

  String _id(String id, String pattern) {
    final match = RegExp('^(?:$pattern)\$').firstMatch(id);
    if (match == null || match.end != id.length) {
      throw const FormatException('Invalid media id');
    }
    return id;
  }

  Track _track(Map row) {
    final album = row['albumId'];
    return Track(
      _ref(MusicResourceKind.track, _id(row['id'] as String, _trackIdPattern)),
      row['title'] as String,
      album: _supportsAlbums && album is String
          ? _ref(MusicResourceKind.album, _id(album, _albumIdPattern))
          : null,
      extra: {
        'artist': row['artist'],
        'durationMs': row['durationMs'],
        'artworkUrl': row['artworkUrl'],
      },
    );
  }

  Artist _artist(Map row) => Artist(
    _ref(MusicResourceKind.artist, _id(row['id'] as String, _artistIdPattern)),
    row['title'] as String,
    extra: {'artworkUrl': row['artworkUrl']},
  );

  Album _album(Map row) => Album(
    _ref(MusicResourceKind.album, _id(row['id'] as String, _albumIdPattern)),
    row['title'] as String,
    extra: {'artist': row['artist'], 'artworkUrl': row['artworkUrl']},
  );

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
        throw const FormatException('Invalid catalog cursor');
      }
      offset = state[1] as int;
    }
    final value = await _api.read(path, {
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
  Future<Page<Track>> queryTracks(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final key = _checkedId(item, MusicResourceKind.track, _trackIdPattern);
      final row = await _api.read('/v1/tracks/$key');
      return Page<Track>(row == null || row['id'] != key ? [] : [_track(row)]);
    }
    final parent = query.parent;
    if (parent == null) {
      return (await searchPage(
        SearchPageRequest(query.text, limit: query.limit, cursor: query.cursor),
      )).tracks;
    }
    String path;
    if (parent.kind == MusicResourceKind.artist) {
      final key = _checkedId(
        parent,
        MusicResourceKind.artist,
        _artistIdPattern,
      );
      path = '/v1/artists/$key/tracks';
    } else if (_supportsAlbums && parent.kind == MusicResourceKind.album) {
      final key = _checkedId(parent, MusicResourceKind.album, _albumIdPattern);
      path = '/v1/albums/$key/tracks';
    } else {
      return const Page<Track>([]);
    }
    return _page<Track>(
      path,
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
      final key = _checkedId(item, MusicResourceKind.artist, _artistIdPattern);
      final row = await _api.read('/v1/artists/$key');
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
    if (!_supportsAlbums) return const Page<Album>([]);
    final item = query.item;
    if (item != null) {
      final key = _checkedId(item, MusicResourceKind.album, _albumIdPattern);
      final row = await _api.read('/v1/albums/$key');
      return Page<Album>(row == null || row['id'] != key ? [] : [_album(row)]);
    }
    final parent = query.parent;
    if (parent == null || parent.kind != MusicResourceKind.artist)
      return const Page<Album>([]);
    final key = _checkedId(parent, MusicResourceKind.artist, _artistIdPattern);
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

  LyricsCandidate _candidate(String id, LyricsRecording recording) =>
      LyricsCandidate(
        id,
        recording,
        origin: const LyricsOrigin(name: _sourceName, id: _sourceId),
      );

  LyricsCandidate _trackCandidate(Track track) => _candidate(
    track.ref.id,
    LyricsRecording(
      title: track.title,
      artist: track.extra['artist'] as String?,
      identifiers: {_sourceId: track.ref.id},
    ),
  );

  @override
  Future<List<LyricsCandidate>> queryLyrics(LyricsQuery query) async {
    final key = query.recording?.identifiers[_sourceId];
    if (query.kind == LyricsQueryKind.lookup && key != null) {
      final row = await _api.read('/v1/tracks/${_id(key, _trackIdPattern)}');
      if (row != null && row['id'] == key)
        return [_trackCandidate(_track(row))];
      final lyric = (await fetchLyrics(key))?.document;
      if (lyric == null) return [];
      return [
        _candidate(
          key,
          lyric.recording ?? LyricsRecording(identifiers: {_sourceId: key}),
        ),
      ];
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
    return page.tracks.items.map(_trackCandidate).toList();
  }

  @override
  Future<LyricsPayload?> fetchLyrics(String id) =>
      _api.lyrics(_id(id, _trackIdPattern));

  // Optional playback.
  @override
  Future<PlayableResource> resolve(ResourceId track) async {
    final key = _checkedId(track, MusicResourceKind.track, _trackIdPattern);
    final row = await _api.read('/v1/playback/$key');
    final value = row?['url'];
    final media = value is String ? Uri.tryParse(value) : null;
    if (media == null ||
        media.scheme != 'https' ||
        media.userInfo.isNotEmpty ||
        media.hasFragment ||
        !_mediaOrigins.contains(media.origin)) {
      throw StateError('No playable URL on an approved media origin');
    }
    return PlayableResource(
      track,
      value as String,
      kind: row?['preview'] == true
          ? PlaybackKind.preview
          : PlaybackKind.fullTrack,
    );
  }
}
