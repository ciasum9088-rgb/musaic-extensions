import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:musaic_sdk/musaic_sdk.dart';
import 'package:musaic_sdk/provider_support.dart';

export 'package:musaic_sdk/musaic_sdk.dart';

part 'src/oauth.dart';

final class YouTubeMusicSdk extends MusicProvider {
  YouTubeMusicSdk(MusicSdk sdk, {this.oauth})
    : super(sdk, id: 'ytm', displayName: 'YouTube Music');

  final YouTubeOAuthConfig? oauth;
  _YouTubeLogin? _login;
  _YouTubeToken? _token;
  Future<_YouTubeToken>? _refresh;

  Future<Object?> _tube(
    String endpoint,
    JsonObject body, {
    bool mobile = false,
  }) => sdk.postJson(
    Uri.https('music.youtube.com', '/youtubei/v1/$endpoint', {
      'prettyPrint': 'false',
    }),
    {
      ...body,
      'context': {
        'client': {
          'clientName': mobile ? 'ANDROID_MUSIC' : 'WEB_REMIX',
          'clientVersion': mobile ? '7.21.50' : '1.20250219.01.00',
          if (!mobile) ...{'hl': 'zh-CN', 'gl': 'US'},
        },
      },
    },
    headers: {'origin': 'https://music.youtube.com'},
  );

  @override
  Future<ProviderCapabilities> capabilities() async =>
      const ProviderCapabilities(
        artistSearch: true,
        artists: true,
        albums: true,
      );

  @override
  Future<Page<Track>> search(String query, {int limit = 20, int offset = 0}) =>
      _search(
        query,
        limit,
        offset,
        'EgWKAQIIAQ%3D%3D',
        _track,
        (track) => track.id,
      );

  @override
  Future<Page<Artist>> searchArtists(
    String query, {
    int limit = 20,
    int offset = 0,
  }) => _search(
    query,
    limit,
    offset,
    'EgWKAQIgAQ%3D%3D',
    _searchArtist,
    (artist) => artist.id,
  );

  Future<Page<T>> _search<T>(
    String query,
    int limit,
    int offset,
    String filter,
    T? Function(Object?) parse,
    String Function(T) key,
  ) async {
    final keyword = String.fromCharCodes(query.trim().runes.take(200));
    final size = limit.clamp(1, 100);
    RangeError.checkNotNegative(offset, 'offset');
    if (keyword.isEmpty) return Page(items: [], nextOffset: offset, total: 0);
    var page = await _tube('search', {'query': keyword, 'params': filter});
    final items = <String, T>{};
    final seen = <String>{};
    for (var index = 0; index < 100; index++) {
      for (final row in _values(page, 'musicResponsiveListItemRenderer')) {
        final item = parse(row);
        if (item != null) items[key(item)] = item;
      }
      final next = _continuation(page);
      if (next == null || items.length >= offset + size) {
        return _slice(
          items.values.toList(),
          size,
          offset,
          complete: next == null,
        );
      }
      if (!seen.add(next)) break;
      page = await _tube('search', {'continuation': next});
    }
    throw const MusicSdkException(
      'response',
      'YouTube Music search pagination did not advance',
    );
  }

