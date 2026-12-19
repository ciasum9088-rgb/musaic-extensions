import 'dart:convert';

import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const _source = 'ytm';
const _origin = 'https://music.youtube.com';
const _column = 'musicResponsiveListItemFlexColumnRenderer';
const _row = 'musicResponsiveListItemRenderer';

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

class YouTubeMusicExtension
    implements
        MusicSourceExtension,
        PagedSearchCapability,
        TracksCapability,
        ArtworkCapability,
        ArtistsCapability,
        AlbumsCapability,
        LyricsCapability {
  late ExtensionContext _context;
  Map? _featured;

  @override
  Future<void> initialize(ExtensionContext context) async {
    _context = context;
  }

  @override
  Future<void> dispose() async {
    _featured = null;
  }

  Future<Map> _home(String? token) async {
    if (token != null) throw const FormatException('Invalid home cursor');
    final cached = _featured;
    if (cached != null) return cached;
    final data = await _browse('FEmusic_home', null);
    // Shelf continuations are local to a carousel, not the whole home feed.
    final cards = _all(data, 'musicTwoRowItemRenderer');
    final rows = _all(data, _row);
    final result = {
      'cards': [
        for (final card in cards) {'musicTwoRowItemRenderer': card},
      ],
      'rows': [
        for (final row in rows) {_row: row},
      ],
    };
    if (cards.isNotEmpty || rows.isNotEmpty) _featured = result;
    return result;
  }

  Future<Map> _post(String endpoint, Map body, {bool mobile = false}) async {
    // The mobile browse envelope includes large framework updates outside contents.
    final fields = mobile ? '&fields=contents' : '';
    final response = await _context.request(
      'POST',
      '$_origin/youtubei/v1/$endpoint?prettyPrint=false$fields',
      headers: const {'content-type': 'application/json', 'origin': _origin},
      body: jsonEncode({
        ...body,
        'context': {
          'client': {
            'clientName': mobile ? 'ANDROID_MUSIC' : 'WEB_REMIX',
            'clientVersion': mobile ? '7.21.50' : '1.20250219.01.00',
            'hl': 'en',
          },
        },
      }),
    );
    if (response.status == 404) return {};
    if (response.status != 200) {
      throw StateError('YouTube Music returned HTTP ${response.status}');
    }
    final value = jsonDecode(response.body);
    if (value is! Map || value['error'] != null) {
      throw const FormatException('Invalid YouTube Music response');
    }
    return value;
  }

  @override
  Future<SearchResult> search(String query) =>
      searchPage(SearchPageRequest(query));

  @override
  Future<SearchResult> searchPage(SearchPageRequest request) async {
    final text = request.query.trim();
    if (text.isEmpty) return const SearchResult(Page<Track>([]));
    final video = _videoFromLink(text);
    if (video != null) {
      if (request.cursor != null)
        throw const FormatException('Invalid YouTube Music cursor');
      final track = await _exactTrack(video);
      return SearchResult(Page<Track>(track == null ? [] : [track]));
    }
    return SearchResult(
      await _page<Track>(
        'search/$text',
        request.limit,
        request.cursor,
        (token) => _search(text, token, 'Songs'),
        _tracks,
      ),
    );
  }

  @override
  Future<Page<ArtworkReference>> queryArtwork(CatalogQuery query) async {
    const empty = Page<ArtworkReference>([]);
    final item = query.item;
    if (item == null ||
        item.scope != ResourceScope.catalog ||
        item.sourceId != _source ||
        item.kind != MusicResourceKind.artwork ||
        query.artworkRendition != 'primary' ||
        query.artworkVersion == null)
      return empty;
    final parts = item.id.split(':');
    if (parts.length != 2 || parts.last.isEmpty) return empty;
    CatalogQuery exact(MusicResourceKind kind) => CatalogQuery(
      item: ResourceId(_source, kind, parts.last, scope: ResourceScope.catalog),
    );
    final List<MusicEntity> rows;
    if (parts.first == 'track') {
      rows = (await queryTracks(exact(MusicResourceKind.track))).items;
    } else if (parts.first == 'artist') {
      rows = (await queryArtists(exact(MusicResourceKind.artist))).items;
    } else if (parts.first == 'album') {
      rows = (await queryAlbums(exact(MusicResourceKind.album))).items;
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
      final track = await _exactTrack(_key(item, MusicResourceKind.track));
      return Page<Track>(track == null ? [] : [track]);
    }
    final parent = query.parent;
    if (parent == null) {
      if (query.text.trim().isEmpty)
        return _page<Track>(
          'home/tracks',
          query.limit,
          query.cursor,
          _home,
          _tracks,
        );
      return (await searchPage(
        SearchPageRequest(query.text, limit: query.limit, cursor: query.cursor),
      )).tracks;
    }
    if (parent.kind != MusicResourceKind.artist &&
        parent.kind != MusicResourceKind.album) {
      return const Page<Track>([]);
    }
    final id = _key(parent, parent.kind);
    return _page<Track>(
      'tracks/$id/${query.text}',
      query.limit,
      query.cursor,
      (token) async {
        final data = await _browse(id, token);
        if (parent.kind == MusicResourceKind.artist && token == null) {
          return _first(data, 'musicShelfRenderer');
        }
        return data;
      },
      (data) {
        final tracks = _tracks(data);
        return tracks
            .where((track) => _matches(track.title, query.text))
            .toList();
      },
    );
  }

  @override
  Future<Page<Artist>> queryArtists(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final id = _key(item, MusicResourceKind.artist);
      final data = await _browse(id, null);
      var header = _first(data, 'musicImmersiveHeaderRenderer');
      header ??= _first(data, 'musicVisualHeaderRenderer');
      header ??= _first(data, 'musicHeaderRenderer');
      final artist = _artist(id, _text(_get(header, 'title')), header);
      return Page<Artist>(artist == null ? [] : [artist]);
    }
    final text = query.text.trim();
    if (query.parent != null) return const Page<Artist>([]);
    if (text.isEmpty)
      return _page<Artist>(
        'home/artists',
        query.limit,
        query.cursor,
        _home,
        _artists,
      );
    return _page<Artist>(
      'artists/$text',
      query.limit,
      query.cursor,
      (token) => _search(text, token, 'Artists'),
      _artists,
    );
  }

  @override
  Future<Page<Album>> queryAlbums(CatalogQuery query) async {
    final item = query.item;
    if (item != null) {
      final id = _key(item, MusicResourceKind.album);
      final data = await _browse(id, null);
      var header = _first(data, 'musicResponsiveHeaderRenderer');
      header ??= _first(data, 'musicDetailHeaderRenderer');
      final album = _album(id, _text(_get(header, 'title')), header);
      return Page<Album>(album == null ? [] : [album]);
    }
    final parent = query.parent;
    if (parent != null && parent.kind != MusicResourceKind.artist) {
      return const Page<Album>([]);
    }
    final text = query.text.trim();
    if (parent == null && text.isEmpty)
      return _page<Album>(
        'home/albums',
        query.limit,
        query.cursor,
        _home,
        _albums,
      );
    final id = parent == null ? null : _key(parent, MusicResourceKind.artist);
    return _page<Album>(
      'albums/$id/$text',
      query.limit,
      query.cursor,
      (token) =>
          id == null ? _search(text, token, 'Albums') : _browse(id, token),
      (data) {
        final albums = _albums(data);
        if (id == null) return albums;
        return albums.where((album) => _matches(album.title, text)).toList();
      },
    );
  }

  Future<Map> _search(String query, String? token, String filter) async {
    if (token != null) return _post('search', {'continuation': token});
    final initial = await _post('search', {'query': query});
    for (final chip in _all(initial, 'chipCloudChipRenderer')) {
      final search = _get(_get(chip, 'navigationEndpoint'), 'searchEndpoint');
      final params = _string(_get(search, 'params'));
      if (_text(_get(chip, 'text')) == filter && params != null) {
        return _post('search', {'query': query, 'params': params});
      }
    }
    return initial;
  }

  Future<Map> _browse(String id, String? token) => token == null
      ? _post('browse', {'browseId': id})
      : _post('browse', {'continuation': token});

  Future<Page<T>> _page<T extends MusicEntity>(
    String key,
    int limit,
    String? cursor,
    Future<Object?> Function(String?) load,
    List<T> Function(Object?) decode,
  ) async {
    String? token;
    var skip = 0;
    if (cursor != null) {
      final state = jsonDecode(cursor);
      if (state is! List ||
          state.length != 4 ||
          state[0] != key ||
          state[1] != limit ||
          state[2] is! int ||
          (state[2] as int) < 0 ||
          (state[2] as int) > 10000 ||
          (state[3] != null && state[3] is! String)) {
        throw const FormatException('Invalid YouTube Music page cursor');
      }
      skip = state[2] as int;
      token = state[3] as String?;
    }
    final data = await load(token);
    final items = decode(data);
    final page = items.skip(skip).take(limit).toList();
    var nextOffset = skip + page.length;
    var nextToken = token;
    if (nextOffset >= items.length) {
      nextOffset = 0;
      nextToken = _string(
        _get(_first(data, 'nextContinuationData'), 'continuation'),
      );
      nextToken ??= _string(_get(_first(data, 'continuationCommand'), 'token'));
      if (nextToken == null || nextToken == token) return Page<T>(page);
    }
    final next = jsonEncode([key, limit, nextOffset, nextToken]);
    return Page<T>(page, nextCursor: next.length <= 2048 ? next : null);
  }

  Future<Track?> _exactTrack(String id) async {
    final data = await _post('next', {'videoId': id});
    for (final row in _all(data, 'playlistPanelVideoRenderer')) {
      if (_get(row, 'videoId') != id) continue;
      final title = _text(_get(row, 'title'));
      if (title == null) return null;
      final byline = _get(row, 'longBylineText');
      return _track(
        id,
        title,
        _credit(byline),
        null,
        row,
        _seconds(_text(_get(row, 'lengthText'))),
      );
    }
    return null;
  }

  @override
  Future<LyricsSupport> lyricsSupport() async =>
      const LyricsSupport(lookup: true, search: true);

  @override
  Future<List<LyricsCandidate>> queryLyrics(LyricsQuery query) async {
    final recording = query.recording;
    final key = recording?.identifiers[_source];
    if (query.kind == LyricsQueryKind.lookup && key != null) {
      if (!_validId(key, MusicResourceKind.track)) return [];
      return [LyricsCandidate(key, recording!, origin: _lyricsOrigin)];
    }
    var text = query.text?.trim() ?? '';
    if (text.isEmpty) {
      text = '${recording?.title ?? ''} ${recording?.artist ?? ''}'.trim();
    }
    if (text.length > 256) {
      // Preserve whole Unicode characters at the host's UTF-16 length limit.
      var end = 256;
      final last = text.codeUnitAt(end - 1);
      if (last >= 0xD800 && last <= 0xDBFF) end--;
      text = text.substring(0, end);
    }
    if (text.isEmpty) return [];
    final result = await searchPage(
      SearchPageRequest(text, limit: query.limit),
    );
    return result.tracks.items.map(_candidate).toList();
  }

  @override
  Future<LyricsPayload?> fetchLyrics(String id) async {
    if (!_validId(id, MusicResourceKind.track)) return null;
    final watch = await _post('next', {'videoId': id});
    for (final tab in _all(watch, 'tabRenderer')) {
      final endpoint = _get(_get(tab, 'endpoint'), 'browseEndpoint');
      if (_type(endpoint) != 'MUSIC_PAGE_TYPE_TRACK_LYRICS') continue;
      final browseId = _string(_get(endpoint, 'browseId'));
      if (browseId == null || !RegExp(r'^MPLY[\w-]{2,124}$').hasMatch(browseId))
        continue;
      final mobile = await _post('browse', {
        'browseId': browseId,
      }, mobile: true);
      final model = _first(mobile, 'timedLyricsModel');
      final timed = <Map<String, Object?>>[];
      for (final row in _list(
        _get(_get(model, 'lyricsData'), 'timedLyricsData'),
      )) {
        final line = _string(_get(row, 'lyricLine'));
        final range = _get(row, 'cueRange');
        final start = int.tryParse('${_get(range, 'startTimeMilliseconds')}');
        final end = int.tryParse('${_get(range, 'endTimeMilliseconds')}');
        if (line == null || start == null || start < 0) continue;
        timed.add({
          'text': line,
          'startUs': start * 1000,
          if (end != null && end >= start) 'endUs': end * 1000,
        });
      }
      if (timed.isNotEmpty) return _lyrics(id, timed);
      final desktop = await _post('browse', {'browseId': browseId});
      final shelf = _first(desktop, 'musicDescriptionShelfRenderer');
      final words = _text(_get(shelf, 'description'));
      if (words != null) {
        final lines = <Map<String, Object?>>[];
        for (final text in const LineSplitter().convert(words)) {
          if (text.trim().isNotEmpty) lines.add({'text': text});
        }
        if (lines.isNotEmpty) return _lyrics(id, lines);
      }
    }
    return null;
  }
}

