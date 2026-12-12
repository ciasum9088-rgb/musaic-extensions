part of '../musaic_spotify.dart';

class _SpotifySearchWalk {
  final tracks = <Track>[];
  final seen = <String>{};
  Future<void>? pending;
  int requestOffset = 0;
  bool done = false;
}

class _SpotifyCatalog {
  const _SpotifyCatalog(this.sdk);
  final SpotifySdk sdk;

  Future<JsonObject> _web(
    String resource, [
    Map<String, String>? query,
  ]) async => obj(
    await sdk._request(Uri.https('api.spotify.com', '/v1/$resource', query)),
  );

  Future<Page<Track>> search(String query, int limit, int offset) async {
    if (query.trim().isEmpty) return Page(items: const [], nextOffset: offset);
    if (!sdk._usesFoliaApi) {
      final size = limit.clamp(1, 10);
      final data = await _web('search', {
        'q': query.trim(),
        'type': 'track',
        'limit': '$size',
        'offset': '$offset',
      });
      final result = obj(data['tracks']);
      final rows = arr(result['items']);
      return _page(
        rows.map(_webTrack).nonNulls,
        offset,
        rows.length,
        integer(result['total']),
        size,
      );
    }
    final keyword = query.trim();
    if (offset < 0)
      throw const MusicSdkException(
        'invalidArgument',
        'Spotify search offset must be nonnegative',
      );
    if (offset == 0) sdk._searches.remove(keyword);
    final walk = sdk._searches.putIfAbsent(keyword, _SpotifySearchWalk.new);
    if (sdk._searches.length > 8)
      sdk._searches.remove(sdk._searches.keys.first);
    final size = limit.clamp(1, 50);
    while (!walk.done && walk.tracks.length < offset + size) {
      final request = walk.pending ??= _loadSearchPage(walk, keyword, size);
      try {
        await request;
      } finally {
        if (identical(walk.pending, request)) walk.pending = null;
      }
    }
    final items = walk.tracks.skip(offset).take(size).toList();
    final next = offset + items.length;
    return Page(
      items: items,
      nextOffset: next,
      hasMore: !walk.done || next < walk.tracks.length,
    );
  }

  Future<void> _loadSearchPage(
    _SpotifySearchWalk walk,
    String keyword,
    int size,
  ) async {
    final data = await sdk._query('searchTracks', {
      'searchTerm': keyword,
      'offset': walk.requestOffset,
      'limit': min(size, 300 - walk.requestOffset),
      'includePreReleases': false,
      'numberOfTopResults': 20,
      'includeAudiobooks': true,
      'includeAuthors': false,
    });
    final rows = arr(at(data, 'searchV2/tracksV2/items'));
    final before = walk.tracks.length;
    for (final row in rows) {
      final track = _spotifyTrack(at(row, 'item/data'));
      if (track != null && walk.seen.add(track.id)) walk.tracks.add(track);
    }
    walk.requestOffset += rows.length;
    walk.done = walk.tracks.length == before || walk.requestOffset >= 300;
  }

  Future<Page<Artist>> searchArtists(
    String query,
    int limit,
    int offset,
  ) async {
    if (query.trim().isEmpty) return Page(items: const [], nextOffset: offset);
    final size = limit.clamp(1, 10);
    final data = await sdk._request(
      Uri.https('api.spotify.com', '/v1/search', {
        'q': query.trim(),
        'type': 'artist',
        'limit': '$size',
        'offset': '$offset',
      }),
    );
    final results = obj(obj(data)['artists']);
    final rows = arr(results['items']);
    final artists = <Artist>[
      for (final row in rows)
        if ((str(obj(row)['id']), str(obj(row)['name'])) case (
          final id?,
          final name?,
        ))
          Artist(
            provider: sdk.id,
            id: id,
            name: name,
            pictureUrl: _spotifyPicture(obj(row)['images']),
          ),
    ];
    return _page(artists, offset, rows.length, integer(results['total']), size);
  }

  Future<JsonObject> _artistOverview(String id) async {
    final data = await sdk._query('queryArtistOverview', {
      'uri': _uri(id, 'artist'),
      'locale': '',
      'preReleaseV2': false,
    });
    return obj(data['artistUnion']);
  }

