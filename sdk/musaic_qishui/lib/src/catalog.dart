part of '../musaic_qishui.dart';

class _QishuiSearchWalk {
  final String id = _uuid();
  final items = <Object?>[];
  final seen = <String>{};
  Future<void>? pending;
  int cursor = 0;
  int pages = 0;
  bool done = false;
}

class _QishuiCatalog {
  const _QishuiCatalog(this.sdk);
  final QishuiSdk sdk;

  Future<Page<T>> search<T>(
    String query,
    int limit,
    int offset,
    String kind,
    T? Function(Object?) decode,
  ) async {
    RangeError.checkNotNegative(offset, 'offset');
    if (query.trim().isEmpty) return Page(items: const [], nextOffset: offset);
    final size = limit.clamp(1, 100);
    final key = (kind, query.trim());
    final kept = sdk._searches.remove(key);
    final walk = offset == 0
        ? _QishuiSearchWalk()
        : kept ?? _QishuiSearchWalk();
    sdk._searches[key] = walk;
    if (sdk._searches.length > 8)
      sdk._searches.remove(sdk._searches.keys.first);

    // One service cursor covers a whole batch. Keep the unreturned rows so
    // a second SDK page can resume the same search instead of replaying it.
    while (!walk.done && walk.items.length < offset + size) {
      if (walk.pages >= 100) {
        throw const MusicSdkException(
          'response',
          'Qishui reached the search page limit',
        );
      }
      final request = walk.pending ??= _loadSearchPage(walk, key, decode);
      try {
        await request;
      } finally {
        if (identical(walk.pending, request)) walk.pending = null;
      }
    }
    final items = walk.items.skip(offset).take(size).cast<T>().toList();
    final nextOffset = offset + items.length;
    return Page(
      items: items,
      nextOffset: nextOffset,
      hasMore: !walk.done || nextOffset < walk.items.length,
      total: walk.done ? walk.items.length : null,
    );
  }

  Future<void> _loadSearchPage<T>(
    _QishuiSearchWalk walk,
    (String, String) key,
    T? Function(Object?) decode,
  ) async {
    final (kind, query) = key;
    final response = await sdk._platform('/search/', {
      'q': query,
      'cursor': walk.cursor.toString(),
      'search_id': walk.id,
      'from_search_id': walk.id,
      'search_method': 'input',
      'search_type': kind,
      'search_scene': 'normal',
      'scene_name': 'search',
      'ab_param': '',
      'last_viewed_media': <String, Object?>{},
    });
    final groups = arr(response['result_groups']).map(obj);
    final category =
        groups.where((row) => row['id'] == '${kind}s').firstOrNull ??
        (kind == 'track' ? groups.firstOrNull : null);
    if (category == null) {
      if (groups.isEmpty) {
        walk.done = true;
        return;
      }
      throw const MusicSdkException(
        'response',
        'Qishui returned a different search category',
      );
    }
    final rows = arr(category['data']);
    final more = rows.isNotEmpty && category['has_more'] == true;
    final next = integer(category['next_cursor']);
    if (more && (next == null || next <= walk.cursor)) {
      throw const MusicSdkException(
        'response',
        'Qishui search cursor did not advance',
      );
    }
    for (final row in rows) {
      final item = decode(at(row, 'entity/$kind'));
      final id = switch (item) {
        Track track => track.id,
        Artist artist => artist.id,
        _ => null,
      };
      if (item != null && (id == null || walk.seen.add(id)))
        walk.items.add(item);
    }
    walk.pages++;
    walk.done = !more;
    if (more) walk.cursor = next!;
  }

  Future<Artist> artist(String id) async {
    final result = _qishuiArtist(
      (await sdk._platform('/artist/detail/', {
        'artist_id': id,
      }))['artist_info'],
    );
    if (result == null || result.id != id)
      throw const MusicSdkException(
        'unavailable',
        'Qishui artist is unavailable',
      );
    return result;
  }