const _lyricsOrigin = LyricsOrigin(id: _source, name: 'YouTube Music');

LyricsPayload _lyrics(String id, List<Map<String, Object?>> lines) =>
    LyricsPayload.canonical(
      LyricsDocument.fromWire({
        'version': 1,
        'origin': _lyricsOrigin.toWire(),
        'recording': {
          'identifiers': {_source: id},
        },
        'lines': lines,
      }),
    );

LyricsCandidate _candidate(Track track) => LyricsCandidate(
  track.ref.id,
  LyricsRecording(
    title: track.title,
    artist: track.extra['artist'] as String?,
    identifiers: {_source: track.ref.id},
  ),
  origin: _lyricsOrigin,
);

ResourceId _ref(MusicResourceKind kind, String id) =>
    ResourceId(_source, kind, id, scope: ResourceScope.catalog);

String _key(ResourceId ref, MusicResourceKind kind) {
  if (ref.sourceId != _source ||
      ref.kind != kind ||
      ref.scope == ResourceScope.account ||
      !_validId(ref.id, kind)) {
    throw const FormatException('Invalid YouTube Music resource');
  }
  return ref.id;
}

// Only the public video ID enters the signed next request. Do not send
// playlist, tracking, or timestamp parameters to the catalog search.
String? _videoFromLink(String text) {
  final uri = Uri.tryParse(text);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty)
    return null;
  String? id;
  if (uri.host == 'youtu.be' && uri.pathSegments.length == 1) {
    id = uri.pathSegments.single;
  } else if (const [
        'music.youtube.com',
        'www.youtube.com',
        'youtube.com',
      ].contains(uri.host) &&
      uri.path == '/watch') {
    id = uri.queryParameters['v'];
  }
  return id != null && _validId(id, MusicResourceKind.track) ? id : null;
}

