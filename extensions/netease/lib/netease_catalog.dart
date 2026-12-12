import 'package:musaic_netease/musaic_netease.dart';
import 'package:musaic_public_catalog/catalog.dart';

const catalog = CatalogSpec(id: 'netease', name: '网易云音乐');

CatalogRelay createRelay(MusicSdk sdk) {
  final source = NeteaseSdk(sdk);
  return CatalogRelay(
    catalog,
    source,
    track: source.trackDetails,
    albumTracks: source.albumTracks,
  );
}
