part of '../musaic_netease.dart';

base mixin _NeteaseLibrary on MusicProvider, _NeteaseCatalog {
  @override
  Future<List<Collection>> userPlaylists(String userId) async {
    final lists = <Collection>[];
    for (var offset = 0; ;) {
      final data = await _api.post('/api/user/playlist', {
        'uid': userId,
        'limit': 50,
        'offset': offset,
        'includeVideo': true,
      });
      final rows = arr(data['playlist']);
      for (final row in rows) {
        final list = _collection(
          row,
          CollectionKind.playlist,
          owned: str(at(row, '/creator/userId')) == userId,
        );
        if (list != null) lists.add(list);
      }
      final more = data['more'];
      if (rows.isEmpty || (more is bool ? !more : rows.length < 50))
        return lists;
      offset += rows.length;
    }
  }

  @override
  Future<List<Collection>> favoriteAlbums() async {
    final albums = <Collection>[];
    for (var offset = 0; ;) {
      final data = await _api.post('/api/album/sublist', {
        'limit': 50,
        'offset': offset,
        'total': true,
      });
      final rows = arr(data['data']);
      albums.addAll(_collections(rows, CollectionKind.album));
      if (rows.isEmpty || data['hasMore'] != true) return albums;
      offset += rows.length;
    }
  }

  @override
  Future<CollectionDetail> collectionDetail(Collection collection) async {
    _checkProvider(collection.provider);
    switch (collection.kind) {
      case CollectionKind.dailySongs:
        return CollectionDetail(tracks: await _daily());
      case CollectionKind.personalFm:
        return CollectionDetail(tracks: await _fm());
      case CollectionKind.album:
        final albumId = _positiveId(collection.id);
        final data = await _api.post('/api/v1/album/$albumId');
        final state = await _api.send('/api/album/detail/dynamic', {
          'id': albumId.toString(),
        });
        final time = integer(at(data, '/album/publishTime'));
        final subscribed = state.body['isSub'];
        return CollectionDetail(
          tracks: _tracks(data['songs']),
          subscribed: subscribed is bool ? subscribed : null,
          artists: _credits(at(data, '/album/artists')),
          publishedAt: time != null && time > 0
              ? DateTime.fromMillisecondsSinceEpoch(time, isUtc: true)
              : null,
        );
      case CollectionKind.playlist:
        final data = await _api.post('/api/v6/playlist/detail', {
          'id': collection.id,
          'n': 100000,
          's': 8,
        });
        final list = obj(data['playlist']);
        final ids = arr(
          list['trackIds'],
        ).map((row) => integer(obj(row)['id'])).nonNulls.toList();
        final tracks = <Track>[];
        for (var i = 0; i < ids.length; i += 500) {
          final batch = ids.skip(i).take(500);
          final info = await _api.post('/api/v3/song/detail', {
            'c': jsonEncode([
              for (final id in batch) {'id': id},
            ]),
          });
          final byId = {
            for (final track in _tracks(info['songs'])) track.id: track,
          };
          tracks.addAll(batch.map((id) => byId[id.toString()]).nonNulls);
        }
        return CollectionDetail(
          tracks: tracks,
          subscribed: list['subscribed'] == true,
          owner: str(at(list, '/creator/userId')),
        );
    }
  }

  @override
  Future<void> setSubscribed(
    Collection collection, {
    required bool subscribed,
  }) async {
    _checkProvider(collection.provider);
    final path = switch (collection.kind) {
      CollectionKind.playlist =>
        '/api/playlist/${subscribed ? 'subscribe' : 'unsubscribe'}',
      CollectionKind.album => '/api/album/${subscribed ? 'sub' : 'unsub'}',
      _ => throw const MusicSdkException(
        'unsupported',
        'This NetEase collection cannot be saved',
      ),
    };
    await _api.post(path, {'id': _positiveId(collection.id).toString()});
  }

  @override
  Future<void> likeSong(String songId, {required bool liked}) async {
    await _api.post('/api/radio/like', {
      'alg': 'itembased',
      'trackId': _positiveId(songId).toString(),
      'like': liked,
      'time': '3',
    });
  }

  @override
  Future<List<String>?> likedSongIds() async {
    final user = await account();
    if (user == null) return null;
    final data = await _api.post('/api/song/like/get', {'uid': user.id});
    return arr(data['ids']).map(str).nonNulls.toList();
  }

  @override
  Future<void> updatePlaylistTracks(
    Collection playlist,
    Iterable<String> songIds, {
    required bool add,
  }) async {
    _checkProvider(playlist.provider);
    if (playlist.kind != CollectionKind.playlist) {
      throw const MusicSdkException(
        'invalidArgument',
        'Collection must be a playlist',
      );
    }
    final ids = [for (final songId in songIds) _positiveId(songId).toString()];
    if (ids.isEmpty) return;
    final pid = _positiveId(playlist.id).toString();
    Future<({JsonObject body, String cookies})> manipulate(
      List<String> tracks,
    ) => _api.send('/api/playlist/manipulate/tracks', {
      'op': add ? 'add' : 'del',
      'pid': pid,
      'trackIds': jsonEncode(tracks),
      'imme': 'true',
    });
    var result = await manipulate(ids);
    if (NeteaseEapi.code(result.body) == 512)
      result = await manipulate([...ids, ...ids]);
    NeteaseEapi.check(result.body);
  }

  @override
  Future<RadioFeed> radioFeed({int limit = 20}) async {
    final fm = await _optional(_fm);
    final daily = await _optional(_daily);
    final recommended = await _optional(() async {
      final data = await _api.post('/api/personalized/playlist', {
        'limit': limit,
        'total': true,
        'n': 1000,
      });
      return _collections(data['result'], CollectionKind.playlist);
    });
    if (fm == null && daily == null && recommended == null) {
      throw const MusicSdkException('response', 'NetEase radio is unavailable');
    }
    return RadioFeed(
      personalFm: fm ?? const [],
      dailySongs: daily ?? const [],
      recommended: recommended ?? const [],
      partial: fm == null || daily == null || recommended == null,
    );
  }

  @override
  Future<List<ExploreSection>> explore() async {
    final signedIn = _api.musicU != null;
    final songs = signedIn ? await _optional(_daily) : null;
    final home = await _optional(
      () => _api.post('/api/homepage/block/page', {'refresh': true}),
    );
    final recommended = signedIn
        ? await _optional(
            () => _api.post('/api/v1/discovery/recommend/resource'),
          )
        : null;
    final charts = await _optional(() => _api.post('/api/toplist'));
    if (home == null &&
        charts == null &&
        songs == null &&
        recommended == null) {
      throw const MusicSdkException(
        'response',
        'NetEase Explore is unavailable',
      );
    }
    final sections = <ExploreSection>[];
    void add(
      String key,
      ExploreKind kind,
      Iterable<ExploreEntry> entries, {
      String? title,
    }) {
      final seen = <String>{};
      final items = entries
          .where(
            (entry) => seen.add(
              entry.track != null
                  ? 'song:${entry.track!.id}'
                  : '${entry.collection!.kind.name}:${entry.collection!.id}',
            ),
          )
          .take(12)
          .toList();
      if (items.isNotEmpty)
        sections.add(
          ExploreSection(key: key, kind: kind, title: title, entries: items),
        );
    }

    add(
      'netease-daily-songs',
      ExploreKind.dailySongs,
      (songs ?? const <Track>[]).map(ExploreEntry.track),
    );
    final blockKeys = <String, int>{};
    for (final block in arr(at(home, '/data/blocks'))) {
      final code = str(obj(block)['blockCode']) ?? '';
      final title = str(
        at(block, '/uiElement/subTitle/title') ??
            at(block, '/uiElement/mainTitle/title'),
      );
      if (code == 'HOMEPAGE_BLOCK_TOPLIST' ||
          code.contains('RECENT') ||
          code.contains('HISTORY') ||
          (title?.startsWith('最近') ?? false))
        continue;
      final count = blockKeys.update(
        code,
        (value) => value + 1,
        ifAbsent: () => 1,
      );
      final entries = arr(obj(block)['creatives'])
          .expand((creative) => arr(obj(creative)['resources']))
          .map(_exploreEntry)
          .nonNulls;
      add(
        'netease-block-$code${count == 1 ? '' : '-$count'}',
        ExploreKind.block,
        entries,
        title: title,
      );
    }
    add(
      'netease-daily-playlists',
      ExploreKind.dailyPlaylists,
      _collections(
        recommended?['recommend'],
        CollectionKind.playlist,
      ).map(ExploreEntry.collection),
    );
    add(
      'netease-charts',
      ExploreKind.charts,
      _collections(
        charts?['list'],
        CollectionKind.playlist,
      ).map(ExploreEntry.collection),
    );
    return sections;
  }

  Future<List<Track>> _daily() async {
    final reply = await _api.post('/api/v3/discovery/recommend/songs');
    return _tracks(at(reply, '/data/dailySongs') ?? reply['recommend']);
  }

  Future<List<Track>> _fm() async =>
      _tracks((await _api.post('/api/v1/radio/get'))['data']);

  ExploreEntry? _exploreEntry(Object? value) {
    final row = obj(value);
    final cover = at(row, '/uiElement/image/imageUrl');
    final kind = row['resourceType'];
    if (kind == 'song') {
      final raw = obj(
        at(row, '/resourceExtInfo/songData') ??
            at(row, '/resourceExtInfo/song'),
      );
      final track = _track(raw, fallbackCover: cover);
      return track == null ? null : ExploreEntry.track(track);
    }
    if (kind != 'list' && kind != 'album') return null;
    final list = _collection({
      'id': row['resourceId'],
      'name': at(row, '/uiElement/mainTitle/title'),
      'picUrl': cover,
      'artists': at(row, '/resourceExtInfo/artists'),
    }, kind == 'list' ? CollectionKind.playlist : CollectionKind.album);
    return list == null ? null : ExploreEntry.collection(list);
  }
}

Future<T?> _optional<T>(Future<T> Function() run) async {
  try {
    return await run();
  } on Exception {
    return null;
  }
}