  Future<Artist> artist(String id) async {
    if (!sdk._usesFoliaApi) {
      _uri(id, 'artist');
      final data = await _web('artists/$id');
      return Artist(
        provider: sdk.id,
        id: _required(data['id'], 'Spotify artist ID'),
        name: _required(data['name'], 'Spotify artist name'),
        pictureUrl: _spotifyPicture(data['images']),
      );
    }
    final row = await _artistOverview(id);
    if (_spotifyId(row['uri'], 'artist') != id) {
      throw const MusicSdkException(
        'unavailable',
        'Spotify artist is unavailable',
      );
    }
    return Artist(
      provider: sdk.id,
      id: id,
      name: _required(at(row, 'profile/name'), 'Spotify artist name'),
      pictureUrl: _spotifyPicture(at(row, 'visuals/avatarImage/sources')),
      description: _plainText(at(row, 'profile/biography/text')),
    );
  }

  Future<Page<Track>> artistTracks(String id, int limit, int offset) async {
    final overview = await _artistOverview(id);
    final rows = arr(at(overview, 'discography/topTracks/items'));
    final selected = rows.skip(offset).take(limit.clamp(1, 100)).toList();
    return _page(
      selected.map((row) => _spotifyTrack(obj(row)['track'])).nonNulls,
      offset,
      selected.length,
      rows.length,
      limit,
    );
  }

  Future<Page<Collection>> artistAlbums(
    String id,
    int limit,
    int offset,
  ) async {
    if (!sdk._usesFoliaApi) {
      _uri(id, 'artist');
      final size = limit.clamp(1, 50);
      final data = await _web('artists/$id/albums', {
        'limit': '$size',
        'offset': '$offset',
      });
      final rows = arr(data['items']);
      return _page(
        rows.map((row) => _webCollection(row, CollectionKind.album)).nonNulls,
        offset,
        rows.length,
        integer(data['total']),
        size,
      );
    }
    final size = limit.clamp(1, 100);
    final response = await sdk._query('queryArtistDiscographyAll', {
      'uri': _uri(id, 'artist'),
      'offset': offset,
      'limit': size,
      'order': 'DATE_DESC',
    });
    final all = obj(at(response, 'artistUnion/discography/all'));
    final rows = arr(all['items']);
    return _page(
      rows
          .map(
            (row) => _spotifyCollection(
              at(row, 'releases/items/0'),
              CollectionKind.album,
            ),
          )
          .nonNulls,
      offset,
      rows.length,
      integer(all['totalCount']),
      size,
    );
  }

  Future<JsonObject> _albumPage(String id, int offset, int limit) async {
    final data = await sdk._query('getAlbum', {
      'uri': _uri(id, 'album'),
      'locale': '',
      'offset': offset,
      'limit': limit,
    });
    return obj(data['albumUnion']);
  }

  Future<Collection> album(String id) async {
    _uri(id, 'album');
    final album = sdk._usesFoliaApi
        ? _spotifyCollection(await _albumPage(id, 0, 1), CollectionKind.album)
        : _webCollection(await _web('albums/$id'), CollectionKind.album);
    return album ??
        (throw const MusicSdkException(
          'unavailable',
          'Spotify album is unavailable',
        ));
  }

  Future<TrackCatalog> trackCatalog(Track track) async {
    if (track.provider != sdk.id) {
      throw const MusicSdkException(
        'providerMismatch',
        'Track belongs to a different provider',
      );
    }
    final resolved =
        track.artists.isNotEmpty &&
            track.artists.every((artist) => artist.id.isNotEmpty) &&
            track.albumId != null
        ? track
        : !sdk._usesFoliaApi
        ? await _webTrackForId(track.id)
        : _spotifyTrack(
            (await sdk._query('getTrack', {
              'uri': _uri(track.id, 'track'),
            }))['trackUnion'],
          );
    if (resolved == null || resolved.id != track.id) {
      throw const MusicSdkException(
        'unavailable',
        'Spotify track is unavailable',
      );
    }
    final albumId = resolved.albumId;
    return TrackCatalog(
      artists: resolved.artists,
      album: albumId == null
          ? null
          : Collection(
              provider: sdk.id,
              id: albumId,
              kind: CollectionKind.album,
              name: resolved.album ?? '',
              coverUrl: resolved.coverUrl,
            ),
    );
  }

  Future<Track?> _webTrackForId(String id) async {
    _uri(id, 'track');
    return _webTrack(await _web('tracks/$id'));
  }