bool _validId(String id, MusicResourceKind kind) {
  if (kind == MusicResourceKind.track)
    return RegExp(r'^[\w-]{11}$').hasMatch(id);
  final prefix = kind == MusicResourceKind.artist ? 'UC' : 'MPRE';
  return id.startsWith(prefix) && RegExp(r'^[\w-]{3,128}$').hasMatch(id);
}

Track _track(
  String id,
  String title,
  String? artist,
  String? album,
  Object? row,
  int? seconds,
) {
  final ref = _ref(MusicResourceKind.track, id);
  return Track(
    ref,
    title,
    album: album == null ? null : _ref(MusicResourceKind.album, album),
    extra: {
      'artist': artist,
      'artwork': _cover(ref, _artwork(row)),
      if (seconds != null) 'durationMs': seconds * 1000,
    },
  );
}

List<Track> _tracks(Object? data) {
  final rows = <String, Track>{};
  for (final row in _all(data, _row)) {
    final id =
        _string(_get(_get(row, 'playlistItemData'), 'videoId')) ??
        _string(_get(_first(_get(row, 'overlay'), 'watchEndpoint'), 'videoId'));
    final title = _text(_columnText(row, 0));
    if (id == null || title == null || !_validId(id, MusicResourceKind.track))
      continue;
    final byline = _columnText(row, 1);
    String? album;
    for (final endpoint in _all(byline, 'browseEndpoint')) {
      final key = _string(_get(endpoint, 'browseId'));
      if (key != null && _validId(key, MusicResourceKind.album)) album = key;
    }
    int? duration;
    for (final run in _list(_get(byline, 'runs'))) {
      duration ??= _seconds(_string(_get(run, 'text')));
    }
    final fixed = _first(row, 'musicResponsiveListItemFixedColumnRenderer');
    rows[id] = _track(
      id,
      title,
      _credit(byline),
      album,
      row,
      _seconds(_text(_get(fixed, 'text'))) ?? duration,
    );
  }
  for (final card in _all(data, 'musicTwoRowItemRenderer')) {
    final watch = _get(_get(card, 'navigationEndpoint'), 'watchEndpoint');
    final id = _string(_get(watch, 'videoId'));
    final title = _text(_get(card, 'title'));
    if (id == null ||
        title == null ||
        !_validId(id, MusicResourceKind.track) ||
        rows.containsKey(id))
      continue;
    final byline = _get(card, 'subtitle');
    rows[id] = _track(id, title, _credit(byline), null, card, null);
  }
  return rows.values.toList();
}

