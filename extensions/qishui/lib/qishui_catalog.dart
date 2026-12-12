import 'package:musaic_public_catalog/catalog.dart';
import 'package:musaic_qishui/musaic_qishui.dart';

const _id = r'[0-9]{1,32}';
const catalog = CatalogSpec(
  id: 'qishui',
  name: '汽水音乐',
  iconPath: 'direct_source/icon.png',
  supportsAlbums: false,
  trackIdPattern: _id,
  artistIdPattern: _id,
);

CatalogRelay createRelay(MusicSdk sdk) {
  final source = QishuiSdk(sdk);
  return CatalogRelay(catalog, source, track: source.trackDetails);
}
