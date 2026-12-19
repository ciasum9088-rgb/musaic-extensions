import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const config = ExtensionConfig(
  apiVersion: 2,
  id: 'ytm',
  name: 'YouTube Music',
  version: '1.2.2',
  author: 'Musaic Extensions',
  icon: 'icon.png',
  entrypoint: 'YouTubeMusicExtension',
  capabilities: [
    MusicCapability.search,
    MusicCapability.pagedSearch,
    MusicCapability.tracks,
    MusicCapability.artwork,
    MusicCapability.artists,
    MusicCapability.albums,
    MusicCapability.lyrics,
    MusicCapability.offlineLyrics,
  ],
  permissions: [
    NetworkPermission(
      origin: 'https://music.youtube.com',
      methods: [HttpMethod.post],
      paths: [
        '/youtubei/v1/search',
        '/youtubei/v1/next',
        '/youtubei/v1/browse',
      ],
      requestHeaders: ['content-type', 'origin'],
      allowBody: true,
      maxResponseBytes: 524288,
    ),
  ],
);
