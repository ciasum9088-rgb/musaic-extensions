import 'dart:io';

import 'package:musaic_bodian_extension/plugin_sources.dart';

Future<void> main(List<String> args) async {
  if (args.length < 3) {
    stderr.writeln(
      'Usage: dart run bin/build.dart <musaic_extension> <relay-https-origin> '
      '<output.musaic> [media-https-origin ...]',
    );
    exitCode = 64;
    return;
  }
  final lab = Directory(args[0]).absolute;
  final artifact = File(args[2]).absolute;
  final templates = Directory.fromUri(Platform.script.resolve('../source/'));
  if (!File.fromUri(lab.uri.resolve('bin/extension.dart')).existsSync() ||
      !artifact.path.endsWith('.musaic')) {
    stderr.writeln('Check the Musaic lab path and .musaic output path.');
    exitCode = 64;
    return;
  }

  final staged = await Directory.systemTemp.createTemp('musaic_bodian_');
  try {
    await stageBodianSources(
      templates: templates,
      output: staged,
      relayOrigin: args[1],
      mediaOrigins: args.skip(3).toList(),
    );
    await artifact.parent.create(recursive: true);
    final process = await Process.start(
      Platform.resolvedExecutable,
      ['run', 'bin/extension.dart', 'build', staged.path, artifact.path],
      workingDirectory: lab.path,
      mode: ProcessStartMode.inheritStdio,
    );
    exitCode = await process.exitCode;
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 64;
  } finally {
    await staged.delete(recursive: true);
  }
}
