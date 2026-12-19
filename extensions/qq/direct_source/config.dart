import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const config = ExtensionConfig(
  apiVersion: 2,
  id: 'qq',
  name: 'QQ 音乐',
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
      origin: 'https://u.y.qq.com',
      methods: [HttpMethod.post],
      paths: ['/cgi-bin/musicu.fcg'],
      requestHeaders: ['user-agent', 'content-type'],
      allowBody: true,
      maxResponseBytes: 1048576,
    ),
    NetworkPermission(
      origin: 'https://c.y.qq.com',
      methods: [HttpMethod.get],
      paths: ['/v8/fcg-bin/fcg_v8_album_info_cp.fcg'],
      requestHeaders: ['referer'],
      maxResponseBytes: 1048576,
    ),
  ],
);
