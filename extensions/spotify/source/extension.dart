import 'dart:convert';

import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const _searchWindow = 1000;
const _maxOffset = 0x7fffffff;

class SpotifyExtension
    implements
        MusicSourceExtension,
        AccountCapability,
        SearchCapability,
        PagedSearchCapability,
        TracksCapability,
        ArtistsCapability,
        AlbumsCapability,
        PlaylistsCapability,
        ArtworkCapability,
        FavoritesCapability {
  late ExtensionContext _context;

  @override
  Future<void> initialize(ExtensionContext context) async {
    _context = context;
  }

  @override
  Future<void> dispose() async {}

  @override
  Future<ExtensionUser> currentUser() async {
    final profile = _map(await _request('/v1/me'));
    final id = _text(profile['account_id']) ?? _text(profile['id']);
    if (id == null) throw const FormatException('Spotify account ID missing');
    return ExtensionUser(
      id,
      _text(profile['display_name']) ?? 'Spotify',
      avatarUrl: _image(profile['images']),
    );
  }

  @override
  Future<SearchResult> search(String query) =>
      searchPage(SearchPageRequest(query));

  @override
  Future<SearchResult> searchPage(SearchPageRequest request) async {
    final query = CatalogQuery(
      text: request.query,
      limit: request.limit,
      cursor: request.cursor,
    );
    return SearchResult(await _search<Track>('track', query, _track));
  }

  @override
  Future<Page<Track>> queryTracks(CatalogQuery query) {
    final item = query.item;
    if (item != null) return _one<Track>(item, _track);
    final parent = query.parent;
    if (parent == null) {
      if (query.text.trim().isEmpty) return _savedTracks(query);
      return _search<Track>('track', query, _track);
    }
    if (parent.kind == MusicResourceKind.album) {
      return _page<Track>(
        '/v1/albums/${_id(parent)}/tracks',
        query,
        (row) => _track(row, album: parent),
      );
    }
    if (parent.kind == MusicResourceKind.playlist) {
      return _page<Track>(
        '/v1/playlists/${_id(parent)}/items',
        query,
        (row) => _track(_map(row['item'] ?? row['track'])),
      );
    }
    return Future.value(const Page<Track>([]));
  }

  @override
  Future<Page<Artist>> queryArtists(CatalogQuery query) {
    final item = query.item;
    if (item != null) return _one<Artist>(item, _artist);
    if (query.parent != null) return Future.value(const Page<Artist>([]));
    return _search<Artist>('artist', query, _artist);
  }

  @override
  Future<Page<Album>> queryAlbums(CatalogQuery query) {
    final item = query.item;
    if (item != null) return _one<Album>(item, _album);
    final parent = query.parent;
    if (parent != null) {
      if (parent.kind != MusicResourceKind.artist) {
        return Future.value(const Page<Album>([]));
      }
      return _page<Album>('/v1/artists/${_id(parent)}/albums', query, _album);
    }
    if (query.text.trim().isEmpty) return _savedAlbums(query);
    return _search<Album>('album', query, _album);
  }

  @override
  Future<Page<Playlist>> queryPlaylists(CatalogQuery query) {
    final item = query.item;
    if (item != null) return _one<Playlist>(item, _playlist);
    if (query.parent != null) return Future.value(const Page<Playlist>([]));
    if (query.text.trim().isEmpty) {
      return _savedPlaylists(query);
    }
    return _search<Playlist>('playlist', query, _playlist);
  }

  @override
  Future<Page<ArtworkReference>> queryArtwork(CatalogQuery query) async {
    if (query.cursor != null) return const Page<ArtworkReference>([]);
    final item = query.item;
    var owner = query.parent;
    if (item != null) {
      final parts = item.id.split(':');
      if (parts.length != 2) return const Page<ArtworkReference>([]);
      owner = ResourceId(
        'spotify',
        MusicResourceKind.values.byName(parts[0]),
        parts[1],
        scope: item.scope,
      );
    }
    if (owner == null || owner.kind == MusicResourceKind.artwork) {
      return const Page<ArtworkReference>([]);
    }
    if (owner.kind == MusicResourceKind.playlist &&
        owner.scope == ResourceScope.catalog &&
        await _context.isSignedIn()) {
      return const Page<ArtworkReference>([]);
    }
    final row = await _details(owner);
    final title = _text(row['name']);
    if (title == null || !_matches(title, query.text.trim().toLowerCase())) {
      return const Page<ArtworkReference>([]);
    }
    final images = owner.kind == MusicResourceKind.track
        ? _map(row['album'])['images']
        : row['images'];
    final cover = _cover(owner, images);
    if (cover == null ||
        (query.artworkVersion != null &&
            (query.artworkVersion != cover.version ||
                query.artworkRendition != cover.rendition))) {
      return const Page<ArtworkReference>([]);
    }
    return Page<ArtworkReference>([cover]);
  }

  @override
  Future<Page<CatalogItem>> queryFavorites(
    MusicResourceKind kind,
    CatalogQuery query,
  ) async {
    if (!await _context.isSignedIn()) throw StateError('Sign in first');
    if (kind == MusicResourceKind.playlist &&
        query.item == null &&
        query.parent == null) {
      return _savedPlaylists(query);
    }
    if (kind != MusicResourceKind.track && kind != MusicResourceKind.album) {
      throw const FormatException('Unsupported Spotify favorite type');
    }
    final item = query.item;
    if (item != null && !await isFavorite(item)) {
      return const Page<CatalogItem>([]);
    }
    if (query.parent != null) return const Page<CatalogItem>([]);
    if (kind == MusicResourceKind.track) {
      if (item != null) return _one<Track>(item, _track);
      return _savedTracks(query);
    }
    if (item != null) return _one<Album>(item, _album);
    return _savedAlbums(query);
  }

  @override
  Future<bool> isFavorite(ResourceId ref) async {
    final data = await _request(
      '/v1/me/library/contains',
      parameters: _libraryArgs(ref),
    );
    if (data is! List || data.length != 1 || data.single is! bool) {
      throw const FormatException('Invalid Spotify library status');
    }
    return data.single as bool;
  }

  @override
  Future<void> setFavorite(ResourceId ref, bool favorite) async {
    await _request(
      '/v1/me/library',
      parameters: _libraryArgs(ref),
      method: favorite ? 'PUT' : 'DELETE',
    );
  }

  Map<String, String> _libraryArgs(ResourceId ref) {
    if (ref.kind != MusicResourceKind.track &&
        ref.kind != MusicResourceKind.album &&
        ref.kind != MusicResourceKind.playlist) {
      throw const FormatException('Unsupported Spotify favorite type');
    }
    return {'uris': 'spotify:${ref.kind.name}:${_id(ref)}'};
  }

  Future<Page<Playlist>> _savedPlaylists(CatalogQuery query) =>
      _page<Playlist>('/v1/me/playlists', query, _playlist);

  Future<Page<Track>> _savedTracks(CatalogQuery query) =>
      _page<Track>('/v1/me/tracks', query, (row) => _track(_map(row['track'])));

  Future<Page<Album>> _savedAlbums(CatalogQuery query) =>
      _page<Album>('/v1/me/albums', query, (row) => _album(_map(row['album'])));

  Future<Map> _details(ResourceId ref) async {
    final id = _id(ref);
    if (!await _context.isSignedIn()) {
      if (ref.scope == ResourceScope.account) return {};
      final uri = Uri.https('open.spotify.com', '/oembed', {
        'url': _sourceUrl(ref),
      });
      final reply = await _context.request('GET', uri.toString());
      if (reply.status == 404) return {};
      if (reply.status != 200) {
        throw StateError('Spotify oEmbed returned HTTP ${reply.status}');
      }
      final data = _map(jsonDecode(reply.body));
      final images = [
        {'url': data['thumbnail_url']},
      ];
      return {
        'id': id,
        'type': ref.kind.name,
        'name': data['title'],
        'images': images,
        if (ref.kind == MusicResourceKind.track) 'album': {'images': images},
        'guest': true,
      };
    }
    final data = await _request(
      '/v1/${ref.kind.name}s/$id',
      allowMissing: true,
    );
    final row = _map(data);
    return row['id'] == id ? {...row, 'guest': false} : {};
  }

  Future<Page<T>> _one<T extends MusicEntity>(
    ResourceId ref,
    T? Function(Map) convert,
  ) async {
    final item = convert(await _details(ref));
    final items = <T>[];
    if (item != null && (ref.scope == null || ref.scope == item.ref.scope)) {
      items.add(item);
    }
    return Page<T>(items);
  }

  Future<Page<T>> _search<T extends MusicEntity>(
    String type,
    CatalogQuery query,
    T? Function(Map) convert,
  ) async {
    final term = query.text.trim();
    if (term.isEmpty) return Page<T>(<T>[]);
    final id = _publicId(term, type);
    if (id != null) {
      if (query.cursor != null)
        throw const FormatException('Invalid Spotify cursor');
      return _one<T>(
        ResourceId('spotify', MusicResourceKind.values.byName(type), id),
        convert,
      );
    }
    if (!await _context.isSignedIn()) {
      throw StateError(
        'Paste a Spotify link for this category or sign in for keyword search',
      );
    }
    return _page<T>('/v1/search', query, convert, searchType: type);
  }

  Future<Page<T>> _page<T extends MusicEntity>(
    String path,
    CatalogQuery query,
    T? Function(Map) convert, {
    String? searchType,
  }) async {
    final term = query.text.trim();
    // Guest oEmbed links expose metadata but have no library or child pages.
    if (searchType == null && !await _context.isSignedIn()) return Page<T>([]);
    final key = jsonEncode([path, searchType, term]);
    final offset = _offset(query.cursor, key);
    var limit = 50;
    if (searchType != null) {
      final remaining = _searchWindow - offset;
      if (remaining <= 0) return Page<T>(<T>[]);
      limit = remaining.clamp(1, 10);
    }
    final size = query.limit.clamp(1, limit);
    final result = _map(
      await _request(
        path,
        parameters: {
          'limit': '$size',
          'offset': '$offset',
          if (searchType != null) 'q': term,
          if (searchType != null) 'type': searchType,
        },
      ),
    );
    final data = searchType == null ? result : _map(result['${searchType}s']);
    final rows = data['items'];
    if (rows is! List || rows.length > size) {
      throw const FormatException('Invalid Spotify page');
    }
    final items = <T>[];
    final needle = term.toLowerCase();
    for (final row in rows) {
      final item = convert(_map(row));
      if (item != null &&
          (searchType != null || _matches(item.title, needle))) {
        items.add(item);
      }
    }
    final next = _nextOffset(data['next'], path, offset);
    final hasNext =
        next != null && (searchType == null || next < _searchWindow);
    return Page<T>(items, nextCursor: hasNext ? jsonEncode([key, next]) : null);
  }

  Future<Object?> _request(
    String path, {
    Map<String, String>? parameters,
    String method = 'GET',
    bool allowMissing = false,
  }) async {
    final uri = Uri.https('api.spotify.com', path, parameters);
    final reply = await _context.requestAuthenticated(method, uri.toString());
    if (allowMissing && reply.status == 404) return null;
    if (reply.status == 429) {
      final seconds = int.tryParse(reply.headers['retry-after'] ?? '');
      if (seconds != null && seconds >= 0) {
        throw StateError(
          'Spotify Web API returned HTTP 429. Retry after $seconds seconds',
        );
      }
    }
    if (reply.status < 200 || reply.status >= 300) {
      throw StateError('Spotify Web API returned HTTP ${reply.status}');
    }
    return reply.body.isEmpty ? null : jsonDecode(reply.body);
  }
}

