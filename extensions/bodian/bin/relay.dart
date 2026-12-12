import 'dart:async';
import 'dart:io';

import 'package:musaic_bodian/musaic_bodian.dart';
import 'package:musaic_bodian_extension/bodian_relay.dart';

Future<void> main(List<String> args) async {
  final port = args.length == 1 ? int.tryParse(args.single) : 8787;
  if (args.length > 1 || port == null || port < 1 || port > 65535) {
    stderr.writeln('Usage: dart run bin/relay.dart [port]');
    exitCode = 64;
    return;
  }
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  final sdk = MusicSdk(timeout: const Duration(seconds: 8));
  final relay = BodianRelay(BodianSdk(sdk));
  stdout.writeln('Bodian relay listening on http://127.0.0.1:${server.port}');
  try {
    await server.forEach((request) => unawaited(relay.handle(request)));
  } finally {
    await sdk.close();
  }
}
