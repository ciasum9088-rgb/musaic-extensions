part of '../musaic_kugou.dart';

// Cloud library and recommendations translated from Folia-rust (AGPL-3.0-only).
const _recommendationSize = 30;
const _recommendationCards = {
  3006: 'VIP 专属推荐',
  3001: '私人专属好歌',
  3004: '小众宝藏佳作',
  3014: '喜欢这首歌的 TA 也喜欢',
  3101: '概念 er 新推',
  3005: '潮流尝鲜',
};

bool _isAlbumRow(Object? row) {
  final data = obj(row);
  return integer(data['source']) == 2 ||
      (data['musiclib_id'] ?? data['musicLibId']) != null;
}

String? _albumRowId(Object? row) => _text(row, [
  'musiclib_id',
  'musicLibId',
  'album_id',
  'albumId',
  'list_create_listid',
]);

String? _playlistRowId(Object? row) =>
    _text(row, ['global_collection_id', 'globalCollectionId']);

String? _savedListId(Object? row) => _text(row, ['listid', 'list_id']);

DateTime? _publishedDate(Object? metadata) {
  final date = _text(metadata, [
    'publish_date',
    'publish_time',
    'release_date',
  ]);
  if (date == null) return null;
  final n = int.tryParse(date);
  if (n == null) return DateTime.tryParse(date);
  if (n >= 1 && n <= 9999) return DateTime.utc(n);
  final millis = n < 1000000000000 ? n * 1000 : n;
  return millis.abs() <= 8640000000000000
      ? DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true)
      : null;
}

List<Track> _recommendationTracks(JsonObject reply) {
  final queue = <Object?>[_data(reply)];
  const envelopes = [
    'song_list',
    'songlist',
    'songList',
    'songs',
    'audios',
    'list',
    'lists',
    'info',
    'items',
    'records',
    'song_info',
    'songInfo',
    'data',
    'result',
    'response',
  ];
  for (var i = 0; i < queue.length; i++) {
    final item = queue[i];
    if (item is List) {
      final tracks = item.map(_track).nonNulls.toList();
      if (tracks.isNotEmpty) return tracks;
      queue.addAll(item.whereType<JsonObject>());
    } else if (item is JsonObject) {
      final track = _track(item);
      if (track != null) return [track];
      queue.addAll(envelopes.map((key) => item[key]).nonNulls);
    }
  }
  return [];
}

Future<T?> _optionalResult<T>(Future<T> Function() operation) async {
  try {
    return await operation();
  } on MusicSdkException {
    return null;
  }
}

extension _CloudLibrary on KugouSdk {
  ({String user, String token}) _credentials() {
    if (!_client.signedIn) {
      throw const MusicSdkException('signedOut', 'KuGou requires sign-in');
    }
    return (user: _client.userId!, token: _client.token!);
  }

  void _requireSameSession(({String user, String token}) credentials) {
    if (_credentials() != credentials) {
      throw const MusicSdkException(
        'signedOut',
        'KuGou session changed during the library request',
      );
    }
  }

  Future<List<Object?>> _userRows() async {
    final auth = _credentials();
    final rows = <Object?>[];
    for (var page = 1; page <= 200; page++) {
      _requireSameSession(auth);
      final reply = await _client.call(
        '/v7/get_all_list',
        router: 'cloudlist.service.kugou.com',
        params: {'plat': '1', 'userid': auth.user, 'token': auth.token},
        body: {
          'userid': auth.user,
          'token': auth.token,
          'total_ver': 979,
          'type': 2,
          'page': page,
          'pagesize': 100,
        },
      );
      final batch = _rows(reply);
      rows.addAll(batch);
      if (batch.length < 100 ||
          rows.length >= (_total(reply) ?? double.infinity))
        break;
    }
    _requireSameSession(auth);
    return rows;
  }

  Future<List<Collection>> _ownCollections(CollectionKind kind) async {
    final wantAlbums = kind == CollectionKind.album;
    final collections = <String, Collection>{};
    for (final raw in await _userRows()) {
      if (_isAlbumRow(raw) != wantAlbums) continue;
      final item = _collection(raw, kind);
      if (item == null) continue;
      if (!wantAlbums && item.owned && item.coverUrl == null) {
        final page = await _optionalResult(() => _playlistPage(item.id, 1, 1));
        final cover = page == null
            ? null
            : _rows(page)
                  .map(_track)
                  .nonNulls
                  .map((track) => track.coverUrl)
                  .nonNulls
                  .firstOrNull;
        if (cover != null) {
          collections[item.id] = Collection(
            provider: item.provider,
            id: item.id,
            kind: item.kind,
            name: item.name,
            coverUrl: cover,
            trackCount: item.trackCount,
            creator: item.creator,
            description: item.description,
            owned: item.owned,
          );
          continue;
        }
      }
      collections[item.id] = item;
    }
    return collections.values.toList();
  }