  Future<Page<Track>> artistTracks(String id, int limit, int offset) async {
    final data = await sdk._platform('/artist/tracks/', {
      'artist_id': id,
      'count': 50,
      'cursor': '0',
    });
    final rows = arr(data['tracks']);
    final selected = rows.skip(offset).take(limit.clamp(1, 100)).toList();
    final nextOffset = offset + selected.length;
    return Page(
      items: selected.map(_qishuiTrack).nonNulls.toList(),
      nextOffset: nextOffset,
      total: rows.length,
      hasMore: nextOffset < rows.length,
    );
  }

  Future<JsonObject> _trackEntity(String id) async {
    if (!_songId.hasMatch(id))
      throw const MusicSdkException('argument', 'Invalid Qishui track ID');
    final answer = await sdk._platform('/media/mget/', {
      'media_list': [
        {'id': id, 'type': 'track'},
      ],
      'card_context': <String, Object?>{},
    });
    for (final row in arr(answer['media_list'])) {
      final key =
          str(obj(row)['media_id']) ??
          str(at(row, 'track_entity/base_info/id'));
      if (key == id) {
        final track = obj(obj(row)['track_entity']);
        if (track.isNotEmpty) return track;
      }
    }
    throw const MusicSdkException('unavailable', 'Qishui track unavailable');
  }

  Future<Track?> trackDetails(String id) async {
    try {
      final track = _qishuiTrack(await _trackEntity(id));
      return track?.id == id ? track : null;
    } on MusicSdkException catch (error) {
      if (error.code == 'unavailable') return null;
      rethrow;
    }
  }

  Future<TrackCatalog> trackCatalog(Track track) async {
    sdk.requireTrack(track);
    if (track.artists.isNotEmpty &&
        track.artists.every((credit) => credit.id.isNotEmpty)) {
      return TrackCatalog(artists: track.artists);
    }
    final resolved = _qishuiTrack(await _trackEntity(track.id));
    if (resolved == null)
      throw const MusicSdkException(
        'unavailable',
        'Qishui track is unavailable',
      );
    return TrackCatalog(artists: resolved.artists);
  }

  Future<Lyrics?> lyrics(String id) async {
    final entity = await _trackEntity(id);
    final info = obj(at(entity, 'display_info/lyric_info'));
    final text = str(at(info, 'lyric_entity/content'));
    if (text == null) return null;
    final translations = obj(info['lang_translations']);
    final candidate =
        translations['zh-CN'] ??
        translations['ZH-HANS-CN'] ??
        translations.values.firstOrNull;
    return parseLyrics(text, translation: str(obj(candidate)['content']));
  }

  Future<AudioSource> audioSource(Track track, AudioQuality quality) async {
    sdk.requireTrack(track);
    final entity = await _trackEntity(track.id);
    final wanted = switch (quality) {
      AudioQuality.standard => 0,
      AudioQuality.high || AudioQuality.ultra => 1,
      AudioQuality.lossless => 2,
      AudioQuality.hires => 3,
    };
    for (final kind in ['full', 'preview']) {
      final info = obj(at(entity, 'player_info/$kind/video_model_info'));
      if (info.isEmpty) continue;
      final model = info['video_model'];
      final decoded = model is String ? jsonDecode(model) : model;
      var tracks = arr(
        obj(decoded)['video_list'],
      ).map((row) => _media(row, embedded: true)).nonNulls.toList();
      final target = _mediaUrl(info['url_player_info']);
      if (tracks.isEmpty && target != null) {
        final result = (await sdk._request(target)).data;
        final rows =
            at(result, 'Result/Data/PlayInfoList') ??
            at(result, 'data/PlayInfoList') ??
            result['PlayInfoList'];
        tracks = arr(
          rows,
        ).map((row) => _media(row, embedded: false)).nonNulls.toList();
      }
      if (tracks.isEmpty) continue;
      final matching = tracks.where((row) => row.rank <= wanted).toList();
      final pool = matching.isEmpty ? tracks : matching;
      pool.sort((a, b) {
        final cmp = b.rank.compareTo(a.rank);
        return cmp != 0 ? cmp : b.bitrate.compareTo(a.bitrate);
      });
      final selected = pool.first;
      final suffix = selected.url.pathSegments.lastOrNull
          ?.split('.')
          .lastOrNull;
      return AudioSource(
        url: selected.url,
        preview: kind == 'preview',
        extension:
            selected.format ??
            (suffix != null && suffix.length <= 4
                ? suffix.toLowerCase()
                : 'm4a'),
        quality: const [
          AudioQuality.standard,
          AudioQuality.high,
          AudioQuality.lossless,
          AudioQuality.hires,
        ][selected.rank],
      );
    }
    throw const MusicSdkException(
      'unsupported',
      'Qishui did not provide a plaintext audio stream',
    );
  }

