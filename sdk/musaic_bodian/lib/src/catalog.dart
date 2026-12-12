part of '../musaic_bodian.dart';

base mixin _BodianCatalog on MusicProvider {
  BodianApi get _api;

  @override
  Future<Page<Track>> search(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    final keyword = query.trim();
    if (keyword.isEmpty) return Page(items: const [], nextOffset: offset);
    return _catalogPage(
      '/api/search/music/list',
      {'keyword': keyword, 'correct': '1'},
      _track,
      limit: limit,
      offset: offset,
      firstPage: 0,
      searchCursor: true,
    );
  }

  @override
  Future<Page<Artist>> searchArtists(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    final keyword = query.trim();
    if (keyword.isEmpty) return Page(items: const [], nextOffset: offset);
    return _catalogPage(
      '/api/search/artist/list',
      {'keyword': keyword, 'correct': '1'},
      _artist,
      limit: limit,
      offset: offset,
      firstPage: 0,
    );
  }

  @override
  Future<Artist> artist(String artistId) async {
    final data = await _api.call('/api/service/artist/${_id(artistId)}');
    final found = _artist(at(data, '/data/artistInfo'));
    if (found == null || found.id != artistId) {
      throw const MusicSdkException(
        'unavailable',
        'Bodian artist record missing',
      );
    }
    return found;
  }

  @override
  Future<Page<Track>> artistTracks(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) => _catalogPage(
    '/api/service/artist/music/${_id(artistId)}',
    const {},
    _track,
    limit: limit,
    offset: offset,
  );

  @override
  Future<Page<Collection>> artistAlbums(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) => _catalogPage(
    '/api/service/artist/album/${_id(artistId)}',
    const {},
    (row) => _collection(row, CollectionKind.album, 6),
    limit: limit,
    offset: offset,
  );

  @override
  Future<Collection> album(String albumId) async {
    final data = await _api.call('/api/service/album/${_id(albumId)}');
    final found = _collection(
      at(data, '/data/albumInfo'),
      CollectionKind.album,
      6,
    );
    if (found == null || found.id != albumId) {
      throw const MusicSdkException(
        'unavailable',
        'Bodian album record missing',
      );
    }
    return found;
  }

  @override
  Future<TrackCatalog> trackCatalog(Track track) async {
    requireTrack(track);
    if (track.albumId != null &&
        track.artists.isNotEmpty &&
        track.artists.every((credit) => credit.id.isNotEmpty)) {
      return super.trackCatalog(track);
    }
    return super.trackCatalog(await trackDetails(track.id));
  }

  /// Loads a single track by its Bodian ID.
  Future<Track> trackDetails(String trackId) async {
    final data = await _api.call(
      '/api/service/music/info',
      query: {'musicId': _id(trackId)},
    );
    final found = _track(data['data']);
    if (found == null || found.id != trackId) {
      throw const MusicSdkException(
        'unavailable',
        'Bodian track record missing',
      );
    }
    return found;
  }

  /// Fetches one page of public album tracks.
  Future<Page<Track>> albumTracks(
    String albumId, {
    int limit = 20,
    int offset = 0,
  }) => _catalogPage(
    '/api/service/album/music/${_id(albumId)}',
    const {},
    _track,
    limit: limit,
    offset: offset,
  );

  @override
  Uri sizedCover(Uri url, int size) {
    if (!RegExp(r'^img\d*\.kuwo\.cn$').hasMatch(url.host)) return url;
    final parts = url.pathSegments.toList();
    if (parts.length < 4 ||
        parts[0] != 'star' ||
        (parts[1] != 'albumcover' && parts[1] != 'starheads'))
      return url;
    final current = int.tryParse(parts[2]);
    if (current == null) return url;
    parts[2] =
        (size <= 256
                ? 240
                : size <= 800
                ? 800
                : math.max(current, 800))
            .toString();
    return url.replace(scheme: 'https', pathSegments: parts);
  }

  Future<Page<T>> _catalogPage<T extends Object>(
    String path,
    Map<String, String> query,
    T? Function(Object?) normalize, {
    required int limit,
    required int offset,
    int firstPage = 1,
    bool searchCursor = false,
  }) async {
    final size = limit.clamp(1, 100);
    final start = math.max(0, offset);
    final page = start ~/ size;
    final answer = await _api.call(
      path,
      query: {
        ...query,
        'pn': (page + firstPage).toString(),
        'rn': size.toString(),
      },
    );
    final data = obj(answer['data']);
    final result = data['resultList'];
    if (result is! List)
      throw const MusicSdkException(
        'response',
        'Bodian catalog list is missing',
      );
    final rows = arr(result);
    final items = rows.skip(start % size).map(normalize).nonNulls.toList();
    // A song search may report only this page's row count.
    final reported = integer(data['total']);
    final total = searchCursor && reported == rows.length ? null : reported;
    final cursor = obj(data['bodianPagination']);
    final next = integer(cursor['nextOffset']);
    final more = cursor['hasMore'];
    if (searchCursor &&
        next != null &&
        next < (1 << 53) &&
        next >= start + items.length &&
        more is bool &&
        (!more || next > start)) {
      return Page(items: items, nextOffset: next, hasMore: more, total: total);
    }
    final pageEnd = (page + 1) * size;
    final hasMore =
        rows.isNotEmpty &&
        (total == null ? rows.length == size : pageEnd < total);
    final nextOffset = hasMore
        ? pageEnd
        : math.max(start + items.length, math.min(pageEnd, total ?? pageEnd));
    return Page(
      items: items,
      nextOffset: nextOffset,
      hasMore: hasMore,
      total: total,
    );
  }

  Track? _track(Object? value) {
    final row = obj(value);
    final trackId = str(row['id']);
    if (trackId == null) return null;
    final artists = _credits(row);
    final duration = row['duration'];
    return Track.create(
      provider: id,
      id: trackId,
      title: str(row['songName'] ?? row['name']) ?? '',
      artist: artists.isEmpty
          ? null
          : artists.map((credit) => credit.name).join(' / '),
      album: str(row['album']),
      albumId: str(row['albumId']),
      coverUrl: _secure(row['albumPic']),
      durationSeconds: duration is num && duration.isFinite
          ? math.max(0, duration.toDouble())
          : 0,
      artists: artists,
    );
  }

  Artist? _artist(Object? value) {
    final row = obj(value);
    final artistId = str(row['artistId'] ?? row['id']);
    final name = str(row['name']);
    if (artistId == null || name == null) return null;
    return Artist(
      provider: id,
      id: artistId,
      name: name,
      pictureUrl: _secure(row['pic']),
      description: str(row['description'] ?? row['info'] ?? row['desc']),
    );
  }

  Collection? _collection(
    Object? value,
    CollectionKind kind,
    int fallbackSource,
  ) {
    final row = obj(value);
    final collectionId = str(
      kind == CollectionKind.album ? row['albumId'] ?? row['id'] : row['id'],
    );
    final name = str(row['name']);
    if (collectionId == null || name == null) return null;
    final source = integer(row['sourceType']) ?? fallbackSource;
    final artists = _credits(row);
    return Collection(
      provider: id,
      id: kind == CollectionKind.album ? collectionId : '$source-$collectionId',
      kind: kind,
      name: name,
      coverUrl: _secure(row['pic']),
      trackCount: integer(row['musicCount'] ?? row['musicCnt']),
      creator: artists.isEmpty
          ? str(row['creatorName'])
          : artists.map((credit) => credit.name).join(', '),
      description: str(row['description'] ?? row['info'] ?? row['desc']),
      owned: source == 5,
    );
  }

  List<Track> _tracks(Object? value) =>
      arr(value).map(_track).nonNulls.toList();
}

List<ArtistCredit> _credits(JsonObject row) {
  if (row['artists'] is List) {
    return [
      for (final artist in arr(row['artists']))
        if (str(obj(artist)['name']) case final name?)
          ArtistCredit(id: str(obj(artist)['id']) ?? '', name: name),
    ];
  }
  final name = str(row['artist']);
  return name == null
      ? []
      : [ArtistCredit(id: str(row['artistId']) ?? '', name: name)];
}