  Future<Lyrics?> lyrics(String id) async {
    if (!sdk._usesFoliaApi) {
      throw const MusicSdkException(
        'unsupported',
        'Spotify Web API does not expose lyrics',
      );
    }
    _uri(id, 'track');
    final uri = Uri.https(
      'spclient.wg.spotify.com',
      '/color-lyrics/v2/track/$id',
      {'format': 'json', 'vocalRemoval': 'false', 'market': 'from_token'},
    );
    Object? answer;
    try {
      answer = await sdk._request(uri, extra: {'app-platform': 'WebPlayer'});
    } on MusicSdkException catch (error) {
      if (error.platformCode == 404) return null;
      rethrow;
    }
    final lyric = obj(obj(answer)['lyrics']);
    if (lyric['syncType'] != 'LINE_SYNCED') return null;
    final output = StringBuffer();
    for (final row in arr(lyric['lines'])) {
      final line = obj(row);
      final ms = integer(line['startTimeMs']);
      final words = str(line['words']);
      if (ms == null || ms < 0 || words == null) continue;
      final minutes = (ms ~/ 60000).toString().padLeft(2, '0');
      final seconds = (ms ~/ 1000 % 60).toString().padLeft(2, '0');
      final fraction = (ms % 1000).toString().padLeft(3, '0');
      output.writeln('[$minutes:$seconds.$fraction]$words');
    }
    return parseLyrics(output.toString());
  }

  Future<JsonObject> _likedPage(int offset, int limit) async => obj(
    at(
      await sdk._query('fetchLibraryTracks', {
        'offset': offset,
        'limit': limit,
      }),
      'me/library/tracks',
    ),
  );

  Future<List<Track>> _likedTracks() async {
    if (!sdk._usesFoliaApi) {
      return (await _webPages(
        'me/tracks',
      )).map((row) => _webTrack(obj(row)['track'])).nonNulls.toList();
    }
    final tracks = <Track>[];
    var offset = 0;
    for (var page = 0; page < 100; page++) {
      final data = await _likedPage(offset, 100);
      final rows = arr(data['items']);
      tracks.addAll(
        rows.map((row) => _spotifyTrack(at(row, 'track/data'))).nonNulls,
      );
      if (!_more(rows.length, offset, 100, data['totalCount'])) break;
      offset += rows.length;
    }
    return tracks;
  }

  Future<List<String>> likedSongIds() async =>
      (await _likedTracks()).map((track) => track.id).toList();

  Future<List<Collection>> _library(CollectionKind kind) async {
    final collections = <Collection>[];
    var offset = 0;
    for (var page = 0; page < 100; page++) {
      final result = await sdk._query('libraryV3', {
        'filters': [kind == CollectionKind.album ? 'Albums' : 'Playlists'],
        'order': null,
        'textFilter': '',
        'features': [],
        'limit': 50,
        'offset': offset,
        'flatten': true,
        'expandedFolders': [],
        'folderUri': null,
        'includeFoldersWhenFlattening': true,
      });
      final data = obj(at(result, 'me/libraryV3'));
      final rows = arr(data['items']);
      collections.addAll(
        rows
            .map((row) => _spotifyCollection(at(row, 'item/data'), kind))
            .nonNulls,
      );
      if (!_more(rows.length, offset, 50, data['totalCount'])) break;
      offset += rows.length;
    }
    return collections;
  }

  Future<List<Collection>> userPlaylists() async {
    if (!sdk._usesFoliaApi) {
      final saved = await _web('me/tracks', {'offset': '0', 'limit': '1'});
      final ownedBy = sdk._session?.user.id;
      return [
        Collection(
          provider: sdk.id,
          id: 'liked',
          kind: CollectionKind.playlist,
          name: '已点赞的歌曲',
          trackCount: integer(saved['total']),
          coverUrl: _webTrack(at(saved, 'items/0/track'))?.coverUrl,
        ),
        ...(await _webPages('me/playlists'))
            .map(
              (row) => _webCollection(
                row,
                CollectionKind.playlist,
                owned: ownedBy != null && at(row, 'owner/id') == ownedBy,
              ),
            )
            .nonNulls,
      ];
    }
    final liked = await _likedPage(0, 1);
    return [
      Collection(
        provider: sdk.id,
        id: 'liked',
        kind: CollectionKind.playlist,
        name: '已点赞的歌曲',
        trackCount: integer(liked['totalCount']),
        coverUrl: _spotifyTrack(at(liked, 'items/0/track/data'))?.coverUrl,
      ),
      ...await _library(CollectionKind.playlist),
    ];
  }

  Future<List<Collection>> favoriteAlbums() async => sdk._usesFoliaApi
      ? _library(CollectionKind.album)
      : (await _webPages('me/albums'))
            .map(
              (row) => _webCollection(obj(row)['album'], CollectionKind.album),
            )
            .nonNulls
            .toList();

