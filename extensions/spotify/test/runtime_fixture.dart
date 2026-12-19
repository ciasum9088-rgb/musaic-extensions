import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:musaic_extension_compiler/musaic_extension_compiler.dart';
import 'package:musaic_extension_runtime/musaic_extension_runtime.dart';
import 'package:musaic_extension_runtime_flutter_eval/musaic_extension_runtime_flutter_eval.dart';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const _trackId = '0VjIjW4GlUZAMYd2vXMi3b';
const _secondId = '4cOdK2wGLETKBW3PvgPWqT';
const _albumId = '4yP0hdKOZPNshxUOjY0cZj';
const _artistId = '1Xyo4u8uXC1ZmMpatF05PJ';
const _playlistId = '37i9dQZF1DXcBWIGoYBM5M';
const _apiOrigin = 'https://api.spotify.com';
const _artworkUrl = 'https://i.scdn.co/image/sample';
const _keyword = '测试 + & Music';

const _artist = {
  'id': _artistId,
  'name': 'Sample Artist',
  'images': [
    {'url': _artworkUrl},
  ],
};
const _album = {
  'id': _albumId,
  'name': 'Sample Album',
  'artists': [_artist],
  'images': [
    {'url': _artworkUrl},
  ],
};
const _track = {
  'id': _trackId,
  'name': 'Sample Song',
  'type': 'track',
  'artists': [_artist],
  'album': _album,
  'duration_ms': 123000,
};
const _playlist = {
  'id': _playlistId,
  'name': 'Private Playlist',
  'images': [
    {'url': _artworkUrl},
  ],
  'items': {'total': 2},
};

Future<ExtensionArtifact> _oauthArtifact() async {
  final source = Directory.fromUri(Platform.script.resolve('../source/'));
  final compiled = await analyzeExtension(source);
  final key = await Ed25519().newKeyPair();
  return compileSourcePackage(
    await ExtensionArtifact.verify(
      await signExtension(
        compiled.config,
        compiled.entrySource,
        key,
        iconBytes: compiled.iconBytes,
      ),
      await key.extractPublicKey(),
    ),
  );
}

