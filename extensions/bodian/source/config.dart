import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const config = ExtensionConfig(
  apiVersion: 2,
  id: 'bodian',
  name: '波点音乐',
  version: '1.0.2',
  author: 'Musaic Extensions',
  icon: 'icon.png',
  entrypoint: 'BodianExtension',
  capabilities: [
    MusicCapability.search,
    MusicCapability.pagedSearch,
    MusicCapability.tracks,
    MusicCapability.artwork,
    MusicCapability.albums,
    MusicCapability.artists,
    MusicCapability.lyrics,
    MusicCapability.offlineLyrics,
    MusicCapability.playback, // Playback capability.
  ],
  permissions: [
    NetworkPermission(
      origin: 'https://bodian.example.org',
      methods: [HttpMethod.get],
      paths: ['/v1/**'],
    ),
    // Media permissions.
  ],
);