  Future<List<Object?>> _webPages(String resource) async {
    final all = <Object?>[];
    var offset = 0;
    for (var page = 0; page < 300; page++) {
      final result = await _web(resource, {'offset': '$offset', 'limit': '50'});
      final rows = arr(result['items']);
      all.addAll(rows);
      final following = str(result['next']);
      if (following == null) return all;
      final uri = Uri.tryParse(following);
      final next = int.tryParse(uri?.queryParameters['offset'] ?? '');
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host != 'api.spotify.com' ||
          uri.port != 443 ||
          uri.userInfo.isNotEmpty ||
          uri.path != '/v1/$resource' ||
          next == null ||
          next <= offset) {
        throw const MusicSdkException(
          'response',
          'Spotify sent an invalid pagination cursor',
        );
      }
      offset = next;
    }
    throw const MusicSdkException(
      'response',
      'Spotify playlist pagination did not finish',
    );
  }

  Future<JsonObject> _playlistPage(String id, int offset, int limit) async =>
      obj(
        (await sdk._query('fetchPlaylist', {
          'uri': _uri(id, 'playlist'),
          'offset': offset,
          'limit': limit,
          'enableWatchFeedEntrypoint': false,
        }))['playlistV2'],
      );

  Future<CollectionDetail> collectionDetail(Collection collection) async {
    _requireCollection(collection);
    if (collection.id == 'liked' &&
        collection.kind == CollectionKind.playlist) {
      return CollectionDetail(tracks: await _likedTracks());
    }
    if (!sdk._usesFoliaApi) {
      switch (collection.kind) {
        case CollectionKind.album:
          final uri = _uri(collection.id, 'album');
          final songs = await _webPages('albums/${collection.id}/tracks');
          return CollectionDetail(
            tracks: songs
                .map((song) => _webTrack(song, parentAlbum: collection))
                .nonNulls
                .toList(),
            subscribed: await _webSubscription(uri),
          );
        case CollectionKind.playlist:
          final uri = _uri(collection.id, 'playlist');
          final head = await _web('playlists/${collection.id}', {
            'fields': 'owner(id)',
          });
          final owner = str(at(head, 'owner/id'));
          final songs = await _webPages('playlists/${collection.id}/items');
          return CollectionDetail(
            tracks: songs
                .map(
                  (song) => _webTrack(obj(song)['item'] ?? obj(song)['track']),
                )
                .nonNulls
                .toList(),
            owner: owner,
            subscribed: owner != null && owner == sdk._session?.user.id
                ? null
                : await _webSubscription(uri),
          );
        default:
          throw const MusicSdkException(
            'unsupported',
            'This collection requires Spotify partner API access',
          );
      }
    }
    if (collection.kind == CollectionKind.personalFm)
      return CollectionDetail(tracks: await _personalFm());
    if (collection.kind == CollectionKind.dailySongs)
      return CollectionDetail(tracks: (await radioFeed(20)).dailySongs);
    final isAlbum = collection.kind == CollectionKind.album;
    final tracks = <Track>[];
    JsonObject? first;
    var offset = 0;
    for (var page = 0; page < 100; page++) {
      final data = await (isAlbum
          ? _albumPage(collection.id, offset, 100)
          : _playlistPage(collection.id, offset, 100));
      first ??= data;
      final content = obj(data[isAlbum ? 'tracksV2' : 'content']);
      final rows = arr(content['items']);
      final album = isAlbum
          ? _spotifyCollection(first, CollectionKind.album)
          : null;
      tracks.addAll(
        rows
            .map(
              (row) => _spotifyTrack(
                isAlbum ? obj(row)['track'] : at(row, 'itemV2/data'),
                parentAlbum: album,
              ),
            )
            .nonNulls,
      );
      if (!_more(rows.length, offset, 100, content['totalCount'])) break;
      offset += rows.length;
    }
    if (!isAlbum) {
      final owned = at(first, 'currentUserCapabilities/canEditItems') == true;
      return CollectionDetail(
        tracks: tracks,
        subscribed: owned ? null : first?['following'] as bool?,
        owner: owned ? sdk._session?.user.id : null,
      );
    }
    final date = str(at(first, 'date/isoString'));
    final year = integer(at(first, 'date/year'));
    bool? saved;
    try {
      final data = await sdk._query('areEntitiesInLibrary', {
        'uris': [_uri(collection.id, 'album')],
      });
      saved = at(data, 'lookup/0/data/saved') as bool?;
    } on MusicSdkException {
      // A catalogue response is usable without library membership.
    }
    return CollectionDetail(
      tracks: tracks,
      subscribed: saved,
      artists: _credits(at(first, 'artists/items')),
      publishedAt: date == null
          ? (year == null ? null : DateTime.utc(year))
          : DateTime.tryParse(date),
    );
  }

  Future<bool?> _webSubscription(String uri) async {
    try {
      final answer = await sdk._request(
        Uri.https('api.spotify.com', '/v1/me/library/contains', {'uris': uri}),
      );
      return arr(answer).whereType<bool>().firstOrNull;
    } on MusicSdkException catch (error) {
      if (error.platformCode == 403 || error.platformCode == 404) return null;
      rethrow;
    }
  }

  Future<void> _changeWebSubscription(String uri, bool subscribed) async {
    await sdk._request(
      Uri.https('api.spotify.com', '/v1/me/library', {'uris': uri}),
      method: subscribed ? 'PUT' : 'DELETE',
    );
  }

  Future<void> likeSong(String id, bool liked) {
    final uri = _uri(id, 'track');
    return sdk._usesFoliaApi
        ? sdk._change(liked ? 'addToLibrary' : 'removeFromLibrary', {
            'libraryItemUris': [uri],
          })
        : _changeWebSubscription(uri, liked);
  }

  Future<void> setSubscribed(Collection collection, bool subscribed) async {
    _requireCollection(collection);
    if (collection.id == 'liked' ||
        (collection.kind != CollectionKind.album &&
            collection.kind != CollectionKind.playlist)) {
      throw const MusicSdkException(
        'unsupported',
        'Spotify cannot subscribe to this collection',
      );
    }
    final uri = _uri(collection.id, collection.kind.name);
    if (!sdk._usesFoliaApi) {
      if (collection.kind == CollectionKind.playlist) {
        final data = await _web('playlists/${collection.id}', {
          'fields': 'owner(id)',
        });
        final owner = str(at(data, 'owner/id'));
        if (owner != null && owner == sdk._session?.user.id) {
          throw const MusicSdkException(
            'unsupported',
            'A Spotify playlist owner cannot subscribe to their own playlist',
          );
        }
      }
      await _changeWebSubscription(uri, subscribed);
      return;
    }
    if (collection.kind == CollectionKind.album) {
      await sdk._change(subscribed ? 'addToLibrary' : 'removeFromLibrary', {
        'libraryItemUris': [uri],
      });
      return;
    }
    final playlist = await _playlistPage(collection.id, 0, 1);
    if (at(playlist, 'currentUserCapabilities/canAdministratePermissions') ==
        true) {
      throw const MusicSdkException(
        'unsupported',
        'A Spotify playlist owner cannot subscribe to their own playlist',
      );
    }
    await sdk._change(
      subscribed ? 'addItemsToRootlist' : 'removeItemsFromRootlist',
      {
        'uris': [uri],
      },
    );
  }

  Future<Collection> createPlaylist(String name) async {
    final title = name.trim();
    if (title.isEmpty)
      throw const MusicSdkException('argument', 'Playlist name is required');
    if (!sdk._usesFoliaApi) {
      final data = await sdk._request(
        Uri.https('api.spotify.com', '/v1/me/playlists'),
        body: {'name': title, 'public': false},
      );
      final playlist = _webCollection(
        data,
        CollectionKind.playlist,
        owned: true,
      );
      if (playlist == null) {
        throw const MusicSdkException(
          'response',
          'Spotify did not return the new playlist',
        );
      }
      return playlist;
    }
    final data = await sdk._request(
      Uri.https('spclient.wg.spotify.com', '/playlist/v2/playlist', {
        'format': 'json',
      }),
      body: {
        'ops': [
          {
            'kind': 'UPDATE_LIST_ATTRIBUTES',
            'updateListAttributes': {
              'newAttributes': {
                'values': {'name': title},
              },
            },
          },
        ],
      },
    );
    final id = _spotifyId(obj(data)['uri'], 'playlist');
    if (id == null)
      throw const MusicSdkException(
        'response',
        'Spotify did not return the new playlist',
      );
    await sdk._change('addItemsToRootlist', {
      'uris': [_uri(id, 'playlist')],
    });
    return Collection(
      provider: sdk.id,
      id: id,
      kind: CollectionKind.playlist,
      name: title,
      trackCount: 0,
      owned: true,
    );
  }

  Future<void> updatePlaylistTracks(
    Collection playlist,
    Iterable<String> songIds,
    bool add,
  ) async {
    _requireCollection(playlist);
    if (playlist.kind != CollectionKind.playlist || playlist.id == 'liked') {
      throw const MusicSdkException(
        'unsupported',
        'This Spotify playlist operation is unavailable',
      );
    }
    final playlistUri = _uri(playlist.id, 'playlist');
    final requested = songIds.map((id) => _uri(id, 'track')).toSet();
    if (requested.isEmpty) return;
    if (!sdk._usesFoliaApi) {
      final playlistResource = 'playlists/${playlist.id}/items';
      var selected = requested;
      if (add) {
        final rows = await _webPages(playlistResource);
        final held = rows
            .map((row) => _webTrack(obj(row)['item'] ?? obj(row)['track']))
            .nonNulls
            .map((track) => _uri(track.id, 'track'))
            .toSet();
        selected = requested.difference(held);
      }
      final tracks = selected.toList();
      String? snapshot;
      for (var start = 0; start < tracks.length; start += 100) {
        final uris = tracks.skip(start).take(100).toList();
        final response = await sdk._request(
          Uri.https('api.spotify.com', '/v1/$playlistResource'),
          method: add ? 'POST' : 'DELETE',
          body: add
              ? {'uris': uris}
              : {
                  'items': uris.map((uri) => {'uri': uri}).toList(),
                  if (snapshot != null) 'snapshot_id': snapshot,
                },
        );
        snapshot = str(obj(response)['snapshot_id']);
      }
      return;
    }
    if (!add) {
      throw const MusicSdkException(
        'unsupported',
        'Spotify partner API does not support removing playlist tracks',
      );
    }
    final held = (await collectionDetail(
      playlist,
    )).tracks.map((track) => _uri(track.id, 'track')).toSet();
    final fresh = requested.difference(held).toList();
    for (var start = 0; start < fresh.length; start += 100) {
      await sdk._change('addToPlaylist', {
        'playlistItemUris': fresh.skip(start).take(100).toList(),
        'playlistUri': playlistUri,
        'newPosition': {'moveType': 'BOTTOM_OF_PLAYLIST', 'fromUid': null},
      });
    }
  }

  void _requireCollection(Collection collection) {
    if (collection.provider != sdk.id) {
      throw const MusicSdkException(
        'providerMismatch',
        'Collection belongs to a different provider',
      );
    }
  }

  Future<List<Track>> _personalFm() async {
    final data = await _likedPage(0, 50);
    final seeds = arr(
      data['items'],
    ).map((row) => _spotifyId(at(row, 'track/_uri'), 'track')).nonNulls;
    for (final seed in seeds.take(3)) {
      final uri = _uri(seed, 'track');
      final url = Uri.https(
        'spclient.wg.spotify.com',
        '/inspiredby-mix/v2/seed_to_playlist/$uri',
        {'response-format': 'json'},
      );
      Object? response;
      try {
        response = await sdk._request(url);
      } on MusicSdkException catch (error) {
        if (error.platformCode == 404) continue;
        rethrow;
      }
      final id = _spotifyId(at(response, 'mediaItems/0/uri'), 'playlist');
      if (id == null) continue;
      final detail = await collectionDetail(
        Collection(provider: sdk.id, id: id, kind: CollectionKind.playlist),
      );
      final tracks = detail.tracks.where((track) => track.id != seed).toList();
      if (tracks.isNotEmpty) return tracks;
    }
    return [];
  }

  Future<Object?> _madeForYou() => sdk._query('browsePage', {
    'uri': 'spotify:page:0JQ5DAt0tbjZptfcdMSKl3',
    'pagePagination': {'offset': 0, 'limit': 20},
    'sectionPagination': {'offset': 0, 'limit': 20},
    'browseEndUserIntegration': 'INTEGRATION_WEB_PLAYER',
    'includeEpisodeContentRatingsV2': true,
  });

  Future<RadioFeed> radioFeed(int limit) async {
    var partial = false;
    List<Track> fm = [], daily = [];
    List<Collection> recommended = [];
    MusicSdkException? fmFailure;
    try {
      fm = await _personalFm();
    } on MusicSdkException catch (error) {
      partial = true;
      fmFailure = error;
    }
    try {
      final data = await _madeForYou();
      final cards = _sections(at(data, 'browse/sections/items'))
          .expand((page) => page.entries)
          .map((entry) => entry.collection)
          .nonNulls
          .where((item) => item.kind == CollectionKind.playlist)
          .toList();
      recommended = cards
          .where((item) => !item.id.startsWith('37i9dQZF1E3'))
          .take(max(0, limit))
          .toList();
      final mix = cards
          .where((item) => item.id.startsWith('37i9dQZF1E3'))
          .firstOrNull;
      if (mix != null) daily = (await collectionDetail(mix)).tracks;
    } on MusicSdkException {
      if (fmFailure != null) throw fmFailure;
      partial = true;
    }
    return RadioFeed(
      personalFm: fm,
      dailySongs: daily,
      recommended: recommended,
      partial: partial,
    );
  }

  List<ExploreSection> _sections(Object? rows) {
    final sections = <ExploreSection>[];
    for (final row in arr(rows)) {
      final key = str(obj(row)['uri']);
      final kind = str(at(row, 'data/__typename'));
      if (key == null ||
          kind == 'HomeRecentlyPlayedSectionData' ||
          kind == 'HomeShortsSectionData')
        continue;
      final cards = arr(
        at(row, 'sectionItems/items'),
      ).map(_spotifyCard).nonNulls.toList();
      if (cards.isEmpty) continue;
      sections.add(
        ExploreSection(
          key: key,
          kind: ExploreKind.block,
          title: str(at(row, 'data/title/transformedLabel')),
          entries: cards.map(ExploreEntry.collection).toList(),
        ),
      );
    }
    return sections;
  }

  Future<List<ExploreSection>> explore() async {
    final home = await sdk._query('home', {
      'timeZone': 'Asia/Shanghai',
      'sp_t': '',
      'facet': '',
      'sectionItemsLimit': 10,
    });
    final sections = _sections(
      at(home, 'home/sectionContainer/sections/items'),
    );
    try {
      final recent = await sdk._query('queryWhatsNewFeed', {
        'offset': 0,
        'limit': 50,
        'onlyUnPlayedItems': false,
        'includedContentTypes': ['ALBUM'],
      });
      final cards = arr(
        at(recent, 'whatsNewFeedItems/items'),
      ).map(_spotifyCard).nonNulls;
      if (cards.isNotEmpty) {
        sections.add(
          ExploreSection(
            key: 'spotify-new-releases',
            kind: ExploreKind.block,
            title: '关注歌手的新发行',
            entries: cards.map(ExploreEntry.collection).toList(),
          ),
        );
      }
    } on MusicSdkException {
      // The remaining home sections may still be usable.
    }
    try {
      final data = await _madeForYou();
      final keys = sections.map((section) => section.key).toSet();
      sections.addAll(
        _sections(
          at(data, 'browse/sections/items'),
        ).where((section) => keys.add(section.key)),
      );
    } on MusicSdkException {
      // The main home response is still usable.
    }
    return sections;
  }
}