  @override
  Future<Lyrics?> lyrics(String songId) async {
    if (!_videoId.hasMatch(songId)) {
      throw const MusicSdkException(
        'invalidArgument',
        'Invalid YouTube video ID',
      );
    }
    final watch = await _tube('next', {'videoId': songId});
    final tabs = arr(
      at(
        watch,
        '/contents/singleColumnMusicWatchNextResultsRenderer/tabbedRenderer/watchNextTabbedResultsRenderer/tabs',
      ),
    );
    String? lyricsId;
    for (final tab in tabs) {
      final endpoint = at(tab, '/tabRenderer/endpoint/browseEndpoint');
      if (_pageType(endpoint) == 'MUSIC_PAGE_TYPE_TRACK_LYRICS') {
        lyricsId = str(obj(endpoint)['browseId']);
        break;
      }
    }
    if (lyricsId == null) return null;
    final page = await _tube('browse', {'browseId': lyricsId}, mobile: true);
    final model = _first(page, 'timedLyricsModel');
    final entries = arr(at(model, '/lyricsData/timedLyricsData'));
    final lines = <({int start, int? end, String text})>[];
    for (final entry in entries) {
      final line = str(obj(entry)['lyricLine'])
          ?.trim()
          .replaceAll(RegExp(r'\s+'), ' ');
      final start = integer(at(entry, '/cueRange/startTimeMilliseconds'));
      if (line == null ||
          start == null ||
          !RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(line))
        continue;
      lines.add((
        start: start,
        end: integer(at(entry, '/cueRange/endTimeMilliseconds')),
        text: line,
      ));
    }
    if (lines.isEmpty) return null;
    return Lyrics(
      lines: [
        for (final (index, line) in lines.indexed)
          LyricLine(
            text: line.text,
            start: line.start / 1000,
            end:
                (line.end ??
                    (index + 1 < lines.length
                        ? lines[index + 1].start
                        : line.start + 4000)) /
                1000,
          ),
      ],
    );
  }

  @override
  Future<Artist> artist(String artistId) async {
    final page = await _browse(artistId, prefix: 'UC');
    final header =
        _first(page, 'musicImmersiveHeaderRenderer') ??
        _first(page, 'musicVisualHeaderRenderer');
    final name = _runs(obj(header)['title']);
    if (name == null)
      throw const MusicSdkException(
        'unavailable',
        'YouTube Music artist was not found',
      );
    return Artist(
      provider: id,
      id: artistId,
      name: name,
      pictureUrl:
          _thumbnail(obj(header)['thumbnail']) ??
          _thumbnail(obj(header)['foregroundThumbnail']),
      description: _runs(obj(header)['description']),
    );
  }

  @override
  Future<Page<Track>> artistTracks(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) async {
    final page = await _browse(artistId, prefix: 'UC');
    final shelf = _first(page, 'musicShelfRenderer');
    return _slice(await _readBrowse(shelf, _tracks), limit, offset);
  }

  @override
  Future<Page<Collection>> artistAlbums(
    String artistId, {
    int limit = 20,
    int offset = 0,
  }) async {
    final page = await _browse(artistId, prefix: 'UC');
    final albums = <String, Collection>{};
    for (final shelf in _values(page, 'musicCarouselShelfRenderer')) {
      if (_albumCards(shelf).isEmpty) continue;
      Object? start = shelf;
      for (final endpoint in _values(obj(shelf)['header'], 'browseEndpoint')) {
        final browseId = str(obj(endpoint)['browseId']);
        if (browseId != null && browseId.startsWith('MPAD')) {
          start = await _tube('browse', obj(endpoint));
          break;
        }
      }
      for (final album in await _readBrowse(start, _albumCards)) {
        albums[album.id] = album;
      }
    }
    return _slice(albums.values.toList(), limit, offset);
  }

  @override
  Future<Collection> album(String albumId) async =>
      _albumFrom(await _browse(albumId, prefix: 'MPRE'), albumId);

  Collection _albumFrom(Object? page, String albumId) {
    final header = _albumHeader(page);
    final name = _runs(obj(header)['title']);
    if (name == null)
      throw const MusicSdkException(
        'unavailable',
        'YouTube Music album was not found',
      );
    final artists = _credits(header);
    return Collection(
      provider: id,
      id: albumId,
      kind: CollectionKind.album,
      name: name,
      coverUrl: _thumbnail(obj(header)['thumbnail']),
      creator: artists.isEmpty
          ? null
          : artists.map((credit) => credit.name).join(' / '),
      description: _runs(obj(header)['description']),
    );
  }

