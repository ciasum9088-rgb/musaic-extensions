import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const config = ExtensionConfig(
  id: 'qishui',
  name: '汽水音乐',
  version: '1.1.0',
  author: 'Musaic Extensions',
  icon: 'icon.png',
  entrypoint: 'QishuiExtension',
  capabilities: [
    MusicCapability.search,
    MusicCapability.pagedSearch,
    MusicCapability.tracks,
    MusicCapability.artists,
    MusicCapability.lyrics,
  ],
  permissions: [
    NetworkPermission(
      origin: 'https://open.qishui.com',
      paths: ['/api/luna/v1/platform/client/token/get/'],
      methods: [HttpMethod.get],
      requestHeaders: ['user-agent'],
    ),
    NetworkPermission(
      origin: 'https://open.douyin.com',
      paths: [
        '/api/luna/v1/platform/search/',
        '/api/luna/v1/platform/artist/detail/',
        '/api/luna/v1/platform/artist/tracks/',
        '/api/luna/v1/platform/media/mget/',
      ],
      methods: [HttpMethod.post],
      requestHeaders: ['user-agent', 'access-token', 'content-type'],
      allowBody: true,
      maxResponseBytes: 1048576,
    ),
  ],
);