Page<T> _page<T>(
  Iterable<T> rows,
  int offset,
  int count,
  int? total,
  int limit,
) => Page(
  items: rows.toList(),
  nextOffset: offset + count,
  total: total,
  hasMore: _more(count, offset, limit, total),
);

bool _more(int size, int offset, int limit, Object? rawTotal) {
  final total = integer(rawTotal);
  return size > 0 && (total == null ? size >= limit : offset + size < total);
}

String? _spotifyId(Object? value, String kind) {
  final uri = str(value);
  final prefix = 'spotify:$kind:';
  if (uri == null || !uri.startsWith(prefix)) return null;
  final id = uri.substring(prefix.length);
  return _spotifyIdPattern.hasMatch(id) ? id : null;
}

final _spotifyIdPattern = RegExp(r'^[a-zA-Z0-9]{22}$');

String _uri(String id, String kind) {
  if (!_spotifyIdPattern.hasMatch(id))
    throw MusicSdkException('argument', 'Invalid Spotify $kind ID');
  return 'spotify:$kind:$id';
}

String? _spotifyPicture(Object? sources) {
  var width = -1;
  String? best;
  for (final row in arr(sources)) {
    final size = integer(obj(row)['width']) ?? 0;
    final url = str(obj(row)['url']);
    if (url != null && size > width) {
      width = size;
      best = url;
    }
  }
  return best;
}