Future<void> main(List<String> args) async {
  final artifact = args.isEmpty
      ? await _oauthArtifact()
      : await compileSourcePackage(
          await ExtensionArtifact.read(File(args.single)),
        );
  final tokenLogin = artifact.config.account is TokenAccountConfig;
  final service = _SpotifyFixture();
  final store = _SessionStore();
  final account = await ExtensionAccount.open(
    artifact.config.id,
    artifact.config.account!,
    store,
    service.browser,
    publisher: artifact.publisher!,
    transport: service.send,
  );
  var guestCalls = 0;
  final host = ExtensionHost(
    artifact,
    logger: (_, _) {},
    account: account,
    accountTransport: service.send,
    requestTransport: (method, uri, headers, body, recheck) async {
      recheck();
      guestCalls++;
      _expect(
        method == 'GET' && body == null && headers.isEmpty,
        'Anonymous metadata',
      );
      _expect(
        uri.origin == 'https://open.spotify.com' && uri.path == '/oembed',
        'Metadata origin',
      );
      _expect(
        uri.queryParameters['url'] ==
            'https://open.spotify.com/track/$_trackId',
        'Canonical link',
      );
      return NetworkReply(
        200,
        jsonEncode({'title': 'Public track', 'thumbnail_url': _artworkUrl}),
      );
    },
  );
  final runtime = FlutterEvalRuntime();
  try {
    await runtime.initialize();
    final instance = await runtime.load(artifact, host);
    const home = CatalogQuery();
    const publicAlbum = ResourceId(
      'spotify',
      MusicResourceKind.album,
      _albumId,
      scope: ResourceScope.catalog,
    );
    _expect(
      (await instance.queryTracks(
        const CatalogQuery(parent: publicAlbum),
      )).items.isEmpty,
      'Guest cannot load album tracks',
    );
    await _reject(
      () => instance.queryFavorites(MusicResourceKind.playlist, home),
    );
    _expect(
      (await instance.queryTracks(home)).items.isEmpty &&
          (await instance.queryAlbums(home)).items.isEmpty &&
          (await instance.queryArtists(home)).items.isEmpty &&
          (await instance.queryPlaylists(home)).items.isEmpty &&
          guestCalls == 0 &&
          service.protectedCalls == 0,
      'Guest should not request private data',
    );
    await _reject(() => instance.searchMusicPage(SearchPageRequest(_keyword)));
    final publicLink = SearchPageRequest(
      'https://open.spotify.com/intl-de/track/$_trackId?si=discard',
    );
    await _reject(() => instance.searchMusicPage(publicLink));
    host.network.grant(6);
    await _reject(
      () => instance.searchMusicPage(
        SearchPageRequest(
          'https://open.spotify.com.example.org/track/$_trackId',
        ),
      ),
    );
    _expect(guestCalls == 0, 'Invalid or unapproved link contacted Spotify');
    final guest = (await instance.searchMusicPage(
      publicLink,
    )).tracks.items.single;
    final guestCover = ArtworkReference.fromWire(
      'spotify',
      guest.extra['artwork'],
    );
    _expect(
      guest.title == 'Public track' &&
          guestCover.url == _artworkUrl &&
          guestCover.version == 'sample' &&
          guestCover.rendition == 'primary' &&
          guestCover.ref.scope == ResourceScope.catalog &&
          guestCover.ref.id == 'track:$_trackId' &&
          guest.ref.scope == ResourceScope.catalog,
      'Guest track',
    );
    final links = await instance.queryArtwork(CatalogQuery(parent: guest.ref));
    _expect(
      links.items.single.url == _artworkUrl && guestCalls == 2,
      'Guest thumbnail',
    );
    final renewed = await instance.queryArtwork(
      CatalogQuery(
        item: guestCover.ref,
        artworkVersion: guestCover.version,
        artworkRendition: guestCover.rendition,
        limit: 1,
      ),
    );
    _expect(renewed.items.single.version == guestCover.version, 'Renew cover');
    final stale = await instance.queryArtwork(
      CatalogQuery(
        item: guestCover.ref,
        artworkVersion: 'old',
        artworkRendition: guestCover.rendition,
      ),
    );
    _expect(stale.items.isEmpty, 'Reject changed artwork');
    host.network.revoke(6);
    if (tokenLogin) {
      await account.signInWithToken('new-access');
      _expect(
        service.authorization == null,
        'Token login does not open a browser',
      );
    } else {
      await account.signIn();
      final authorization = service.authorization!;
      _expect(
        authorization['client_id'] == artifact.config.account!.clientId,
        'Client ID',
      );
      _expect(
        authorization['scope']!.contains('user-library-modify'),
        'OAuth scopes',
      );
    }
    await _reject(instance.currentUser);
    _expect(service.protectedCalls == 0, 'Network request before user grant');
    host.network.grant(0);
    try {
      await instance.searchMusicPage(SearchPageRequest('rate-limit'));
      throw StateError('Expected a rate limit error');
    } on ExtensionRuntimeException catch (error) {
      _expect(
        error.toString().contains('Retry after 24 seconds'),
        'Signed Retry-After header',
      );
    }
    final profile = await instance.currentUser();
    _expect(
      profile.id == 'immutable-id' && profile.name == 'Listener',
      'Spotify profile',
    );
    _expect(profile.avatarUrl == _artworkUrl, 'Spotify avatar');
    _expect(service.refreshes == (tokenLogin ? 0 : 1), 'OAuth refresh count');
    await account.bindUser(profile.id, account.revision);

    final first = (await instance.searchMusicPage(
      SearchPageRequest(_keyword),
    )).tracks;
    _expect(first.items.single.title == 'Sample Song', 'Search results');
    final track = first.items.single.ref;
    _expect(first.items.single.extra['durationMs'] == 123000, 'Track metadata');
    _expect(
      first.items.single.extra['sourceUrl'] ==
          'https://open.spotify.com/track/$_trackId',
      'Attribution link',
    );
    final cursor = first.nextCursor!;
    final requests = service.protectedCalls;
    await _reject(
      () =>
          instance.searchMusicPage(SearchPageRequest('other', cursor: cursor)),
    );
    _expect(
      service.protectedCalls == requests,
      'Cursor is bound to the request',
    );
    final second = (await instance.searchMusicPage(
      SearchPageRequest(_keyword, cursor: cursor),
    )).tracks;
    _expect(
      second.items.single.ref.id == _secondId && second.nextCursor == null,
      'Search pagination',
    );
    final tail = (await instance.searchMusicPage(
      SearchPageRequest('tail'),
    )).tracks;
    final last = (await instance.searchMusicPage(
      SearchPageRequest('tail', cursor: tail.nextCursor),
    )).tracks;
    _expect(
      last.items.single.ref.id == _secondId && last.nextCursor == null,
      'Search window boundary',
    );
    await _reject(
      () => instance.searchMusicPage(SearchPageRequest('foreign-page')),
    );
    final exact = await instance.queryTracks(CatalogQuery(item: track));
    _expect(exact.items.single.ref.id == _trackId, 'Exact track');
    final absent = await instance.queryTracks(
      CatalogQuery(item: second.items.single.ref),
    );
    _expect(absent.items.isEmpty, 'Catalog 404 is an empty result');

    final artist = (await instance.queryArtists(
      const CatalogQuery(text: _keyword),
    )).items.single;
    final album = (await instance.queryAlbums(
      CatalogQuery(parent: artist.ref),
    )).items.single;
    final albumTracks = await instance.queryTracks(
      CatalogQuery(parent: album.ref),
    );
    _expect(
      albumTracks.items.single.album?.id == _albumId,
      'Simplified tracks retain parent album',
    );
    final playlist = (await instance.queryPlaylists(
      const CatalogQuery(),
    )).items.single;
    _expect(
      playlist.ref.scope == ResourceScope.account,
      'Playlist has account scope',
    );
    final playlistTracks = await instance.queryTracks(
      CatalogQuery(parent: playlist.ref),
    );
    _expect(
      playlistTracks.items.single.ref.id == _trackId,
      'Playlist excludes episodes',
    );
    final cover = (await instance.queryArtwork(
      CatalogQuery(parent: track),
    )).items.single;
    _expect(cover.url == _artworkUrl, 'Track cover');
    final exactCover = await instance.queryArtwork(
      CatalogQuery(item: cover.ref),
    );
    _expect(exactCover.items.single.url == cover.url, 'Exact artwork');

    final privateCover = await instance.queryArtwork(
      const CatalogQuery(
        item: ResourceId(
          'spotify',
          MusicResourceKind.artwork,
          'playlist:$_playlistId',
          scope: ResourceScope.catalog,
        ),
        artworkVersion: 'sample',
        artworkRendition: 'primary',
      ),
    );
    _expect(
      privateCover.items.isEmpty,
      'Keep personal playlist covers private',
    );

    final support = instance.config.capabilities.favoriteKinds;
    _expect(
      support.length == 3 &&
          support.every((kind) => kind.showOnCanvas && kind.canWrite),
      'Favorite kinds',
    );
    final lists = await instance.queryFavorites(
      MusicResourceKind.playlist,
      home,
    );
    _expect(
      lists.items.single.ref.id == _playlistId &&
          (lists.items.single as Playlist).extra['artwork'] == _artworkUrl,
      'Saved playlists',
    );
    _expect(await instance.isFavorite(playlist.ref), 'Saved playlist');
    await _reject(() => instance.setFavorite(playlist.ref, false));
    final saved = await instance.queryFavorites(
      MusicResourceKind.track,
      const CatalogQuery(),
    );
    _expect(
      saved.items.single.ref.scope == ResourceScope.catalog,
      'Favorite track keeps catalog scope',
    );
    _expect(await instance.isFavorite(track), 'Saved track');
    final favorites = await instance.queryFavorites(
      MusicResourceKind.album,
      const CatalogQuery(),
    );
    _expect(favorites.items.single.ref.id == _albumId, 'Saved album');
    await _reject(() => instance.setFavorite(track, false));
    _expect(service.edits == 0, 'Write rejected before consent');
    host.network.grant(1);
    await instance.setFavorite(track, false);
    _expect(!await instance.isFavorite(track), 'Remove saved track');
    await instance.setFavorite(track, true);
    _expect(
      await instance.isFavorite(track) && service.edits == 2,
      'Restore saved track',
    );
    await instance.setFavorite(playlist.ref, false);
    _expect(!await instance.isFavorite(playlist.ref), 'Remove saved playlist');
    await instance.setFavorite(playlist.ref, true);
    _expect(await instance.isFavorite(playlist.ref), 'Restore saved playlist');
    await account.signOut();
    await _reject(instance.currentUser);
    print(
      'Spotify fixture passed: signed runtime, ${tokenLogin ? 'token' : 'OAuth'}, catalog, artwork and favorites.',
    );
  } finally {
    await runtime.dispose();
    host.close();
    account.close();
  }
}

