import 'dart:convert';
import 'dart:math';

import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const _prefix = '/api/luna/v1/platform';
const _common = <String, String>{
  'aid': '765213',
  'app_id': '765213',
  'app_name': 'byte_autoservice_lite',
  'version_code': '100010',
  'version_name': '1.0.10',
  'channel': 'bydSong',
  'sdk_aid': '753999',
  'caller_name': 'luna_open_sdk',
  'sdk_version_code': '100000100',
  'sdk_version_name': '0.0.1',
  'sdk_channel': 'Test',
  'vehicle_type': 'BYD',
  'device_brand': 'BYD',
  'device_type': 'BYD',
  'device_platform': 'android',
  'resolution': '1920x1080',
  'os_version': '13',
  'ac': 'wifi',
};

// Keep rotating query credentials out of the persisted cover identity.
Object? _cover(ResourceId owner, Object? url) {
  if (url is! String || owner.scope != ResourceScope.catalog) return url;
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.path.length < 2) return url;
  final version = base64Url.encode(utf8.encode(uri.path)).replaceAll('=', '');
  if (version.length > 256) return url;
  return ArtworkReference(
    ResourceId(
      owner.sourceId,
      MusicResourceKind.artwork,
      '${owner.kind.name}:${owner.id}',
      scope: ResourceScope.catalog,
    ),
    url,
    version: version,
    rendition: 'primary',
  ).toWire();
}