List<ArtistCredit> _credits(Object? sources) => [
  for (final row in arr(sources))
    if (str(at(row, 'profile/name')) case final name?)
      ArtistCredit(id: _spotifyId(obj(row)['uri'], 'artist') ?? '', name: name),
];

Track? _spotifyTrack(Object? row, {Collection? parentAlbum}) {
  final data = obj(row);
  if (data['__typename'] != null && data['__typename'] != 'Track') return null;
  final id = _spotifyId(data['uri'], 'track');
  final title = str(data['name']);
  if (id == null || title == null) return null;
  var credits = _credits(at(data, 'artists/items'));
  if (credits.isEmpty) {
    credits = [
      ..._credits(at(data, 'firstArtist/items')),
      ..._credits(at(data, 'otherArtists/items')),
    ];
  }
  final album = obj(data['albumOfTrack']);
  final ms =
      integer(at(data, 'duration/totalMilliseconds')) ??
      integer(at(data, 'trackDuration/totalMilliseconds')) ??
      0;
  return Track.create(
    provider: 'spotify',
    id: id,
    title: title,
    artists: credits,
    artist: credits.isEmpty
        ? null
        : credits.map((person) => person.name).join(' / '),
    album: parentAlbum?.name ?? str(album['name']),
    albumId: parentAlbum?.id ?? _spotifyId(album['uri'], 'album'),
    coverUrl:
        parentAlbum?.coverUrl ?? _spotifyPicture(at(album, 'coverArt/sources')),
    durationSeconds: max(0, ms) / 1000,
  );
}