  Future<List<Collection>> userPlaylists() async {
    final playlists = <Collection>[
      Collection(
        provider: sdk.id,
        id: 'recent-played',
        kind: CollectionKind.playlist,
        name: '汽水最近播放',
      ),
    ];
    for (final (path, key) in [
      ('/me/playlist/', 'playlists'),
      ('/me/collection/mixed/', 'mixed_collections'),
    ]) {
      final rows = await _paginate(
        path,
        (cursor) => {
          'count': 100,
          'cursor': cursor,
          'item_types': ['playlist'],
        },
        (data) => arr(data[key] ?? data['playlist_list']),
        signedIn: true,
        initial: '',
      );
      playlists.addAll(rows.map(_qishuiCollection).nonNulls);
    }
    final seen = <String>{};
    return playlists
        .where((collection) => seen.add(collection.id.split('-').first))
        .toList();
  }

  Future<CollectionDetail> collectionDetail(Collection collection) async {
    if (collection.provider != sdk.id) {
      throw const MusicSdkException(
        'providerMismatch',
        'Collection belongs to a different provider',
      );
    }
    if (collection.kind == CollectionKind.personalFm) {
      final scene = collection.id.startsWith('scene-')
          ? collection.id.substring(6)
          : null;
      final feed = await _feed('fm', scene: scene);
      return CollectionDetail(tracks: feed.tracks);
    }
    if (collection.kind != CollectionKind.playlist) {
      throw const MusicSdkException(
        'unsupported',
        'Qishui cannot read this collection type',
      );
    }
    if (collection.id == 'recent-played') {
      final rows = await _paginate(
        '/me/recent-played/',
        (cursor) => {
          'count': 100,
          'cursor': cursor,
          'media_type': 'track',
          'scene': 'me_tab',
        },
        (data) => arr(data['media']),
        signedIn: true,
        initial: '',
      );
      return CollectionDetail(
        tracks: rows
            .map((row) => _qishuiTrack(obj(row)['media']))
            .nonNulls
            .toList(),
      );
    }
    final cut = collection.id.indexOf('-');
    final id = cut < 0 ? collection.id : collection.id.substring(0, cut);
    final owner = cut < 0 ? '' : collection.id.substring(cut + 1);
    final rows = await _paginate(
      '/playlist/detail/',
      (cursor) => {
        'playlist_id': id,
        'owner_id': owner,
        'count': 100,
        'cursor': cursor,
        'type': null,
      },
      (data) => arr(data['media_entities']),
      signedIn: sdk._credential != null,
      initial: '0',
    );
    return CollectionDetail(tracks: rows.map(_qishuiTrack).nonNulls.toList());
  }

  Future<List<Object?>> _paginate(
    String path,
    JsonObject Function(String) body,
    List<Object?> Function(JsonObject) dataRows, {
    required bool signedIn,
    required String initial,
  }) async {
    final items = <Object?>[];
    final seen = <String>{};
    var cursor = initial;
    while (seen.length < 500 && seen.add(cursor)) {
      final data = await sdk._platform(path, body(cursor), signedIn: signedIn);
      final rows = dataRows(data);
      items.addAll(rows);
      if (data['has_more'] != true) return items;
      final next = str(data['next_cursor']);
      if (rows.isEmpty || next == null || seen.contains(next)) {
        throw const MusicSdkException(
          'response',
          'Qishui playlist cursor did not advance',
        );
      }
      cursor = next;
    }
    throw const MusicSdkException(
      'response',
      'Qishui reached the playlist page limit',
    );
  }

