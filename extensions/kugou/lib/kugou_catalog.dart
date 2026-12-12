import 'package:musaic_kugou/musaic_kugou.dart';
import 'package:musaic_public_catalog/catalog.dart';

const catalog = CatalogSpec(
  id: 'kugou',
  name: '酷狗音乐',
  trackIdPattern: r'[a-fA-F0-9]{32}(?:-[0-9]{0,18}-[0-9]{0,18})?',
);

CatalogRelay createRelay(MusicSdk sdk) {
  final source = KugouSdk(sdk);
  return CatalogRelay(
    catalog,
    source,
    track: source.trackDetails,
    albumTracks: source.albumTracks,
  );
}
