import 'dart:io';

import 'package:musaic_bodian_extension/direct_sources.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2 || !args.last.endsWith('.musaic')) {
    stderr.writeln(
      'Usage: dart run bin/extension.dart <musaic_extension> <output.musaic>',
    );
    exitCode = 64;
    return;
  }
  final lab = Directory(args.first).absolute;
  final target = File(args.last).absolute;
  final staged = await Directory.systemTemp.createTemp('musaic_bodian_direct_');
  try {
    await stageDirectSources(
      Directory.fromUri(Platform.script.resolve('../direct_source/')),
      staged,
    );
    final process = await Process.start(
      Platform.resolvedExecutable,
      ['run', 'bin/extension.dart', 'build', staged.path, target.path],
      workingDirectory: lab.path,
      mode: ProcessStartMode.inheritStdio,
    );
    exitCode = await process.exitCode;
  } finally {
    await staged.delete(recursive: true);
  }
}