  Future<({List<Track> tracks, bool more})> _feed(
    String queue, {
    String? scene,
    bool first = false,
  }) async {
    final key = (queue, scene);
    final current = first || sdk._activeScenes[queue] != scene
        ? null
        : sdk._feedRequests[key];
    final count = current?.count ?? 0;
    final selectedAt = current?.selectedAt ?? sdk.nowMillis;
    final total = ++sdk._feedTotal;
    final generation = sdk._generation;
    final sceneId = int.tryParse(scene ?? '');
    final data = await sdk._platform('/feed/song-tab/', {
      'played_media': [],
      'is_first_request': count == 0,
      'with_client_cache': count != 0,
      'is_did_first_request': false,
      'count': 20,
      'feed_preference': {
        'scene_mode_id': sceneId,
        'scene_mode_select_time': sceneId == null ? null : selectedAt,
        'preference_mode': null,
        'total_request_count': total,
        'preference_mode_request_count': count + 1,
        'current_mode_request_count': count + 1,
      },
    }, signedIn: sdk._credential != null);
    if (sdk._generation == generation) {
      sdk._feedRequests[key] = (count: count + 1, selectedAt: selectedAt);
      sdk._activeScenes[queue] = scene;
    }
    final rows = arr(
      data['items'],
    ).where((row) => obj(row)['type'] == null || obj(row)['type'] == 'track');
    return (
      tracks: rows.map(_qishuiTrack).nonNulls.toList(),
      more: data['has_more'] == true,
    );
  }

  Future<RadioFeed> radioFeed(int limit) async {
    var partial = false;
    List<Track> fm = [];
    final scenes = <Collection>[];
    MusicSdkException? failure;
    try {
      fm = (await _feed('fm')).tracks;
    } on MusicSdkException catch (error) {
      failure = error;
      partial = true;
    }
    try {
      final data = await sdk._platform('/feed/mode/', {});
      final seen = <String>{};
      for (final block in arr(data['feed_mode_block'])) {
        for (final row in arr(obj(block)['feed_mode'])) {
          final mode = obj(at(row, 'entity/feed_mode'));
          final id = str(at(mode, 'scene_mode/scene_mode_id'));
          final name = str(mode['text']);
          if (id == null || name == null || !seen.add(id)) continue;
          scenes.add(
            Collection(
              provider: sdk.id,
              id: 'scene-$id',
              kind: CollectionKind.personalFm,
              name: name,
              coverUrl: _qishuiImage(mode['url_info']),
              description: str(obj(block)['title']),
            ),
          );
        }
      }
    } on MusicSdkException {
      if (failure != null) throw failure;
      partial = true;
    }
    return RadioFeed(
      personalFm: fm,
      recommended: scenes.take(max(0, limit)).toList(),
      partial: partial,
    );
  }

  Future<List<ExploreSection>> explore() async {
    sdk._shown.clear();
    for (var page = 0; page < 3; page++) {
      final feed = await _feed('explore', first: page == 0);
      final items = feed.tracks
          .where((track) => sdk._shown.add(track.id))
          .toList();
      if (items.isNotEmpty)
        return [
          ExploreSection(
            key: 'qishui-stream',
            kind: ExploreKind.block,
            title: '为你推荐',
            entries: items.map(ExploreEntry.track).toList(),
          ),
        ];
      if (!feed.more) break;
    }
    return [];
  }
}

final _songId = RegExp(r'^[0-9]+$');

String _uuid() {
  final hex = randomHex(16);
  final variant = (int.parse(hex[16], radix: 16) & 3 | 8).toRadixString(16);
  return [
    hex.substring(0, 8),
    hex.substring(8, 12),
    '4' + hex.substring(13, 16),
    variant + hex.substring(17, 20),
    hex.substring(20),
  ].join('-');
}

String? _qishuiImage(Object? raw) {
  if (raw is String) return raw.startsWith('https://') ? raw : null;
  final info = obj(raw);
  final url = arr(
    info['urls'],
  ).map(str).nonNulls.where((url) => url.startsWith('https://')).firstOrNull;
  if (url == null || !url.endsWith('/')) return url;
  final uri = str(info['uri']);
  if (uri == null) return url;
  final template = str(info['template_prefix']);
  return '$url$uri' + (template == null ? '' : '~$template-image.image');
}