// Rebuild the target from its ID so tracking parameters and fragments are
// never forwarded and a pasted URL cannot choose the request destination.
String? _publicId(String term, String type) {
  final prefix = 'spotify:$type:';
  if (term.startsWith(prefix)) {
    final id = term.substring(prefix.length);
    return _validId(id) ? id : null;
  }
  final uri = Uri.tryParse(term);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host != 'open.spotify.com' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty)
    return null;
  final path = uri.pathSegments;
  final start =
      path.length == 3 && RegExp(r'^intl-[a-zA-Z-]+$').hasMatch(path.first)
      ? 1
      : 0;
  if (path.length != start + 2 || path[start] != type) return null;
  return _validId(path.last) ? path.last : null;
}

bool _matches(String title, String needle) =>
    needle.isEmpty || title.toLowerCase().contains(needle);

int _offset(String? cursor, String key) {
  if (cursor == null) return 0;
  final state = jsonDecode(cursor);
  if (state is List && state.length == 2 && state[0] == key) {
    final value = state[1];
    if (value is int && value > 0 && value <= _maxOffset) return value;
  }
  throw const FormatException('Invalid Spotify cursor');
}

int? _nextOffset(Object? value, String path, int current) {
  if (value == null) return null;
  final url = value is String ? Uri.tryParse(value) : null;
  final offset = int.tryParse(url?.queryParameters['offset'] ?? '');
  if (url == null ||
      url.scheme != 'https' ||
      url.origin != 'https://api.spotify.com' ||
      url.userInfo.isNotEmpty ||
      url.hasFragment ||
      url.path != path ||
      offset == null ||
      offset <= current ||
      offset > _maxOffset) {
    throw const FormatException('Invalid Spotify pagination link');
  }
  return offset;
}