  Future<JsonObject> _playlistPage(String id, int page, int size) =>
      _client.call(
        '/pubsongs/v2/get_other_list_file_nofilt',
        params: {
          'area_code': '1',
          'begin_idx': '${(page - 1) * size}',
          'plat': '1',
          'type': '1',
          'mode': '1',
          'personal_switch': '1',
          'extend_fields': 'abtags,hot_cmt,popularization',
          'pagesize': '$size',
          'global_collection_id': id,
        },
      );

  Future<Object> _playlistInfo(String id) async {
    final reply = await _client.call(
      '/v3/get_list_info',
      router: 'pubsongs.kugou.com',
      body: {
        'data': [
          {'global_collection_id': id},
        ],
        'userid': _client.userId ?? '0',
        'token': _client.token ?? '',
      },
    );
    return _rows(reply).firstOrNull ??
        (throw const MusicSdkException(
          'invalidResponse',
          'KuGou playlist is missing',
        ));
  }

  Future<List<Track>> _readPages(
    int pageSize,
    Future<JsonObject> Function(int page) load, {
    bool countMayBePageSize = false,
  }) async {
    final tracks = <String, Track>{};
    for (var page = 1; page <= 200; page++) {
      final reply = await load(page);
      final rows = _rows(reply);
      for (final track in rows.map(_track).nonNulls) {
        tracks[track.id] = track;
      }
      final total = _total(reply);
      final knownTotal =
          total != null && (!countMayBePageSize || total > pageSize);
      if (rows.length < pageSize || (knownTotal && page * pageSize >= total))
        break;
    }
    return tracks.values.toList();
  }

  Future<List<Track>> _cloudListTracks(String listId) {
    final auth = _credentials();
    return _readPages(100, (page) {
      _requireSameSession(auth);
      return _client.call(
        '/v4/get_list_all_file',
        router: 'cloudlist.service.kugou.com',
        body: {
          'listid': listId,
          'userid': auth.user,
          'area_code': 1,
          'show_relate_goods': 0,
          'pagesize': 100,
          'allplatform': 1,
          'show_cover': 1,
          'type': 0,
          'token': auth.token,
          'page': page,
        },
      );
    }, countMayBePageSize: true);
  }

  Future<CollectionDetail> _playlistDetail(String id) async {
    var tracks = await _readPages(
      100,
      (page) => _playlistPage(id, page, 100),
      countMayBePageSize: true,
    );
    final rows = _client.signedIn ? await _optionalResult(_userRows) : null;
    final saved = rows
        ?.where((row) => !_isAlbumRow(row) && _playlistRowId(row) == id)
        .firstOrNull;
    final list = _savedListId(saved);
    if (tracks.isEmpty && list != null) {
      tracks = await _cloudListTracks(list);
    }
    final owner = saved == null
        ? _text(await _optionalResult(() => _playlistInfo(id)), [
            'list_create_userid',
            'create_userid',
          ])
        : _text(saved, ['list_create_userid', 'create_userid', 'userid']);
    return CollectionDetail(
      tracks: tracks,
      subscribed: saved != null,
      owner: owner,
    );
  }

  Future<CollectionDetail> _albumDetail(String id) async {
    final tracks = await _readPages(30, (page) => _albumPage(id, page, 30));
    final metadata = await _optionalResult(() => _albumInfo(id));
    final rows = _client.signedIn ? await _optionalResult(_userRows) : null;
    final subscribed =
        rows?.any((row) => _isAlbumRow(row) && _albumRowId(row) == id) ?? false;
    return CollectionDetail(
      tracks: tracks,
      artists: _references(metadata),
      publishedAt: _publishedDate(metadata),
      subscribed: subscribed,
    );
  }