  @override
  Future<CollectionDetail> collectionDetail(Collection collection) async {
    if (collection.provider != id)
      throw const MusicSdkException(
        'invalidArgument',
        'Collection belongs to another provider',
      );
    if (collection.kind == CollectionKind.album) {
      final page = await _browse(collection.id, prefix: 'MPRE');
      final header = _albumHeader(page);
      final album = _albumFrom(page, collection.id);
      final credits = _credits(header);
      final year = int.tryParse(
        RegExp(r'\b\d{4}\b')
                .firstMatch(_runs(obj(header)['subtitle']) ?? '')
                ?.group(0) ??
            '',
      );
      final shelf = _first(page, 'musicShelfRenderer') ?? page;
      final tracks = await _readBrowse(
        shelf,
        (node) => _tracks(node, album: album, artists: credits),
      );
      return CollectionDetail(
        tracks: tracks,
        artists: credits,
        publishedAt: year == null ? null : DateTime.utc(year),
      );
    }
    if (collection.kind != CollectionKind.playlist)
      return unsupported('this collection');
    final rawId = collection.id;
    if (!_entityId.hasMatch(rawId))
      throw const MusicSdkException(
        'invalidArgument',
        'Invalid YouTube playlist ID',
      );
    if (collection.owned && _token != null) return _authorizedPlaylist(rawId);
    final page = await _browse(rawId.startsWith('VL') ? rawId : 'VL$rawId');
    final tracks = await _readBrowse(page, _tracks);
    return CollectionDetail(
      tracks: {for (final track in tracks) track.id: track}.values
          .toList(growable: false),
    );
  }

  @override
  Uri sizedCover(Uri url, int size) {
    if (url.scheme != 'https' ||
        ![
          'googleusercontent.com',
          'ggpht.com',
        ].any((host) => url.host == host || url.host.endsWith('.$host')))
      return url;
    final pixels = size.clamp(1, 4096);
    return url.replace(
      path: '${url.path.split('=').first}=w$pixels-h$pixels-l90-rj',
    );
  }

  static final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static final _entityId = RegExp(r'^[A-Za-z0-9_-]{2,128}$');

  Future<Object?> _browse(String browseId, {String? prefix}) {
    if (!_entityId.hasMatch(browseId) ||
        (prefix != null && !browseId.startsWith(prefix))) {
      throw const MusicSdkException(
        'invalidArgument',
        'Invalid YouTube Music browse ID',
      );
    }
    return _tube('browse', {'browseId': browseId});
  }

  Future<List<T>> _readBrowse<T>(
    Object? page,
    List<T> Function(Object?) read,
  ) async {
    final items = <T>[];
    final tokens = <String>{};
    for (var index = 0; index < 100; index++) {
      items.addAll(read(page));
      final next = _continuation(page);
      if (next == null) return items;
      if (!tokens.add(next)) break;
      page = await _tube('browse', {'continuation': next});
    }
    throw const MusicSdkException(
      'response',
      'YouTube Music browse pagination did not advance',
    );
  }

  Artist? _searchArtist(Object? row) {
    final artistId = str(
      at(row, '/navigationEndpoint/browseEndpoint/browseId'),
    );
    final name = _runs(
      at(row, '/flexColumns/0/musicResponsiveListItemFlexColumnRenderer/text'),
    );
    if (artistId == null || !artistId.startsWith('UC') || name == null)
      return null;
    return Artist(
      provider: id,
      id: artistId,
      name: name,
      pictureUrl: _thumbnail(obj(row)['thumbnail']),
    );
  }

  List<Collection> _albumCards(Object? source) => [
    for (final row in _values(source, 'musicTwoRowItemRenderer'))
      if ((
            str(at(row, '/navigationEndpoint/browseEndpoint/browseId')),
            _runs(obj(row)['title']),
          )
          case (final String albumId, final String name)
          when albumId.startsWith('MPRE'))
        Collection(
          provider: id,
          id: albumId,
          kind: CollectionKind.album,
          name: name,
          coverUrl: _thumbnail(obj(row)['thumbnailRenderer']),
        ),
  ];

  List<Track> _tracks(
    Object? source, {
    Collection? album,
    List<ArtistCredit> artists = const [],
  }) => [
    for (final row in _values(source, 'musicResponsiveListItemRenderer'))
      if (_track(row, album: album, artists: artists) case final Track track)
        track,
  ];

