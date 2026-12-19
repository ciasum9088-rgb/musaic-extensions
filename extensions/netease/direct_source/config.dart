import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const config = ExtensionConfig(
  apiVersion: 2,
  id: 'netease',
  name: '网易云音乐',
  version: '1.2.2',
  author: 'Musaic Extensions',
  icon: 'icon.png',
  entrypoint: 'PublicCatalogExtension',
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
      origin: 'https://music.163.com',
      methods: [HttpMethod.post],
      paths: [
        '/api/cloudsearch/pc',
        '/api/v3/song/detail',
        '/api/v1/artist/**',
        '/api/artist/albums/**',
        '/api/v1/album/**',
        '/api/song/lyric/v1',
      ],
      requestHeaders: ['content-type', 'referer'],
      allowBody: true,
      maxResponseBytes: 1048576,
    ),
    NetworkPermission(
      origin: 'https://music.163.com',
      methods: [HttpMethod.post],
      paths: ['/api/personalized/newsong'],
      requestHeaders: ['content-type', 'referer'],
      allowBody: true,
      maxResponseBytes: 1048576,
    ),
  ],
);
