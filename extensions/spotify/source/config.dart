import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const config = ExtensionConfig(
  id: 'spotify',
  name: 'Spotify',
  version: '1.3.1',
  author: 'Musaic',
  icon: 'icon.png',
  entrypoint: 'SpotifyExtension',
  capabilities: [
    MusicCapability.authentication,
    MusicCapability.search,
    MusicCapability.pagedSearch,
    MusicCapability.tracks,
    MusicCapability.artists,
    MusicCapability.albums,
    MusicCapability.playlists,
    MusicCapability.artwork,
    MusicCapability.favorites,
  ],
  permissions: [
    NetworkPermission(
      origin: 'https://api.spotify.com',
      methods: [HttpMethod.get],
      responseHeaders: ['retry-after'],
      paths: [
        '/v1/me',
        '/v1/search',
        '/v1/tracks/**',
        '/v1/artists/**',
        '/v1/albums/**',
        '/v1/playlists/**',
        '/v1/me/playlists',
        '/v1/me/tracks',
        '/v1/me/albums',
        '/v1/me/library/contains',
      ],
    ),
    NetworkPermission(
      origin: 'https://api.spotify.com',
      methods: [HttpMethod.put, HttpMethod.delete],
      responseHeaders: ['retry-after'],
      paths: ['/v1/me/library'],
    ),
    NetworkPermission(
      origin: 'https://i.scdn.co',
      methods: [HttpMethod.get],
      paths: ['/image/**'],
    ),
    NetworkPermission(
      origin: 'https://mosaic.scdn.co',
      methods: [HttpMethod.get],
      paths: ['/**'],
    ),
    NetworkPermission(
      origin: 'https://image-cdn-ak.spotifycdn.com',
      methods: [HttpMethod.get],
      paths: ['/image/**'],
    ),
    NetworkPermission(
      origin: 'https://image-cdn-fa.spotifycdn.com',
      methods: [HttpMethod.get],
      paths: ['/image/**'],
    ),
    NetworkPermission(
      origin: 'https://open.spotify.com',
      methods: [HttpMethod.get],
      paths: ['/oembed'],
    ),
  ],
  account: ExtensionAccountConfig(
    apiOrigin: 'https://api.spotify.com',
    authorizationEndpoint: 'https://accounts.spotify.com/authorize',
    tokenEndpoint: 'https://accounts.spotify.com/api/token',
    clientId: 'replace_with_spotify_client_id',
    scopes: [
      'playlist-read-private',
      'playlist-read-collaborative',
      'user-library-read',
      'user-library-modify',
      'playlist-modify-public',
    ],
  ),
);
