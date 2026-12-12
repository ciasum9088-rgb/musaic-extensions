part of '../musaic_netease.dart';

base mixin _NeteaseCatalog on MusicProvider {
  NeteaseEapi get _api;

  @override
  Future<Page<Track>> search(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    final data = await _search(query, 1, limit, offset);
    final rows = arr(data['songs']);
    final total = integer(data['songCount']) ?? 0;
    return _page(
      _tracks(rows),
      offset,
      rows.length,
      total > 0 ? total : rows.length,
    );
  }

  @override
  Future<Page<Artist>> searchArtists(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    final data = await _search(query, 100, limit, offset);
    final rows = arr(data['artists']);
    final total = integer(data['artistCount']) ?? 0;
    return _page(
      rows.map(_artist).nonNulls.toList(),
      offset,
      rows.length,
      total > 0 ? total : rows.length,
    );
  }

  Future<JsonObject> _search(
    String query,
    int type,
    int limit,
    int offset,
  ) async {
    final word = query.trim();
    if (word.isEmpty) return const {};
    return obj(
      (await _api.post('/api/cloudsearch/pc', {
        's': word,
        'type': type,
        'limit': limit.clamp(1, 100),
        'offset': offset,
        'total': true,
      }))['result'],
    );
  }

  @override
  Future<Artist> artist(String artistId) async {
    final data = await _api.post('/api/v1/artist/${_positiveId(artistId)}');
    return _artist(data['artist']) ??
        (throw const MusicSdkException(
          'response',
          'NetEase artist record missing',
        ));
  }

  @override
  Future<Page<Track>> artistTracks(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) async {
    final size = limit.clamp(1, 100);
    final data = await _api.post('/api/v1/artist/songs', {
      'id': _positiveId(artistId),
      'order': 'hot',
      'limit': size,
      'offset': offset,
      'total': true,
    });
    final rows = arr(data['songs']);
    final total = integer(data['total']);
    return _page(
      _tracks(rows),
      offset,
      rows.length,
      total,
      size: size,
      more: data['more'],
    );
  }

  @override
  Future<Page<Collection>> artistAlbums(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) async {
    final size = limit.clamp(1, 100);
    final data = await _api.post(
      '/api/artist/albums/${_positiveId(artistId)}',
      {'limit': size, 'offset': offset, 'total': true},
    );
    final rows = arr(data['hotAlbums']);
    return _page(
      _collections(rows, CollectionKind.album),
      offset,
      rows.length,
      integer(at(data, '/artist/albumSize')),
      size: size,
      more: data['more'],
    );
  }

  @override
  Future<Collection> album(String albumId) async {
    final data = await _api.post('/api/v1/album/${_positiveId(albumId)}');
    return _collection(data['album'], CollectionKind.album) ??
        (throw const MusicSdkException(
          'response',
          'NetEase album record missing',
        ));
  }

  /// Reads the public track endpoint without requiring album or artist metadata.
  Future<Track?> trackDetails(String songId) async {
    final data = await _api.post('/api/v3/song/detail', {
      'c': jsonEncode([
        {'id': _positiveId(songId)},
      ]),
    });
    return _tracks(
      data['songs'],
    ).where((song) => song.id == songId).firstOrNull;
  }

  /// Reads the public album track list without requesting subscription state.
  Future<Page<Track>> albumTracks(
    String albumId, {
    int limit = 20,
    int offset = 0,
  }) async {
    final data = await _api.post('/api/v1/album/${_positiveId(albumId)}');
    final rows = arr(data['songs']);
    final position = offset < 0 ? 0 : offset;
    final slice = rows.skip(position).take(limit.clamp(1, 100)).toList();
    final cover = at(data, '/album/picUrl');
    return _page(
      slice.map((row) => _track(row, fallbackCover: cover)).nonNulls.toList(),
      position,
      slice.length,
      rows.length,
    );
  }

  @override
  Future<TrackCatalog> trackCatalog(Track track) async {
    requireTrack(track);
    if (track.albumId != null &&
        track.artists.isNotEmpty &&
        track.artists.every((credit) => credit.id.isNotEmpty)) {
      return super.trackCatalog(track);
    }
    final match = await trackDetails(track.id);
    if (match == null)
      throw const MusicSdkException(
        'unavailable',
        'NetEase track record missing',
      );
    return super.trackCatalog(match);
  }

  @override
  Uri sizedCover(Uri url, int size) {
    if (url.host != '126.net' && !url.host.endsWith('.126.net')) return url;
    return url.replace(
      scheme: 'https',
      queryParameters: {'param': '${size}y$size'},
      fragment: '',
    );
  }

  Track? _track(Object? value, {Object? fallbackCover}) {
    final data = obj(value);
    final songId = str(data['id']);
    final title = str(data['name']);
    if (songId == null || title == null) return null;
    final credits = _credits(data['ar'] ?? data['artists']);
    final album = obj(data['al'] ?? data['album']);
    return Track.create(
      provider: id,
      id: songId,
      title: title,
      artist: credits.isEmpty
          ? null
          : credits.map((credit) => credit.name).join(' / '),
      album: str(album['name']),
      albumId: str(album['id']),
      coverUrl: _secure(album['picUrl'] ?? fallbackCover),
      durationSeconds: (integer(data['dt'] ?? data['duration']) ?? 0) / 1000,
      artists: credits,
    );
  }

  Artist? _artist(Object? value) {
    final data = obj(value);
    final artistId = str(data['id']);
    final name = str(data['name']);
    if (artistId == null || name == null) return null;
    return Artist(
      provider: id,
      id: artistId,
      name: name,
      pictureUrl: _secure(data['picUrl'] ?? data['img1v1Url']),
      description: str(data['briefDesc']),
    );
  }

  Collection? _collection(
    Object? value,
    CollectionKind kind, {
    bool owned = false,
  }) {
    final data = obj(value);
    final listId = str(data['id']);
    final name = str(data['name']);
    if (listId == null || name == null) return null;
    final artists = _credits(data['artists']);
    return Collection(
      provider: id,
      id: listId,
      kind: kind,
      name: name,
      coverUrl: _secure(
        data['coverImgUrl'] ?? data['picUrl'] ?? data['coverUrl'],
      ),
      trackCount: integer(data['trackCount'] ?? data['size']),
      creator: artists.isEmpty
          ? str(at(data, '/creator/nickname'))
          : artists.map((credit) => credit.name).join(', '),
      description: str(
        data['description'] ?? data['copywriter'] ?? data['updateFrequency'],
      ),
      owned: owned,
    );
  }

  List<Track> _tracks(Object? rows) => arr(rows).map(_track).nonNulls.toList();

  List<Collection> _collections(Object? rows, CollectionKind kind) =>
      arr(rows).map((row) => _collection(row, kind)).nonNulls.toList();

  void _checkProvider(String provider) {
    if (provider != id)
      throw const MusicSdkException(
        'invalidArgument',
        'Media belongs to another provider',
      );
  }
}

String? _secure(Object? value) {
  final address = str(value);
  return address != null && address.startsWith('http://')
      ? 'https://${address.substring(7)}'
      : address;
}

int _positiveId(String id) {
  final value = int.tryParse(id);
  if (value == null || value <= 0 || !RegExp(r'^\d+$').hasMatch(id)) {
    throw const MusicSdkException(
      'invalidArgument',
      'Invalid NetEase media ID',
    );
  }
  return value;
}

List<ArtistCredit> _credits(Object? rows) => [
  for (final artist in arr(rows))
    if (str(obj(artist)['name']) case final name?)
      ArtistCredit(id: str(obj(artist)['id']) ?? '', name: name),
];

Page<T> _page<T>(
  List<T> items,
  int offset,
  int count,
  int? total, {
  int? size,
  Object? more,
}) {
  final next = offset + count;
  final hasMore = more is bool
      ? more
      : total == null
      ? count == size
      : next < total;
  return Page(
    items: items,
    total: total,
    nextOffset: next,
    hasMore: count > 0 && hasMore,
  );
}