class _SessionStore implements ExtensionSessionStore {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

class _SpotifyFixture {
  Map<String, String>? authorization;
  int protectedCalls = 0;
  int refreshes = 0;
  int edits = 0;
  bool saved = true, savedPlaylist = true;

  Future<Uri> browser(Uri uri, Uri redirect) async {
    _expect(
      uri.origin == 'https://accounts.spotify.com' && uri.path == '/authorize',
      'Authorization endpoint',
    );
    _expect(
      redirect.toString() == extensionRedirectUri,
      'Signed OAuth callback',
    );
    authorization = uri.queryParameters;
    _expect(authorization!['code_challenge_method'] == 'S256', 'PKCE method');
    return redirect.replace(
      queryParameters: {
        'state': authorization!['state']!,
        'code': 'fixture-code',
      },
    );
  }

  Future<NetworkReply> send(
    String method,
    Uri uri,
    Map<String, String> headers,
    String? body,
    void Function() recheck,
  ) async {
    recheck();
    if (uri.origin == 'https://accounts.spotify.com' &&
        uri.path == '/api/token') {
      _expect(method == 'POST', 'Token method');
      final params = Uri.splitQueryString(body!);
      _expect(
        params['client_id'] == authorization!['client_id'],
        'Token exchange Client ID',
      );
      if (params['grant_type'] == 'refresh_token') {
        _expect(params['refresh_token'] == 'fixture-refresh', 'Refresh token');
        refreshes++;
        return _json({
          'access_token': 'new-access',
          'token_type': 'Bearer',
          'expires_in': 3600,
        });
      }
      _expect(
        params['grant_type'] == 'authorization_code' &&
            params['code'] == 'fixture-code',
        'Authorization code',
      );
      final hash = await Sha256().hash(ascii.encode(params['code_verifier']!));
      _expect(
        base64UrlEncode(hash.bytes).replaceAll('=', '') ==
            authorization!['code_challenge'],
        'PKCE verifier',
      );
      return _json({
        'access_token': 'old-access',
        'refresh_token': 'fixture-refresh',
        'token_type': 'Bearer',
        'expires_in': 3600,
      });
    }
    _expect(uri.origin == _apiOrigin && body == null, 'Protected API origin');
    protectedCalls++;
    final bearer = headers.entries
        .singleWhere((h) => h.key.toLowerCase() == 'authorization')
        .value;
    if (bearer == 'Bearer old-access') return NetworkReply(401, '');
    _expect(
      bearer == 'Bearer new-access',
      'Bearer credentials injected by host',
    );
    if (uri.path == '/v1/me/library') {
      final uriValue = uri.queryParameters['uris'];
      _expect(
        uriValue == 'spotify:track:$_trackId' ||
            uriValue == 'spotify:playlist:$_playlistId',
        'Library URI',
      );
      _expect(method == 'PUT' || method == 'DELETE', 'Library edit method');
      edits++;
      if (uriValue == 'spotify:playlist:$_playlistId') {
        savedPlaylist = method == 'PUT';
      } else {
        saved = method == 'PUT';
      }
      return NetworkReply(200, '');
    }
    _expect(method == 'GET', 'Read method');
    switch (uri.path) {
      case '/v1/me':
        return _json({
          'account_id': 'immutable-id',
          'id': 'previous-id',
          'display_name': 'Listener',
          'images': _artist['images'],
        });
      case '/v1/search':
        final type = uri.queryParameters['type'];
        final keyword = uri.queryParameters['q'];
        if (keyword == 'rate-limit') {
          return const NetworkReply(429, '', headers: {'Retry-After': '24'});
        }
        if (keyword == 'tail' && uri.queryParameters['offset'] == '997') {
          _expect(
            uri.queryParameters['limit'] == '3',
            'Last search page is clipped',
          );
          return _json({
            'tracks': _page([
              {..._track, 'id': _secondId},
            ], next: '$_apiOrigin/v1/search?offset=1000'),
          });
        }
        _expect(
          uri.queryParameters['limit'] == '10',
          'Spotify search page cap',
        );
        if (keyword == 'tail') {
          return _json({
            'tracks': _page([_track], next: '$_apiOrigin/v1/search?offset=997'),
          });
        }
        if (keyword == 'foreign-page') {
          return _json({
            'tracks': _page([
              _track,
            ], next: 'https://example.org/v1/search?offset=10'),
          });
        }
        _expect(keyword == _keyword, 'Search query encoding');
        if (type == 'artist')
          return _json({
            'artists': _page([_artist]),
          });
        _expect(type == 'track', 'Search kind');
        if (uri.queryParameters['offset'] == '10') {
          return _json({
            'tracks': _page([
              {..._track, 'id': _secondId},
            ]),
          });
        }
        return _json({
          'tracks': _page([_track], next: '$_apiOrigin/v1/search?offset=10'),
        });
      case '/v1/tracks/$_trackId':
        return _json(_track);
      case '/v1/tracks/$_secondId':
        return NetworkReply(404, '');
      case '/v1/artists/$_artistId/albums':
        return _json(_page([_album]));
      case '/v1/albums/$_albumId/tracks':
        return _json(
          _page([
            {..._track, 'album': null},
          ]),
        );
      case '/v1/me/playlists':
        return _json(_page([_playlist]));
      case '/v1/playlists/$_playlistId/items':
        return _json(
          _page([
            {'item': _track},
            {
              'item': {..._track, 'id': _secondId, 'type': 'episode'},
            },
          ]),
        );
      case '/v1/me/tracks':
        return _json(
          _page([
            if (saved) {'track': _track},
          ]),
        );
      case '/v1/me/albums':
        return _json(
          _page([
            {'album': _album},
          ]),
        );
      case '/v1/me/library/contains':
        final uriValue = uri.queryParameters['uris'];
        _expect(
          uriValue == 'spotify:track:$_trackId' ||
              uriValue == 'spotify:playlist:$_playlistId',
          'Check library URI',
        );
        return _json([
          uriValue == 'spotify:playlist:$_playlistId' ? savedPlaylist : saved,
        ]);
      default:
        throw StateError('Unexpected API route ${uri.path}');
    }
  }
}

Map<String, Object?> _page(List<Object?> items, {String? next}) => {
  'items': items,
  'next': next,
};

NetworkReply _json(Object value) => NetworkReply(200, jsonEncode(value));

Future<void> _reject(Future<Object?> Function() call) async {
  try {
    await call();
  } on ExtensionRuntimeException {
    return;
  }
  throw StateError('Expected the host or extension to reject the invocation');
}

void _expect(bool condition, String message) {
  if (!condition) throw StateError(message);
}
