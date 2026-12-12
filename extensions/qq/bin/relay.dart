import 'package:musaic_public_catalog/catalog.dart';
import 'package:musaic_qq_extension/qq_catalog.dart';

Future<void> main(List<String> args) =>
    serveCatalog(args, catalog, createRelay, defaultPort: 8790);