Track? _qishuiTrack(Object? raw) {
  final source = obj(raw);
  final entity = obj(
    source['track_entity'] ??
        at(source, 'entity/media/track_entity') ??
        at(source, 'entity/track') ??
        source['track'] ??
        source,
  );
  final base = obj(entity['base_info']);
  final id = str(base['id']) ?? str(entity['id']);
  if (id == null || !_songId.hasMatch(id)) return null;
  final names = arr(
    at(entity, 'related_info/artist_links') ??
        at(base, 'song_maker_team/composers'),
  );
  final credits = <ArtistCredit>[
    for (final person in names)
      if (str(obj(person)['name']) case final name?)
        ArtistCredit(id: str(obj(person)['id']) ?? '', name: name),
  ];
  return Track.create(
    provider: 'qishui',
    id: id,
    title: str(base['name']) ?? '',
    artists: credits,
    artist: credits.isEmpty
        ? null
        : credits.map((person) => person.name).join(' / '),
    album: str(at(entity, 'related_info/album_link/name')),
    coverUrl: _qishuiImage(at(entity, 'display_info/cover_url')),
    durationSeconds: max(0, integer(base['duration_ms']) ?? 0) / 1000,
  );
}

Artist? _qishuiArtist(Object? raw) {
  final base = obj(obj(raw)['base_info'] ?? raw);
  final id = str(base['id']);
  final name = str(base['name']);
  if (id == null || name == null) return null;
  return Artist(
    provider: 'qishui',
    id: id,
    name: name,
    pictureUrl: _qishuiImage(base['url_avatar']),
    description: str(base['desc']) ?? str(base['intro']),
  );
}

Collection? _qishuiCollection(Object? raw) {
  final info = obj(obj(raw)['playlist'] ?? raw);
  final base = obj(info['base_info']);
  final id = str(base['id']);
  final title = str(base['title']) ?? str(base['name']);
  if (id == null || title == null) return null;
  final owner =
      str(base['owner_id']) ?? str(at(info, 'relation_info/owner/id')) ?? '';
  return Collection(
    provider: 'qishui',
    id: '$id-$owner',
    kind: CollectionKind.playlist,
    name: title,
    coverUrl: _qishuiImage(at(info, 'display_info/url_cover')),
    trackCount: integer(at(info, 'resource_cnt/track_cnt')),
    creator: str(at(info, 'relation_info/owner/nickname')),
    description: str(base['desc']) ?? str(base['intro']),
  );
}

({Uri url, int rank, int bitrate, String? format})? _media(
  Object? raw, {
  required bool embedded,
}) {
  final row = obj(raw);
  final protected = [
    at(row, 'encrypt_info/encrypt'),
    at(row, 'encrypt_info/spade_a'),
    row['PlayAuth'],
    row['Encrypt'],
  ];
  if (protected.any(
    (value) =>
        value == true ||
        (value is num && value != 0) ||
        (value is String && value.isNotEmpty),
  ))
    return null;
  final url = _mediaUrl(row[embedded ? 'main_url' : 'MainPlayUrl']);
  if (url == null) return null;
  final metadata = embedded ? obj(row['video_meta']) : row;
  final rank = switch (metadata[embedded ? 'quality' : 'Quality']) {
    'higher' || 'highest' => 1,
    'lossless' => 2,
    'hi_res' => 3,
    _ => 0,
  };
  return (
    url: url,
    rank: rank,
    bitrate: integer(metadata[embedded ? 'bitrate' : 'Bitrate']) ?? 0,
    format: str(metadata[embedded ? 'vtype' : 'Format']),
  );
}

Uri? _mediaUrl(Object? value) {
  final uri = Uri.tryParse(str(value) ?? '');
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443)
    return null;
  for (final suffix in _mediaHosts) {
    if (uri.host == suffix || uri.host.endsWith('.$suffix')) return uri;
  }
  return null;
}

const _mediaHosts = [
  '365yg.com',
  'douyinvod.com',
  'douyinscdn.com',
  'bytefcdn.com',
  'bytecdn.cn',
  'byteicdn.com',
  'ibytedtos.com',
  'pstatp.com',
  'snssdk.com',
  'bytedance.com',
  'bytetos.com',
  'volcvideo.com',
  'volccdn.com',
  'volces.com',
  'volcengineapi.com',
  'douyin.com',
  'qishui.com',
  'zijieapi.com',
];
