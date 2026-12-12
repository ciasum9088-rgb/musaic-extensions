import 'package:musaic_public_catalog/catalog.dart';
import 'package:musaic_qishui_extension/qishui_catalog.dart';

Future<void> main(List<String> args) =>
    serveCatalog(args, catalog, createRelay, defaultPort: 8791);