Map _map(Object? object) => object is Map ? object : {};

String? _text(Object? object) =>
    object is String && object.trim().isNotEmpty ? object : null;

bool _validId(Object? value) =>
    value is String && RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(value);

String _id(ResourceId ref) {
  if (ref.sourceId != 'spotify' || !_validId(ref.id)) {
    throw const FormatException('Invalid Spotify resource ID');
  }
  return ref.id;
}

ResourceScope _scope(MusicResourceKind kind) =>
    kind == MusicResourceKind.playlist
    ? ResourceScope.account
    : ResourceScope.catalog;

ResourceId? _ref(Map row, MusicResourceKind kind) {
  final id = row['id'];
  if (!_validId(id)) return null;
  return ResourceId('spotify', kind, id as String, scope: _scope(kind));
}

String? _image(Object? images) {
  if (images is! List) return null;
  for (final item in images) {
    final value = _text(_map(item)['url']);
    if (value == null) continue;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty) {
      continue;
    }
    if (uri.host == 'mosaic.scdn.co' ||
        (const [
              'i.scdn.co',
              'image-cdn-ak.spotifycdn.com',
              'image-cdn-fa.spotifycdn.com',
            ].contains(uri.host) &&
            uri.path.startsWith('/image/'))) {
      return value;
    }
  }
  return null;
}

