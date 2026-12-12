import 'package:musaic_netease_extension/netease_catalog.dart';
import 'package:musaic_public_catalog/catalog.dart';

Future<void> main(List<String> args) =>
    serveCatalog(args, catalog, createRelay, defaultPort: 8788);
