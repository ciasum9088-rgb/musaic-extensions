import 'dart:io';

Future<void> main(List<String> args) async {
  if (args.length != 3 ||
      (args[1] != 'token' && !RegExp(r'^[a-f0-9]{32}$').hasMatch(args[1]))) {
    stderr.writeln(
      'Usage: dart run bin/build.dart <musaic_extension> <Spotify Client ID|token> '
      '<output.musaic>',
    );
    exitCode = 64;
    return;
  }
  final lab = Directory(args[0]).absolute;
  final artifact = File(args[2]).absolute;
  if (!File.fromUri(lab.uri.resolve('bin/extension.dart')).existsSync() ||
      !artifact.path.endsWith('.musaic')) {
    stderr.writeln('Check the Lab path and .musaic output path.');
    exitCode = 64;
    return;
  }
  final source = Platform.script.resolve('../source/');
  final staged = await Directory.systemTemp.createTemp('musaic_spotify_');
  try {
    for (final name in ['extension.dart', 'icon.png']) {
      await File.fromUri(
        source.resolve(name),
      ).copy(File.fromUri(staged.uri.resolve(name)).path);
    }
    final config = await File.fromUri(
      source.resolve('config.dart'),
    ).readAsString();
    final configured = args[1] == 'token'
        ? config.replaceFirst(
            RegExp(r'account: ExtensionAccountConfig\([\s\S]*?\n  \),'),
            "account: TokenAccountConfig(apiOrigin: 'https://api.spotify.com'),",
          )
        : config.replaceFirst('replace_with_spotify_client_id', args[1]);
    if (configured == config)
      throw StateError('Missing Spotify account template');
    await File.fromUri(
      staged.uri.resolve('config.dart'),
    ).writeAsString(configured);
    await artifact.parent.create(recursive: true);
    final process = await Process.start(
      Platform.resolvedExecutable,
      ['run', 'bin/extension.dart', 'build', staged.path, artifact.path],
      workingDirectory: lab.path,
      mode: ProcessStartMode.inheritStdio,
    );
    exitCode = await process.exitCode;
  } finally {
    await staged.delete(recursive: true);
  }
}
