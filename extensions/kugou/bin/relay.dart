import 'package:musaic_kugou_extension/kugou_catalog.dart';
import 'package:musaic_public_catalog/catalog.dart';

Future<void> main(List<String> args) =>
    serveCatalog(args, catalog, createRelay, defaultPort: 8789);