class QishuiExtension
    implements
        MusicSourceExtension,
        PagedSearchCapability,
        TracksCapability,
        ArtworkCapability,
        ArtistsCapability,
        LyricsCapability {
  late ExtensionContext _context;
  late String _device;
  String? _token;
  final _tracks = <String, Track>{};
  final _artists = <String, Artist>{};

  @override
  Future<void> initialize(ExtensionContext context) async {
    _context = context;
    _device = '1' + _digits(18, 10);
  }

  @override
  Future<void> dispose() async {
    _token = null;
    _tracks.clear();
    _artists.clear();
  }

  String _digits(int length, int radix) {
    final random = Random();
    final result = StringBuffer();
    for (var i = 0; i < length; i++) {
      result.write(random.nextInt(radix).toRadixString(radix));
    }
    return result.toString();
  }

  String _searchId() =>
      '${_digits(8, 16)}-${_digits(4, 16)}-4${_digits(3, 16)}-8${_digits(3, 16)}-${_digits(12, 16)}';

  String _url(String host, String path, {bool token = false}) =>
      Uri.https(host, '$_prefix$path', <String, String>{
        ..._common,
        'device_id': _device,
        'did': _device,
        'iid': _device,
        'vehicle_id': 'qishui-$_device',
        '_timestamp': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
        '_nonce': '${Random().nextInt(65536)}',
        if (token) 'trigger_type': 'cold_start',
      }).toString();

  Future<String> _visitor() async {
    final cached = _token;
    if (cached != null) return cached;
    final reply = await _context.request(
      'GET',
      _url('open.qishui.com', '/client/token/get/', token: true),
      headers: {'user-agent': 'LunaOpenSDK/1.0.10'},
    );
    if (reply.status != 200)
      throw StateError('Qishui visitor HTTP ${reply.status}');
    final value = _map(jsonDecode(reply.body))['client_token'];
    if (value is! String || value.isEmpty)
      throw const FormatException('Missing Qishui visitor token');
    _token = value;
    return value;
  }

  Future<Map> _api(String path, Map<String, Object?> fields) async {
    final body = jsonEncode({...fields, 'common_params': <String, Object?>{}});
    for (var i = 0; i < 2; i++) {
      final token = await _visitor();
      final reply = await _context.request(
        'POST',
        _url('open.douyin.com', path),
        headers: {
          'user-agent': 'LunaOpenSDK/1.0.10',
          'access-token': token,
          'content-type': 'application/json',
        },
        body: body,
      );
      if (reply.status != 200) throw StateError('Qishui HTTP ${reply.status}');
      final result = _map(jsonDecode(reply.body));
      final value = result['data'];
      final code = (result['err_no'] ?? _map(value)['error_code'] ?? 0)
          .toString();
      if (code == '28001008') {
        if (_token == token) _token = null;
        continue;
      }
      if (code != '0' || value is! Map)
        throw StateError('Qishui request failed ($code)');
      return value;
    }
    throw StateError('Qishui visitor token expired');
  }

  ResourceId _ref(MusicResourceKind kind, String id) =>
      ResourceId('qishui', kind, _id(id), scope: ResourceScope.catalog);

  String _checkedId(ResourceId ref, MusicResourceKind kind) {
    if (ref.kind != kind ||
        ref.sourceId != 'qishui' ||
        ref.scope == ResourceScope.account)
      throw const FormatException('Invalid Qishui resource');
    return _id(ref.id);
  }

  Track _track(Map item) {
    final row = _map(item['track_entity'] ?? item['track'] ?? item);
    final base = _map(row['base_info']);
    final names = <String>[];
    final authors =
        _map(row['related_info'])['artist_links'] ??
        _map(base['song_maker_team'])['composers'];
    for (final artist in _list(authors)) {
      final name = _map(artist)['name'];
      if (name is String && name.isNotEmpty) names.add(name);
    }
    final ms = int.tryParse('${base['duration_ms']}') ?? 0;
    final ref = _ref(MusicResourceKind.track, '${base['id'] ?? row['id']}');
    return Track(
      ref,
      base['name'] as String,
      extra: {
        'artist': names.join(' / '),
        if (ms > 0) 'durationMs': ms,
        'artwork': _cover(ref, _image(_map(row['display_info'])['cover_url'])),
      },
    );
  }

  Artist _artist(Map item) {
    final row = _map(item['base_info'] ?? item);
    final ref = _ref(MusicResourceKind.artist, '${row['id']}');
    return Artist(
      ref,
      row['name'] as String,
      extra: {'artwork': _cover(ref, _image(row['url_avatar']))},
    );
  }

  Future<Map?> _entity(String id) async {
    final data = await _api('/media/mget/', {
      'media_list': [
        {'id': _id(id), 'type': 'track'},
      ],
      'card_context': <String, Object?>{},
    });
    for (final row in _list(data['media_list'])) {
      final entity = _map(_map(row)['track_entity']);
      if ('${_map(entity['base_info'])['id']}' == id) return entity;
    }
    return null;
  }

  Future<Track?> _trackDetails(String id) async {
    final entity = await _entity(id);
    return entity == null ? null : _track(entity);
  }

  Future<List<Map>> _recommendations() async {
    Map data;
    try {
      data = await _api('/feed/song-tab/', {
        'played_media': [],
        'is_first_request': true,
        'with_client_cache': false,
        'is_did_first_request': false,
        'count': 20,
        'feed_preference': {
          'scene_mode_id': null,
          'scene_mode_select_time': null,
          'preference_mode': null,
          'total_request_count': 1,
          'preference_mode_request_count': 1,
          'current_mode_request_count': 1,
        },
      });
    } catch (error) {
      if (!error.toString().contains('Network denied')) throw error;
      return (await _search<Map>(
        'track',
        '华语流行',
        20,
        null,
        (row) => row,
      )).items;
    }
    final rows = <Map>[];
    for (final item in _list(data['items'])) {
      final entity = _map(_map(item)['entity']);
      final row = _map(entity['media'])['track_entity'];
      if (row is Map) rows.add(row);
    }
    return rows;
  }

  Future<Page<T>> _home<T>(
    CatalogQuery query,
    String kind,
    Map<String, T> items,
  ) async {
    final key = jsonEncode(['home', kind, query.limit]);
    var offset = 0;
    if (query.cursor != null) {
      final state = jsonDecode(query.cursor!);
      if (state is! List ||
          state.length != 2 ||
          state[0] != key ||
          state[1] is! int ||
          (state[1] as int) <= 0 ||
          (state[1] as int) > 10000)
        throw const FormatException('Invalid Qishui home cursor');
      offset = state[1] as int;
    }
    if (_tracks.isEmpty) {
      for (final row in await _recommendations()) {
        final base = _map(row['base_info']);
        if (base['id'] == null || base['name'] is! String) continue;
        final track = _track(row);
        _tracks[track.ref.id] = track;
        for (final link in _list(_map(row['related_info'])['artist_links'])) {
          if (link is! Map || link['id'] == null || link['name'] is! String)
            continue;
          final artist = _artist(link);
          _artists[artist.ref.id] = artist;
        }
      }
    }
    final next = offset + query.limit;
    return Page<T>(
      items.values.skip(offset).take(query.limit).toList(),
      nextCursor: next < items.length ? jsonEncode([key, next]) : null,
    );
  }

  // A platform cursor addresses a batch. Resume inside it when Musaic requests a shorter page.
  Future<Page<T>> _search<T>(
    String kind,
    String text,
    int limit,
    String? cursor,
    T Function(Map) convert,
  ) async {
    if (text.isEmpty) return Page<T>([]);
    final key = jsonEncode([kind, text, limit]);
    var searchId = _searchId();
    var position = 0;
    var skip = 0;
    if (cursor != null) {
      final state = jsonDecode(cursor);
      if (state is! List ||
          state.length != 4 ||
          state[0] != key ||
          state[1] is! String ||
          state[2] is! int ||
          state[3] is! int)
        throw const FormatException('Invalid Qishui cursor');
      searchId = state[1] as String;
      position = state[2] as int;
      skip = state[3] as int;
      if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(searchId) ||
          position < 0 ||
          position > 10000 ||
          skip < 0 ||
          skip > 1000)
        throw const FormatException('Invalid Qishui position');
    }
    final data = await _api('/search/', {
      'q': text,
      'cursor': '$position',
      'search_id': searchId,
      'from_search_id': searchId,
      'search_method': 'input',
      'search_type': kind,
      'search_scene': 'normal',
      'scene_name': 'search',
      'ab_param': '',
      'last_viewed_media': <String, Object?>{},
    });
    for (final group in _list(data['result_groups'])) {
      if (group is! Map || group['id'] != '${kind}s') continue;
      final rows = _list(group['data']);
      final items = <T>[];
      for (final row in rows.skip(skip)) {
        skip++;
        final value = _map(_map(row)['entity'])[kind];
        if (value is Map) items.add(convert(value));
        if (items.length == limit) break;
      }
      String? next;
      if (skip < rows.length) {
        next = jsonEncode([key, searchId, position, skip]);
      } else if (group['has_more'] == true && items.isNotEmpty) {
        final after = int.tryParse('${group['next_cursor']}');
        if (after != null && after > position && after <= 10000)
          next = jsonEncode([key, searchId, after, 0]);
      }
      return Page<T>(items, nextCursor: next);
    }
    return Page<T>([]);
  }

  @override
  Future<SearchResult> search(String query) =>
      searchPage(SearchPageRequest(query));

  @override
  Future<SearchResult> searchPage(SearchPageRequest request) async =>
      SearchResult(
        await _search<Track>(
          'track',
          request.query.trim(),
          request.limit,
          request.cursor,
          _track,
        ),
      );

  @override
  Future<Page<ArtworkReference>> queryArtwork(CatalogQuery query) async {
    const empty = Page<ArtworkReference>([]);
    final item = query.item;
    if (item == null ||
        item.scope != ResourceScope.catalog ||
        item.sourceId != 'qishui' ||
        item.kind != MusicResourceKind.artwork ||
        query.artworkRendition != 'primary' ||
        query.artworkVersion == null)
      return empty;
    final parts = item.id.split(':');
    if (parts.length != 2 || parts.last.isEmpty) return empty;
    CatalogQuery exact(MusicResourceKind kind) => CatalogQuery(
      item: ResourceId(
        'qishui',
        kind,
        parts.last,
        scope: ResourceScope.catalog,
      ),
    );
    final List<MusicEntity> rows;
    if (parts.first == 'track') {
      rows = (await queryTracks(exact(MusicResourceKind.track))).items;
    } else if (parts.first == 'artist') {
      rows = (await queryArtists(exact(MusicResourceKind.artist))).items;
    } else {
      return empty;
    }
    for (final row in rows) {
      if (row.ref.id != parts.last) continue;
      final data = row.extra['artwork'];
      if (data is! Map) return empty;
      final cover = ArtworkReference.fromWire(item.sourceId, data);
      if (cover.ref.id == item.id &&
          cover.version == query.artworkVersion &&
          cover.rendition == query.artworkRendition)
        return Page<ArtworkReference>([cover]);
    }
    return empty;
  }

  @override
  Future<Page<Track>> queryTracks(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final track = await _trackDetails(
        _checkedId(item, MusicResourceKind.track),
      );
      return Page<Track>(track == null ? [] : [track]);
    }
    final parent = query.parent;
    if (parent == null && query.text.trim().isEmpty)
      return _home<Track>(query, 'tracks', _tracks);
    if (parent == null)
      return _search<Track>(
        'track',
        query.text.trim(),
        query.limit,
        query.cursor,
        _track,
      );
    if (parent.kind != MusicResourceKind.artist) return const Page<Track>([]);
    final id = _checkedId(parent, MusicResourceKind.artist);
    final key = jsonEncode([id, query.limit, query.text]);
    var offset = 0;
    if (query.cursor != null) {
      final state = jsonDecode(query.cursor!);
      if (state is! List ||
          state.length != 2 ||
          state[0] != key ||
          state[1] is! int)
        throw const FormatException('Invalid Qishui artist cursor');
      offset = state[1] as int;
      if (offset < 1 || offset >= 50)
        throw const FormatException('Invalid Qishui artist offset');
    }
    final data = await _api('/artist/tracks/', {
      'artist_id': id,
      'count': 50,
      'cursor': '0',
    });
    final rows = _list(data['tracks']);
    final tracks = <Track>[];
    for (final row in rows.skip(offset).take(query.limit)) {
      tracks.add(_track(_map(row)));
    }
    final next = offset + tracks.length;
    return Page<Track>(
      tracks,
      nextCursor: next < rows.length && next < 50
          ? jsonEncode([key, next])
          : null,
    );
  }

  @override
  Future<Page<Artist>> queryArtists(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final id = _checkedId(item, MusicResourceKind.artist);
      final data = await _api('/artist/detail/', {'artist_id': id});
      final raw = data['artist_info'];
      if (raw is! Map) return const Page<Artist>([]);
      final artist = _artist(raw);
      return Page<Artist>(artist.ref.id == id ? [artist] : []);
    }
    if (query.parent != null) return const Page<Artist>([]);
    if (query.text.trim().isEmpty)
      return _home<Artist>(query, 'artists', _artists);
    return _search<Artist>(
      'artist',
      query.text.trim(),
      query.limit,
      query.cursor,
      _artist,
    );
  }

  @override
  Future<LyricsSupport> lyricsSupport() async =>
      const LyricsSupport(lookup: true, search: true);

  LyricsCandidate _candidate(Track track) => LyricsCandidate(
    track.ref.id,
    LyricsRecording(
      title: track.title,
      artist: track.extra['artist'] as String?,
      identifiers: {'qishui': track.ref.id},
    ),
    origin: const LyricsOrigin(name: '汽水音乐', id: 'qishui'),
  );

  @override
  Future<List<LyricsCandidate>> queryLyrics(LyricsQuery query) async {
    final key = query.recording?.identifiers['qishui'];
    if (query.kind == LyricsQueryKind.lookup && key != null) {
      final track = await _trackDetails(_id(key));
      return track == null ? [] : [_candidate(track)];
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
    return page.tracks.items.map(_candidate).toList();
  }

  @override
  Future<LyricsPayload?> fetchLyrics(String id) async {
    final entity = await _entity(id);
    final info = _map(_map(entity?['display_info'])['lyric_info']);
    final lyric = _map(info['lyric_entity']);
    final content = lyric['content'];
    if (content is! String) return null;
    final text = content.replaceAll('\u0000', '').trim();
    if (text.isEmpty) return null;
    // Folia's Qishui client receives both KRC and LRC. Musaic accepts YRC,
    // whose word positions are absolute instead of relative to the line.
    if (lyric['type'] == 'krc' || RegExp(r'\[\d+,\d+\]<\d+,').hasMatch(text)) {
      final header = RegExp(r'^\[(\d+),(\d+)\](.*)$');
      final word = RegExp(r'<(\d+),(\d+),-?\d+>');
      final output = <String>[];
      for (final row in text.split('\n')) {
        final line = header.firstMatch(row.trim());
        if (line == null) continue;
        final start = int.parse(line.group(1)!);
        final body = line.group(3)!;
        final converted = StringBuffer();
        var offset = 0;
        for (final tag in word.allMatches(body)) {
          converted.write(body.substring(offset, tag.start));
          final time = start + int.parse(tag.group(1)!);
          converted.write('($time,${tag.group(2)},0)');
          offset = tag.end;
        }
        converted.write(body.substring(offset));
        if (offset == 0)
          output.add(
            '[$start,${line.group(2)}]($start,${line.group(2)},0)$body',
          );
        if (offset != 0) output.add('[$start,${line.group(2)}]$converted');
      }
      return output.isEmpty
          ? null
          : LyricsPayload.raw('yrc', output.join('\n'));
    }
    return LyricsPayload.raw('lrc', text);
  }
}

String _id(String id) {
  if (!RegExp(r'^[0-9]{1,32}$').hasMatch(id))
    throw const FormatException('Invalid Qishui ID');
  return id;
}

Map _map(Object? value) => value is Map ? value : const {};
List _list(Object? value) => value is List ? value : const [];

String? _image(Object? raw) {
  if (raw is String) return raw.startsWith('https://') ? raw : null;
  final image = _map(raw);
  for (final base in _list(image['urls'])) {
    if (base is! String || !base.startsWith('https://')) continue;
    final uri = image['uri'];
    if (!base.endsWith('/') || uri == null) return base;
    final template = image['template_prefix'];
    return template == null ? '$base$uri' : '$base$uri~$template-image.webp';
  }
  return null;
}