List<Artist> _artists(Object? data) {
  final rows = <String, Artist>{};
  for (final shelf in _all(data, 'musicShelfRenderer')) {
    if (_text(_get(shelf, 'title')) != 'Artists') continue;
    for (final row in _all(shelf, _row)) {
      final artist = _artistRow(row, allowChannel: true);
      if (artist != null) rows[artist.ref.id] = artist;
    }
  }
  final cards = _all(data, 'musicTwoRowItemRenderer');
  cards.addAll(_all(data, _row));
  for (final row in cards) {
    final artist = _artistRow(row);
    if (artist != null) rows[artist.ref.id] = artist;
  }
  return rows.values.toList();
}

Artist? _artistRow(Object? row, {bool allowChannel = false}) {
  final endpoint = _get(_get(row, 'navigationEndpoint'), 'browseEndpoint');
  final kind = _type(endpoint);
  if (kind != 'MUSIC_PAGE_TYPE_ARTIST' &&
      !(allowChannel && kind == 'MUSIC_PAGE_TYPE_USER_CHANNEL'))
    return null;
  final id = _string(_get(endpoint, 'browseId'));
  return id == null
      ? null
      : _artist(
          id,
          _text(_get(row, 'title')) ?? _text(_columnText(row, 0)),
          row,
        );
}

