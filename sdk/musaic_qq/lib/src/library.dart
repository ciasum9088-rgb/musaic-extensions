part of '../musaic_qq.dart';

base mixin _QqLibrary on MusicProvider {
  _Client get _client;

  JsonObject _signedIn() =>
      _client.credential ??
      (throw const MusicSdkException('signedOut', 'QQ Music requires sign-in'));

  void _requireCollection(Collection collection) {
    if (collection.provider != id) {
      throw const MusicSdkException(
        'invalidArgument',
        'Collection belongs to a different provider',
      );
    }
  }

  Future<bool?> _playlistFan(int id) async {
    final data = await _client.call(
      'music.musicasset.PlaylistFavRead',
      'IsPlaylistFan',
      {
        'v_tid': [id],
      },
      signedIn: true,
    );
    return _qqFlag(obj(data['m_fan'])['$id']);
  }

  Future<bool?> _albumFan(String mid) async {
    final data = await _client.call(
      'music.musicasset.AlbumFavRead',
      'IsAlbumFan',
      {
        'uin': int.tryParse(_client.user) ?? _client.user,
        'v_albumMid': [mid],
      },
      signedIn: true,
    );
    return _qqFlag(obj(data['m_fan'])[mid]);
  }

  @override
  Future<void> setSubscribed(
    Collection collection, {
    required bool subscribed,
  }) async {
    _requireCollection(collection);
    final auth = _signedIn();
    switch (collection.kind) {
      case CollectionKind.playlist:
        final tid = _positiveQqId(collection.id);
        if (tid == null) unsupported('saving this QQ Music playlist');
        await _client.call(
          'music.musicasset.PlaylistFavWrite',
          subscribed ? 'FavPlaylist' : 'CancelFavPlaylist',
          {
            'uin': _client.user,
            'v_playlistId': [tid],
          },
          signedIn: true,
        );
      case CollectionKind.album:
        final mid = collection.id;
        if (mid.trim().isEmpty) {
          throw const MusicSdkException(
            'invalidArgument',
            'Invalid QQ Music album id',
          );
        }
        final state = await _optionalQq(() => _albumFan(mid));
        _client._requireSameAccount(auth);
        if (state.error case final error? when error.code == 'signedOut') {
          throw error;
        }
        if (state.value == subscribed) return;
        final result = await _client.call(
          'music.musicasset.AlbumFavWrite',
          subscribed ? 'FavAlbum' : 'CancelFavAlbum',
          {
            'uin': _client.user,
            'v_albumMid': [mid],
          },
          signedIn: true,
        );
        final code = integer(result['result']);
        if (code != 0)
          throw platformError(code, 'QQ Music did not update the album');
      case CollectionKind.dailySongs:
      case CollectionKind.personalFm:
        unsupported('saving this QQ Music collection');
    }
  }

  @override
  Future<List<Collection>> favoriteAlbums() async {
    final auth = _signedIn();
    final user = _client.user;
    final albums = <String, Collection>{};
    const pageSize = 100;
    const limit = 1000;
    var offset = 0;
    while (offset < limit) {
      _client._requireSameAccount(auth);
      final result = await _client
          .legacy('/fav/fcgi-bin/fcg_get_profile_order_asset.fcg', {
            'ct': '20',
            'cid': '205360956',
            'userid': user,
            'reqtype': '2',
            'sin': '$offset',
            'ein': '${min(offset + pageSize, limit) - 1}',
            'format': 'json',
          });
      _client._requireSameAccount(auth);
      final code = integer(result['code']) ?? 0;
      if (const [1000, 104401, 104400].contains(code)) {
        throw const MusicSdkException(
          'signedOut',
          'QQ Music refused the stored session',
        );
      }
      if (code != 0) throw platformError(code);
      final data = obj(result['data']);
      final rows = arr(data['albumlist']);
      for (final album in rows.take(limit - offset).map(_album).nonNulls) {
        albums.putIfAbsent(album.id, () => album);
      }
      offset += rows.length;
      final total = integer(data['totalalbum']);
      if (rows.isEmpty ||
          (total != null ? offset >= total : rows.length < pageSize)) {
        break;
      }
    }
    return albums.values.toList();
  }

  @override
  Future<void> likeSong(String songId, {required bool liked}) async {
    await _writePlaylistTracks(201, [_numericSongId(songId)], add: liked);
  }

  @override
  Future<List<String>> likedSongIds() async {
    final auth = _signedIn();
    final ids = <String>{};
    const limit = 10000;
    const pageSize = 100;
    var offset = 0;
    while (offset < limit) {
      _client._requireSameAccount(auth);
      final data = await _client
          .call('music.srfDissInfo.DissInfo', 'CgiGetDiss', {
            'disstid': 0,
            'dirid': 201,
            'tag': true,
            'song_begin': offset,
            'song_num': min(pageSize, limit - offset),
            'userinfo': true,
            'orderlist': true,
            'enc_host_uin': '',
          }, signedIn: true);
      _client._requireSameAccount(auth);
      if (data['songlist'] is! List) {
        throw const MusicSdkException(
          'invalidResponse',
          'QQ Music liked songs are missing',
        );
      }
      final rows = arr(data['songlist']);
      ids.addAll(
        _tracks(rows.take(limit - offset).toList()).map((track) => track.id),
      );
      offset += rows.length;
      final total = integer(data['total_song_num']);
      final more = _qqFlag(data['hasmore']) ?? rows.length >= pageSize;
      if (rows.isEmpty || (total != null ? offset >= total : !more)) break;
    }
    return ids.toList();
  }

  @override
  Future<void> updatePlaylistTracks(
    Collection playlist,
    Iterable<String> songIds, {
    required bool add,
  }) async {
    _requireCollection(playlist);
    if (playlist.kind != CollectionKind.playlist) {
      unsupported('editing this QQ Music collection');
    }
    final ids = songIds.map(_numericSongId).toSet();
    if (ids.isEmpty) return;

    final auth = _signedIn();
    final playlistId = playlist.id;
    final local = playlistId.startsWith('dir-');
    final id = _positiveQqId(local ? playlistId.substring(4) : playlistId);
    if (id == null || (local && id >= 200)) {
      unsupported('editing this QQ Music playlist');
    }
    final data = await _client.call(
      'music.musicasset.PlaylistBaseRead',
      'GetPlaylistByUin',
      {'uin': _client.user},
      signedIn: true,
    );
    _client._requireSameAccount(auth);
    final entry = arr(data['v_playlist']).map(obj).where((row) {
      return integer(
            row[local ? 'dirId' : 'tid'] ?? (local ? row['dirid'] : null),
          ) ==
          id;
    }).firstOrNull;
    final dir = integer(entry?['dirId'] ?? entry?['dirid']);
    final type = entry?['dirType'];
    if (dir == null ||
        dir <= 0 ||
        dir >= 200 ||
        (type != null && integer(type) != 0)) {
      throw const MusicSdkException(
        'invalidArgument',
        'Only ordinary playlists owned by this QQ Music account can be edited',
      );
    }
    await _writePlaylistTracks(dir, ids, add: add);
  }

  Future<void> _writePlaylistTracks(
    int directory,
    Iterable<int> songs, {
    required bool add,
  }) async {
    await _client.call(
      'music.musicasset.PlaylistDetailWrite',
      add ? 'AddSonglist' : 'DelSonglist',
      {
        'dirId': directory,
        'v_songInfo': [
          for (final song in songs) {'songId': song, 'songType': 0},
        ],
      },
      signedIn: true,
    );
  }

  @override
  Future<Collection> createPlaylist(String name) async {
    if (name.trim().isEmpty) {
      throw const MusicSdkException(
        'invalidArgument',
        'A QQ Music playlist name is required',
      );
    }
    final data = await _client.call(
      'music.musicasset.PlaylistBaseWrite',
      'AddPlaylist',
      {'dirName': name},
      signedIn: true,
    );
    final result = obj(data['result']);
    final tid = _positiveQqId(str(result['tid']) ?? '');
    final dir = _positiveQqId(str(result['dirId']) ?? '');
    final playlistId = tid == null ? (dir == null ? null : 'dir-$dir') : '$tid';
    if (playlistId == null) {
      throw const MusicSdkException(
        'invalidResponse',
        'QQ Music did not return the new playlist id',
      );
    }
    return Collection(
      provider: id,
      id: playlistId,
      kind: CollectionKind.playlist,
      name: str(result['dirName']) ?? name,
      trackCount: 0,
      owned: true,
    );
  }

  Future<List<Track>> _dailySongs() async {
    final data = await _client.call(
      'music.srfDissInfo.aiDissInfo',
      'uniform_get_Dissinfo',
      {'dirid': 202, 'optype': 3, 'tag': 1, 'userinfo': 0, 'pic_dpi': 300},
      signedIn: true,
    );
    return _tracks(data['songlist']);
  }

  Future<List<Track>> _personalFm() async {
    final data = await _client.call(
      'music.radioProxy.MbTrackRadioSvr',
      'get_radio_track',
      {'id': 99, 'firstplay': 1, 'num': 15},
      signedIn: true,
    );
    return _tracks(data['tracks']);
  }

  Future<List<Collection>> _recommendedPlaylists(int limit) async {
    final data = await _client.call(
      'music.playlist.PlaylistSquare',
      'GetRecommendFeed',
      {'From': 0, 'Size': limit.clamp(1, 60)},
      signedIn: _client.credential != null,
    );
    return arr(data['List'])
        .map((row) => _playlist(at(row, 'Playlist/basic')))
        .nonNulls
        .take(limit.clamp(1, 60))
        .toList();
  }

  @override
  Future<RadioFeed> radioFeed({int limit = 20}) async {
    final auth = _client.credential;
    if (auth == null) {
      return RadioFeed(
        recommended: await _recommendedPlaylists(limit),
        partial: true,
      );
    }

    final (fm, daily, recommended) = await (
      _optionalQq(_personalFm),
      _optionalQq(_dailySongs),
      _optionalQq(() => _recommendedPlaylists(limit)),
    ).wait;
    _client._requireSameAccount(auth);
    if (fm.error != null && daily.error != null && recommended.error != null) {
      throw fm.error!;
    }
    return RadioFeed(
      personalFm: fm.value ?? const [],
      dailySongs: daily.value ?? const [],
      recommended: recommended.value ?? const [],
      partial:
          fm.error != null || daily.error != null || recommended.error != null,
    );
  }

  @override
  Future<List<ExploreSection>> explore() async {
    final auth = _client.credential;
    final parts = await Future.wait([
      if (auth != null)
        _optionalQq(() async {
          final tracks = await _dailySongs();
          _client._requireSameAccount(auth);
          return ExploreSection(
            key: 'qq-daily-songs',
            kind: ExploreKind.dailySongs,
            entries: tracks.map(ExploreEntry.track).toList(),
          );
        }),
      _optionalQq(_newSongs),
      _optionalQq(_newAlbums),
      _optionalQq(_charts),
    ]);
    final sections = parts
        .map((part) => part.value)
        .nonNulls
        .where((section) => section.entries.isNotEmpty)
        .toList();
    if (sections.isEmpty) {
      final error = parts.map((part) => part.error).nonNulls.firstOrNull;
      if (error != null) throw error;
    }
    return sections;
  }

  Future<ExploreSection> _newSongs() async {
    final data = await _client.call(
      'newsong.NewSongServer',
      'get_new_song_info',
      {'type': 5},
    );
    return ExploreSection(
      key: 'qq-new-songs',
      kind: ExploreKind.block,
      title: '新歌速递',
      entries: _tracks(
        data['songlist'],
      ).take(24).map(ExploreEntry.track).toList(),
    );
  }

  Future<ExploreSection> _newAlbums() async {
    final data = await _client.call(
      'newalbum.NewAlbumServer',
      'get_new_album_info',
      {'area': 1, 'sin': 0, 'start': 0, 'num': 20},
    );
    final albums = [
      for (final row in arr(data['albums']))
        {
          ...obj(row),
          if (_albumCover(str(at(row, 'photo/pic_mid'))) case final photo?)
            'picUrl': photo,
        },
    ];
    return ExploreSection(
      key: 'qq-new-albums',
      kind: ExploreKind.block,
      title: '新碟上架',
      entries: albums
          .map(_album)
          .nonNulls
          .map(ExploreEntry.collection)
          .toList(),
    );
  }

  Future<ExploreSection> _charts() async {
    final data = await _client.call(
      'musicToplist.ToplistInfoServer',
      'GetAll',
      {},
    );
    final charts = <String, Collection>{};
    for (final group in arr(data['group'])) {
      for (final row in arr(obj(group)['toplist'])) {
        final id = _positiveQqId(str(obj(row)['topId']) ?? '');
        final title = str(obj(row)['title']);
        if (id == null || title == null) continue;
        final chartId = 'toplist-$id';
        final cover = _text(row, [
          'headPicUrl',
          'frontPicUrl',
          'musichallPicUrl',
        ]);
        charts[chartId] = Collection(
          provider: this.id,
          id: chartId,
          kind: CollectionKind.playlist,
          name: title,
          coverUrl: cover == null ? null : _cover(cover),
          trackCount: integer(obj(row)['totalNum']),
          description: _text(row, ['updateTime', 'intro']),
        );
      }
    }
    return ExploreSection(
      key: 'qq-charts',
      kind: ExploreKind.charts,
      entries: charts.values.map(ExploreEntry.collection).toList(),
    );
  }
}

int? _positiveQqId(String value) {
  if (!RegExp(r'^\d+$').hasMatch(value)) return null;
  final number = int.tryParse(value);
  return number != null && number > 0 ? number : null;
}

int _numericSongId(String id) =>
    _positiveQqId(id) ??
    _positiveQqId(_songKey(id).numeric) ??
    (throw const MusicSdkException(
      'invalidArgument',
      'QQ Music requires a numeric song id',
    ));

bool? _qqFlag(Object? value) => switch (value) {
  true || 1 || '1' => true,
  false || 0 || '0' => false,
  _ => null,
};

Future<({T? value, MusicSdkException? error})> _optionalQq<T>(
  Future<T> Function() read,
) async {
  try {
    return (value: await read(), error: null);
  } on MusicSdkException catch (error) {
    return (value: null, error: error);
  }
}