  Track? _track(
    Object? row, {
    Collection? album,
    List<ArtistCredit> artists = const [],
  }) {
    final videoId =
        str(at(row, '/playlistItemData/videoId')) ??
        str(
          at(
            row,
            '/overlay/musicItemThumbnailOverlayRenderer/content/musicPlayButtonRenderer/playNavigationEndpoint/watchEndpoint/videoId',
          ),
        );
    if (videoId == null || !_videoId.hasMatch(videoId)) return null;
    final columns = arr(obj(row)['flexColumns']);
    final title = _runs(
      at(row, '/flexColumns/0/musicResponsiveListItemFlexColumnRenderer/text'),
    );
    if (title == null) return null;
    var albumName = album?.name;
    var albumId = album?.id;
    double? duration;
    final names = <String>[];
    for (final column in columns.skip(1)) {
      for (final run in arr(
        at(column, '/musicResponsiveListItemFlexColumnRenderer/text/runs'),
      )) {
        final value = str(obj(run)['text']);
        if (value == null) continue;
        final endpoint = at(run, '/navigationEndpoint/browseEndpoint');
        switch (_pageType(endpoint)) {
          case 'MUSIC_PAGE_TYPE_ARTIST' || 'MUSIC_PAGE_TYPE_USER_CHANNEL':
            names.add(value);
          case 'MUSIC_PAGE_TYPE_ALBUM':
            albumName = value;
            albumId ??= str(obj(endpoint)['browseId']);
          default:
            duration ??= _seconds(value);
        }
      }
    }
    final fixed = _runs(
      at(
        row,
        '/fixedColumns/0/musicResponsiveListItemFixedColumnRenderer/text',
      ),
    );
    duration = (fixed == null ? null : _seconds(fixed)) ?? duration;
    final credits = _credits(row);
    return Track.create(
      provider: id,
      id: videoId,
      title: title,
      artist: names.isNotEmpty
          ? names.join(' / ')
          : artists.isEmpty
          ? null
          : artists.map((credit) => credit.name).join(' / '),
      album: albumName,
      albumId: albumId,
      coverUrl: _thumbnail(obj(row)['thumbnail']) ?? album?.coverUrl,
      durationSeconds: duration ?? 0,
      artists: credits.isEmpty ? artists : credits,
    );
  }

  @override
  Future<List<LoginMethod>> loginMethods() async => const [
    LoginMethod(id: 'oauth', labelKey: 'Google OAuth'),
  ];

  @override
  Future<LoginChallenge> beginLogin({String method = ''}) =>
      _beginYouTubeLogin(this, method);

  /// Delivers the OAuth redirect to the SDK for apps that handle the URI themselves.
  @override
  Future<LoginResult> completeLogin(String key, Uri callback) =>
      _completeYouTubeLogin(this, key, callback);

  @override
  Future<LoginResult> checkLogin(String key) async =>
      _checkYouTubeLogin(this, key);

  @override
  Future<void> cancelLogin() => _cancelYouTubeLogin(this);

  /// Imports a user-authorized token from Google Sign-In in a Flutter app.
  void setAccessToken(String accessToken, {DateTime? expiresAt}) {
    if (accessToken.isEmpty)
      throw ArgumentError.value(
        accessToken,
        'accessToken',
        'Token is required',
      );
    _token = _YouTubeToken(accessToken, null, expiresAt);
  }

  @override
  JsonObject? exportSession() => _token?.toJson();

  @override
  void importSession(JsonObject session) =>
      _token = _YouTubeToken.fromJson(session);

  @override
  Future<void> logout() async {
    _token = null;
    await cancelLogin();
    await forgetSession();
  }

  @override
  Future<Account?> account() async {
    if (_token == null) return null;
    final response = await _authorized(this, 'channels', {
      'part': 'snippet',
      'mine': 'true',
      'maxResults': '1',
    });
    final channel = arr(obj(response)['items']).firstOrNull;
    final channelId = str(obj(channel)['id']);
    if (channelId == null) return null;
    return Account(
      id: channelId,
      nickname: str(at(channel, '/snippet/title')) ?? 'YouTube',
      avatarUrl: str(at(channel, '/snippet/thumbnails/default/url')),
    );
  }

