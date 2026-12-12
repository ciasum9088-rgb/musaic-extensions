part of '../musaic_bodian.dart';

base mixin _BodianLibrary on MusicProvider, _BodianCatalog {
  Map<String, String> _userQuery() {
    final uid = _api.uid;
    if (uid == null)
      throw const MusicSdkException('signedOut', 'Sign into Bodian first');
    return {'userId': uid, 'fromUid': uid};
  }

  @override
  Future<List<Collection>> userPlaylists(String userId) async {
    final query = _userQuery();
    final owned = await _api.call(
      '/api/service/playlist/userCreate',
      query: query,
    );
    final liked = await _api.call('/api/service/playlist/fond', query: query);
    final saved = await _collected(query);
    final ownRows = at(owned, '/data/playLists') ?? owned['data'];
    final results = [
      _collection(liked['data'], CollectionKind.playlist, 5),
      ...arr(
        ownRows,
      ).map((row) => _collection(row, CollectionKind.playlist, 5)),
      ...saved
          .where((row) => integer(obj(row)['sourceType']) != 6)
          .map((row) => _collection(row, CollectionKind.playlist, 4)),
    ];
    final seen = <String>{};
    return results.nonNulls.where((list) => seen.add(list.id)).toList();
  }

  @override
  Future<List<Collection>> favoriteAlbums() async =>
      (await _collected(_userQuery()))
          .where((row) => integer(obj(row)['sourceType']) == 6)
          .map((row) => _collection(row, CollectionKind.album, 6))
          .nonNulls
          .toList();

  Future<List<Object?>> _collected(Map<String, String> query) async {
    final rows = <Object?>[];
    for (var page = 1; page <= 200; page++) {
      final reply = await _api.call(
        '/api/service/collect/4/list',
        query: {...query, 'pn': '$page', 'rn': '100'},
      );
      final data = obj(reply['data']);
      final batch = arr(data['playLists']);
      rows.addAll(batch);
      final total = integer(data['total']);
      if (batch.isEmpty ||
          (total == null ? batch.length < 100 : page * 100 >= total))
        break;
    }
    return rows;
  }

  @override
  Future<CollectionDetail> collectionDetail(Collection collection) async {
    if (collection.provider != id)
      throw const MusicSdkException(
        'invalidArgument',
        'Collection belongs to another provider',
      );
    switch (collection.kind) {
      case CollectionKind.playlist:
        final key = collection.id;
        if (key.startsWith('discover-')) {
          final index = key.substring('discover-'.length);
          final reply = await _discover(index);
          return CollectionDetail(tracks: _tracks(reply['musicList']));
        }
        final separator = key.indexOf('-');
        final source = separator == -1 ? '4' : key.substring(0, separator);
        final playlistId = separator == -1 ? key : key.substring(separator + 1);
        final tracks = await _songPages(
          '/api/service/playlist/${_id(playlistId)}/musicList',
          {'source': source},
          'list',
        );
        return CollectionDetail(tracks: tracks);
      case CollectionKind.album:
        final albumId = _id(collection.id);
        final songs = await _songPages(
          '/api/service/album/music/$albumId',
          const {},
          'resultList',
        );
        final reply = await _api.call('/api/service/album/$albumId');
        final raw = obj(at(reply, '/data/albumInfo'));
        final time = str(raw['showtime']);
        final date = time != null && time.length >= 10
            ? DateTime.tryParse('${time.substring(0, 10)}T00:00:00Z')
            : null;
        return CollectionDetail(
          tracks: songs,
          artists: _credits(raw),
          publishedAt: date,
        );
      case CollectionKind.personalFm:
        return CollectionDetail(tracks: await _fm());
      case CollectionKind.dailySongs:
        return unsupported('daily songs');
    }
  }

  Future<List<Track>> _songPages(
    String path,
    Map<String, String> query,
    String field,
  ) async {
    final songs = <Track>[];
    for (var page = 1; page <= 100; page++) {
      final reply = await _api.call(
        path,
        query: {...query, 'pn': '$page', 'rn': '100'},
      );
      final data = obj(reply['data']);
      final rows = arr(data[field]);
      songs.addAll(_tracks(rows));
      final total = integer(data['total']);
      if (rows.isEmpty ||
          (total == null ? rows.length < 100 : page * 100 >= total))
        break;
    }
    return songs;
  }

  @override
  Future<RadioFeed> radioFeed({int limit = 20}) async {
    final fm = await _optional(_fm);
    final normal = await _optional(
      () => _api.call('/api/service/finds/playlist'),
    );
    final discover = await _optional(
      () =>
          _api.call('/api/service/home/module', query: const {'moduleId': '1'}),
    );
    final recommended = <Collection>[];
    for (final card in arr(at(discover, '/data/songList'))) {
      final index = str(obj(card)['id']);
      if (index == null) continue;
      final detail = await _optional(() => _discover(index));
      if (detail == null) continue;
      final songs = _tracks(detail['musicList']);
      recommended.add(
        Collection(
          provider: id,
          id: 'discover-$index',
          kind: CollectionKind.playlist,
          name: str(detail['title'] ?? obj(card)['title']) ?? 'Discover',
          coverUrl: songs.firstOrNull?.coverUrl,
          trackCount: songs.length,
          description: str(detail['subTitle']),
        ),
      );
    }
    recommended.addAll(
      arr(at(normal, '/data/lists'))
          .expand((group) => arr(obj(group)['playLists']))
          .map((row) => _collection(row, CollectionKind.playlist, 4))
          .nonNulls,
    );
    if (fm == null && normal == null && recommended.isEmpty) {
      throw const MusicSdkException('response', 'Bodian radio is unavailable');
    }
    final seen = <String>{};
    return RadioFeed(
      personalFm: fm ?? const [],
      recommended: recommended
          .where((list) => seen.add(list.id))
          .take(math.max(0, limit))
          .toList(),
      partial: fm == null || normal == null,
    );
  }

  Future<JsonObject> _discover(String index) async => obj(
    (await _api.call(
      '/api/service/home/aiPlaylistDetail',
      query: {'index': index},
    ))['data'],
  );

  Future<List<Track>> _fm() async => _tracks(
    at(await _api.call('/api/service/music/recommendList'), '/data/musicList'),
  );
}

Future<T?> _optional<T>(Future<T> Function() run) async {
  try {
    return await run();
  } on Exception {
    return null;
  }
}