Collection? _spotifyCollection(Object? row, CollectionKind kind) {
  final data = obj(row);
  final album = kind == CollectionKind.album;
  final expectedType = album ? 'Album' : 'Playlist';
  if (data['__typename'] != null && data['__typename'] != expectedType)
    return null;
  final id = _spotifyId(data['uri'], kind.name);
  if (id == null) return null;
  final credits = album
      ? _credits(at(data, 'artists/items'))
      : const <ArtistCredit>[];
  return Collection(
    provider: 'spotify',
    id: id,
    kind: kind,
    name: str(data['name']) ?? '',
    coverUrl: _spotifyPicture(
      at(data, album ? 'coverArt/sources' : 'images/items/0/sources'),
    ),
    trackCount:
        integer(
          at(data, album ? 'tracksV2/totalCount' : 'content/totalCount'),
        ) ??
        (album ? integer(at(data, 'tracks/totalCount')) : null),
    creator: album
        ? (credits.isEmpty
              ? null
              : credits.map((person) => person.name).join(', '))
        : str(at(data, 'ownerV2/data/name')),
    description: _plainText(data['description']),
    owned: at(data, 'currentUserCapabilities/canEditItems') == true,
  );
}

Collection? _spotifyCard(Object? row) {
  final data = obj(at(row, 'content/data'));
  return switch (data['__typename']) {
    'Album' => _spotifyCollection(data, CollectionKind.album),
    'Playlist' => _spotifyCollection(data, CollectionKind.playlist),
    _ => null,
  };
}