  Future<void> _saveCollection(Collection collection, bool subscribed) async {
    final isAlbum = collection.kind == CollectionKind.album;
    if (!isAlbum &&
        (collection.kind != CollectionKind.playlist ||
            collection.id.startsWith('card-'))) {
      unsupported('saving this collection kind');
    }
    final auth = _credentials();
    if (!subscribed) {
      final saved = (await _userRows())
          .where(
            (row) =>
                _isAlbumRow(row) == isAlbum &&
                (isAlbum
                        ? _albumRowId(row)
                        : _playlistRowId(row) ?? _savedListId(row)) ==
                    collection.id,
          )
          .firstOrNull;
      final listId = _savedListId(saved);
      if (listId == null) return;
      final number = int.tryParse(listId);
      if (number == null || number <= 0) {
        throw const MusicSdkException(
          'invalidResponse',
          'KuGou saved list ID is invalid',
        );
      }
      _requireSameSession(auth);
      return _client.deleteSavedList(number);
    }

    final String name;
    final String creator;
    final String listId;
    final String gid;
    if (isAlbum) {
      final metadata = await _albumInfo(collection.id);
      final author = arr(obj(metadata)['authors']).firstOrNull;
      final found =
          _text(metadata, [
            'list_create_userid',
            'create_userid',
            'author_id',
            'authorId',
            'userid',
          ]) ??
          _text(obj(author)['base'] ?? author, ['author_id', 'authorId', 'id']);
      if (found == null) {
        throw const MusicSdkException(
          'invalidResponse',
          'KuGou album author is missing',
        );
      }
      creator = found;
      name =
          _text(metadata, ['name', 'album_name', 'AlbumName']) ??
          collection.name;
      listId =
          _text(metadata, ['album_id', 'AlbumID', 'albumId']) ?? collection.id;
      gid = '';
    } else {
      final metadata = await _playlistInfo(collection.id);
      creator =
          _text(metadata, ['create_userid', 'list_create_userid', 'userid']) ??
          '';
      listId =
          _text(metadata, ['create_listid', 'list_create_listid', 'listid']) ??
          collection.id;
      gid =
          _text(metadata, ['gid', 'list_create_gid', 'global_collection_id']) ??
          '';
      name = collection.name;
    }
    _requireSameSession(auth);
    await _client.call(
      '/cloudlist.service/v5/add_list',
      body: {
        'userid': auth.user,
        'token': auth.token,
        'total_ver': 0,
        'name': name,
        'type': 1,
        'source': isAlbum ? 2 : 1,
        'is_pri': 0,
        'list_create_userid': creator,
        'list_create_listid': listId,
        'list_create_gid': gid,
        'from_shupinmv': 0,
      },
    );
  }

  Future<List<Track>> _personalFm() async {
    final ms = DateTime.now().millisecondsSinceEpoch;
    final reply = await _client.call(
      '/v2/personal_recommend',
      router: 'persnfm.service.kugou.com',
      body: {
        'appid': int.parse(_appid),
        'clienttime': ms,
        'mid': _client.mid,
        'action': 'play',
        'recommend_source_locked': 0,
        'song_pool_id': 0,
        'callerid': 0,
        'm_type': 1,
        'platform': 'ios',
        'area_code': 1,
        'remain_songcnt': 0,
        'clientver': int.parse(_clientVer),
        'is_overplay': 0,
        'mode': 'normal',
        'fakem': 'ca981cfc583a4c37f28d2d49000013c16a0a',
        'key': _paramsKey('$ms'),
        if (_client.userId case final user?) ...{'userid': user, 'kguid': user},
        if (_client.token case final token?) 'token': token,
      },
    );
    return _recommendationTracks(reply);
  }

  Future<List<Track>> _dailySongs() async => _recommendationTracks(
    await _client.call(
      '/everyday_song_recommend',
      router: 'everydayrec.service.kugou.com',
      params: {'platform': 'ios'},
      post: true,
    ),
  );

  Future<List<Track>> _cardSongs(int card, int size) async =>
      _recommendationTracks(
        await _client.call(
          '/youth/v1/song/single_card_recommend',
          params: {
            'card_id': '$card',
            'area_code': '1',
            'platform': 'ios',
            'module_id': '1',
            'ver': 'v2',
            'pagesize': '$size',
            'clientver': '11490',
          },
          body: {'tagid': '', 'u_info': '', 'source_mixsong': ''},
        ),
      );

  Future<RadioFeed> _radio(int limit) async {
    MusicSdkException? firstFailure;
    Future<List<Track>?> section(Future<List<Track>> Function() load) async {
      try {
        return await load();
      } on MusicSdkException catch (error) {
        firstFailure ??= error;
        return null;
      }
    }

    final fm = await section(_personalFm);
    final daily = await section(_dailySongs);
    final size = limit.clamp(1, _recommendationSize);
    final recommendations = <Collection>[];
    var failedCards = 0;
    for (final entry in _recommendationCards.entries) {
      final songs = await section(() => _cardSongs(entry.key, size));
      if (songs == null) {
        failedCards++;
      } else if (songs.isNotEmpty) {
        recommendations.add(
          Collection(
            provider: id,
            id: 'card-${entry.key}',
            kind: CollectionKind.playlist,
            name: entry.value,
            trackCount: songs.length,
            coverUrl: songs.map((track) => track.coverUrl).nonNulls.firstOrNull,
          ),
        );
      }
    }
    if (fm == null &&
        daily == null &&
        failedCards == _recommendationCards.length) {
      throw firstFailure!;
    }
    return RadioFeed(
      personalFm: fm ?? [],
      dailySongs: daily ?? [],
      recommended: recommendations,
      partial: fm == null || daily == null || failedCards > 0,
    );
  }
}