  @override
  Future<List<Collection>> userPlaylists(String userId) async => [
    for (final row in await _authorizedPages(this, 'playlists', {
      'part': 'snippet,contentDetails',
      'mine': 'true',
    }))
      if (str(obj(row)['id']) case final String playlistId)
        Collection(
          provider: id,
          id: playlistId,
          kind: CollectionKind.playlist,
          name: str(at(row, '/snippet/title')) ?? '',
          description: str(at(row, '/snippet/description')),
          coverUrl:
              str(at(row, '/snippet/thumbnails/high/url')) ??
              str(at(row, '/snippet/thumbnails/default/url')),
          trackCount: integer(at(row, '/contentDetails/itemCount')),
          owned: true,
        ),
  ];

  Future<CollectionDetail> _authorizedPlaylist(String playlistId) async =>
      CollectionDetail(
        tracks: [
          for (final row in await _authorizedPages(this, 'playlistItems', {
            'part': 'snippet,contentDetails',
            'playlistId': playlistId,
          }))
            if (str(at(row, '/contentDetails/videoId'))
                case final String videoId)
              Track.create(
                provider: id,
                id: videoId,
                title: str(at(row, '/snippet/title')) ?? '',
                artist: str(at(row, '/snippet/videoOwnerChannelTitle')),
                coverUrl:
                    str(at(row, '/snippet/thumbnails/high/url')) ??
                    str(at(row, '/snippet/thumbnails/default/url')),
              ),
        ],
      );
}

Page<T> _slice<T>(
  List<T> items,
  int limit,
  int offset, {
  bool complete = true,
}) {
  RangeError.checkNotNegative(offset, 'offset');
  final start = min(items.length, offset);
  final end = min(items.length, start + limit.clamp(1, 100));
  return Page(
    items: items.sublist(start, end),
    nextOffset: max(offset, end),
    hasMore: !complete || end < items.length,
    total: complete ? items.length : null,
  );
}

Iterable<Object?> _values(Object? value, String name) sync* {
  if (value is JsonObject) {
    for (final entry in value.entries) {
      if (entry.key == name) {
        yield entry.value;
      } else {
        yield* _values(entry.value, name);
      }
    }
  } else if (value is List) {
    for (final row in value) {
      yield* _values(row, name);
    }
  }
}

Object? _first(Object? value, String key) => _values(value, key).firstOrNull;

String? _runs(Object? node) =>
    str(obj(node)['simpleText']) ??
    str(
      arr(obj(node)['runs'])
          .map((entry) => str(obj(entry)['text']) ?? '')
          .join(),
    );

String? _pageType(Object? endpoint) => str(
  at(
    endpoint,
    '/browseEndpointContextSupportedConfigs/browseEndpointContextMusicConfig/pageType',
  ),
);

String? _continuation(Object? page) =>
    str(obj(_first(page, 'continuationCommand'))['token']) ??
    str(obj(_first(page, 'nextContinuationData'))['continuation']);

Object? _albumHeader(Object? page) =>
    _first(page, 'musicResponsiveHeaderRenderer') ??
    _first(page, 'musicDetailHeaderRenderer');

String? _thumbnail(Object? node) {
  String? url;
  var width = -1;
  for (final thumbnail in _values(node, 'thumbnails').expand(arr)) {
    final pixels = integer(obj(thumbnail)['width']) ?? 0;
    final candidate = str(obj(thumbnail)['url']);
    if (candidate != null && pixels > width) {
      url = candidate;
      width = pixels;
    }
  }
  return url;
}

List<ArtistCredit> _credits(Object? node) => {
  for (final run in _values(node, 'runs').expand(arr))
    if ((
          str(at(run, '/navigationEndpoint/browseEndpoint/browseId')),
          str(obj(run)['text']),
        )
        case (final String artistId, final String name)
        when artistId.startsWith('UC'))
      artistId: ArtistCredit(id: artistId, name: name),
}.values.toList(growable: false);

double? _seconds(String clock) {
  final parts = clock.split(':');
  if (parts.length < 2 || parts.length > 3) return null;
  var seconds = 0.0;
  for (final part in parts) {
    final number = int.tryParse(part);
    if (number == null || number < 0) return null;
    seconds = seconds * 60 + number;
  }
  return seconds;
}