String? _plainText(Object? value) => str(value)
    ?.replaceAll(RegExp(r'<[^>]*>'), '')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

Track? _webTrack(Object? row, {Collection? parentAlbum}) {
  final data = obj(row);
  if (data['type'] != null && data['type'] != 'track') return null;
  final id = str(data['id']);
  final title = str(data['name']);
  if (id == null || title == null) return null;
  final album = obj(data['album']);
  final credits = <ArtistCredit>[
    for (final artist in arr(data['artists']))
      if (str(obj(artist)['name']) case final name?)
        ArtistCredit(id: str(obj(artist)['id']) ?? '', name: name),
  ];
  return Track.create(
    provider: 'spotify',
    id: id,
    title: title,
    artists: credits,
    artist: credits.isEmpty
        ? null
        : credits.map((credit) => credit.name).join(' / '),
    album: parentAlbum?.name ?? str(album['name']),
    albumId: parentAlbum?.id ?? str(album['id']),
    coverUrl: parentAlbum?.coverUrl ?? _spotifyPicture(album['images']),
    durationSeconds: max(0, integer(data['duration_ms']) ?? 0) / 1000,
  );
}

Collection? _webCollection(
  Object? raw,
  CollectionKind kind, {
  bool owned = false,
}) {
  final row = obj(raw);
  final id = str(row['id']);
  if (id == null) return null;
  return Collection(
    provider: 'spotify',
    id: id,
    kind: kind,
    name: str(row['name']) ?? '',
    coverUrl: _spotifyPicture(row['images']),
    trackCount:
        integer(row['total_tracks']) ??
        integer(at(row, 'items/total')) ??
        integer(at(row, 'tracks/total')),
    creator: str(at(row, 'owner/display_name')),
    description: _plainText(row['description']),
    owned: owned,
  );
}