Artist? _artist(String id, String? title, Object? row) {
  if (title == null || !_validId(id, MusicResourceKind.artist)) return null;
  final ref = _ref(MusicResourceKind.artist, id);
  return Artist(ref, title, extra: {'artwork': _cover(ref, _artwork(row))});
}

List<Album> _albums(Object? data) {
  final rows = <String, Album>{};
  final cards = _all(data, 'musicTwoRowItemRenderer');
  cards.addAll(_all(data, _row));
  for (final row in cards) {
    final endpoint = _get(_get(row, 'navigationEndpoint'), 'browseEndpoint');
    final id = _string(_get(endpoint, 'browseId'));
    if (id == null) continue;
    final title = _text(_get(row, 'title')) ?? _text(_columnText(row, 0));
    final album = _album(id, title, row);
    if (album != null) rows[id] = album;
  }
  return rows.values.toList();
}

Album? _album(String id, String? title, Object? row) {
  if (title == null || !_validId(id, MusicResourceKind.album)) return null;
  final ref = _ref(MusicResourceKind.album, id);
  return Album(
    ref,
    title,
    extra: {
      'artwork': _cover(ref, _artwork(row)),
      'artist': _credit(_get(row, 'subtitle') ?? _columnText(row, 1)),
    },
  );
}

Object? _columnText(Object? row, int index) {
  final columns = _list(_get(row, 'flexColumns'));
  if (index >= columns.length) return null;
  return _get(_get(columns[index], _column), 'text');
}

String? _credit(Object? node) {
  final artists = <String>[];
  for (final run in _list(_get(node, 'runs'))) {
    final endpoint = _get(_get(run, 'navigationEndpoint'), 'browseEndpoint');
    final kind = _type(endpoint);
    final name = _string(_get(run, 'text'));
    if (name != null &&
        (kind == 'MUSIC_PAGE_TYPE_ARTIST' ||
            kind == 'MUSIC_PAGE_TYPE_USER_CHANNEL'))
      artists.add(name);
  }
  return artists.isEmpty ? null : artists.join(' / ');
}

String? _type(Object? endpoint) => _string(
  _get(
    _get(
      _get(endpoint, 'browseEndpointContextSupportedConfigs'),
      'browseEndpointContextMusicConfig',
    ),
    'pageType',
  ),
);

String? _artwork(Object? row) {
  final thumbnails = _all(row, 'thumbnails');
  for (final list in thumbnails) {
    for (final thumbnail in _list(list).reversed) {
      final url = _string(_get(thumbnail, 'url'));
      if (url != null && url.startsWith('https://')) return url;
    }
  }
  return null;
}

int? _seconds(String? text) {
  if (text == null || !RegExp(r'^\d{1,3}(:\d{2}){1,2}$').hasMatch(text))
    return null;
  var seconds = 0;
  for (final part in text.split(':')) {
    seconds = seconds * 60 + int.parse(part);
  }
  return seconds;
}

bool _matches(String title, String text) =>
    title.toLowerCase().contains(text.trim().toLowerCase());

Object? _get(Object? value, String key) => value is Map ? value[key] : null;
List _list(Object? value) => value is List ? value : const [];
String? _string(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

String? _text(Object? value) {
  final simple = _string(_get(value, 'simpleText'));
  if (simple != null) return simple;
  final parts = <String>[];
  for (final run in _list(_get(value, 'runs'))) {
    final text = _get(run, 'text');
    if (text is String) parts.add(text);
  }
  return _string(parts.join());
}

Object? _first(Object? data, String key) {
  final values = _all(data, key);
  return values.isEmpty ? null : values.first;
}

List<Object?> _all(Object? data, String key) {
  final found = <Object?>[];
  _collect(data, key, found);
  return found;
}

void _collect(Object? data, String key, List<Object?> found) {
  if (data is Map) {
    for (final entry in data.entries) {
      if (entry.key == key) {
        found.add(entry.value);
      } else {
        _collect(entry.value, key, found);
      }
    }
  } else if (data is List) {
    for (final item in data) {
      _collect(item, key, found);
    }
  }
}