ArtworkReference? _cover(ResourceId owner, Object? images) {
  final url = _image(images);
  if (url == null) return null;
  final scope = owner.scope ?? _scope(owner.kind);
  final path = Uri.parse(url).path;
  final version =
      scope == ResourceScope.catalog &&
          RegExp(r'^/image/[a-zA-Z0-9][a-zA-Z0-9._-]{0,255}$').hasMatch(path)
      ? path.substring(7)
      : null;
  return ArtworkReference(
    ResourceId(
      'spotify',
      MusicResourceKind.artwork,
      '${owner.kind.name}:${owner.id}',
      scope: scope,
    ),
    url,
    version: version,
    rendition: version == null ? null : 'primary',
  );
}

Object? _artwork(ResourceId owner, Object? images) {
  final cover = _cover(owner, images);
  if (cover == null) return null;
  return cover.version == null ? cover.url : cover.toWire();
}

String? _credits(Object? value) {
  if (value is! List) return null;
  final names = <String>[];
  for (final artist in value) {
    final name = _text(_map(artist)['name']);
    if (name != null) names.add(name);
  }
  return names.isEmpty ? null : names.join(', ');
}

String _sourceUrl(ResourceId ref) =>
    'https://open.spotify.com/${ref.kind.name}/${ref.id}';

Track? _track(Map row, {ResourceId? album}) {
  final type = row['type'];
  if (row['is_local'] == true || (type != null && type != 'track')) return null;
  final ref = _ref(row, MusicResourceKind.track);
  final title = _text(row['name']);
  if (ref == null || title == null) return null;
  final parent = _map(row['album']);
  return Track(
    ref,
    title,
    album: _ref(parent, MusicResourceKind.album) ?? album,
    extra: {
      'sourceUrl': _sourceUrl(ref),
      'artwork': _artwork(ref, parent['images']),
      'artist': _credits(row['artists']),
      'durationMs': row['duration_ms'],
      'albumTitle': _text(parent['name']),
      'isrc': _text(_map(row['external_ids'])['isrc']),
    },
  );
}

Artist? _artist(Map row) {
  final ref = _ref(row, MusicResourceKind.artist);
  final name = _text(row['name']);
  if (ref == null || name == null) return null;
  return Artist(
    ref,
    name,
    extra: {
      'sourceUrl': _sourceUrl(ref),
      'artwork': _artwork(ref, row['images']),
    },
  );
}

Album? _album(Map row) {
  final ref = _ref(row, MusicResourceKind.album);
  final name = _text(row['name']);
  if (ref == null || name == null) return null;
  return Album(
    ref,
    name,
    extra: {
      'sourceUrl': _sourceUrl(ref),
      'artist': _credits(row['artists']),
      'artwork': _artwork(ref, row['images']),
      'releaseDate': _text(row['release_date']),
      'trackCount': row['total_tracks'],
    },
  );
}

Playlist? _playlist(Map row) {
  final key = _ref(row, MusicResourceKind.playlist);
  if (key == null) return null;
  final ref = row['guest'] == true
      ? ResourceId(
          'spotify',
          MusicResourceKind.playlist,
          key.id,
          scope: ResourceScope.catalog,
        )
      : key;
  final name = _text(row['name']);
  if (name == null) return null;
  return Playlist(
    ref,
    name,
    extra: {
      'sourceUrl': _sourceUrl(ref),
      'artwork': _artwork(ref, row['images']),
      'trackCount': _map(row['items'] ?? row['tracks'])['total'],
    },
  );
}
