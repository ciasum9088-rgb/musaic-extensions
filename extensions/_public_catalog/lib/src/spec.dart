const _decimalId = r'[1-9][0-9]{0,17}';

class CatalogSpec {
  const CatalogSpec({
    required this.id,
    required this.name,
    this.version = '1.0.0',
    this.iconPath = 'icon.png',
    this.supportsAlbums = true,
    this.trackIdPattern = _decimalId,
    this.artistIdPattern = _decimalId,
    this.albumIdPattern = _decimalId,
  });

  final String id;
  final String name;
  final String version;
  final String iconPath;
  final bool supportsAlbums;
  final String trackIdPattern;
  final String artistIdPattern;
  final String albumIdPattern;
}
