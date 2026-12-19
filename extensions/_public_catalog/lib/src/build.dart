import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'spec.dart';

Future<void> buildCatalog(List<String> args, CatalogSpec spec) async {
  if (args.length < 3) {
    stderr.writeln(
      'Usage: dart run bin/build.dart <musaic_extension> <direct|relay-https-origin> '
      '<output.musaic> [media-https-origin ...]',
    );
    exitCode = 64;
    return;
  }
  final lab = Directory(args[0]).absolute;
  final artifact = File(args[2]).absolute;
  if (!File.fromUri(lab.uri.resolve('bin/extension.dart')).existsSync() ||
      !artifact.path.endsWith('.musaic')) {
    stderr.writeln('Check the Musaic lab path and .musaic output path.');
    exitCode = 64;
    return;
  }
  final staged = await Directory.systemTemp.createTemp('musaic_${spec.id}_');
  try {
    await stageCatalog(spec, staged, args[1], mediaOrigins: args.skip(3));
    await artifact.parent.create(recursive: true);
    final process = await Process.start(
      Platform.resolvedExecutable,
      ['bin/extension.dart', 'build', staged.path, artifact.path],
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

/// Stages the guest source, literal configuration and signed platform icon.
Future<void> stageCatalog(
  CatalogSpec spec,
  Directory output,
  String relayOrigin, {
  Iterable<String> mediaOrigins = const [],
}) async {
  final direct = relayOrigin == 'direct';
  final root = Platform.script.resolve('../');
  final origin = direct ? '' : _origin(relayOrigin);
  if (direct && mediaOrigins.isNotEmpty) {
    throw const FormatException('Direct catalogs do not declare playback.');
  }
  final media = mediaOrigins.map(_origin).toSet();
  final template = await Isolate.resolvePackageUri(
    Uri.parse('package:musaic_public_catalog/src/guest.dart'),
  );
  if (template == null) throw StateError('Missing public catalog guest source');
  final config = direct
      ? await File.fromUri(
          root.resolve('direct_source/config.dart'),
        ).readAsString()
      : '''
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const config = ExtensionConfig(
  apiVersion: 2,
  id: ${_literal(spec.id)},
  name: ${_literal(spec.name)},
  version: ${_literal(spec.version)},
  author: 'Musaic Extensions',
  icon: 'icon.png',
  entrypoint: 'PublicCatalogExtension',
  capabilities: [
    MusicCapability.search,
    MusicCapability.pagedSearch,
    MusicCapability.tracks,
    MusicCapability.artwork,
    MusicCapability.artists,
    ${spec.supportsAlbums ? 'MusicCapability.albums,' : ''}
    MusicCapability.lyrics,
    MusicCapability.offlineLyrics,
    ${media.isEmpty ? '' : 'MusicCapability.playback,'}
  ],
  permissions: [
    NetworkPermission(
      origin: ${_literal(origin)},
      methods: [HttpMethod.get],
      paths: [
        '/v1/tracks', '/v1/tracks/**',
        '/v1/artists', '/v1/artists/**',
        ${spec.supportsAlbums ? "'/v1/albums/**'," : ''} '/v1/lyrics/**',
        ${media.isEmpty ? '' : "'/v1/playback/**',"}
      ],
    ),
${media.map((url) => "    NetworkPermission(origin: ${_literal(url)}, methods: [HttpMethod.get], paths: ['/**']),").join('\n')}
  ],
);
''';
  var source = (await File.fromUri(
    template,
  ).readAsString()).replaceFirst("import 'relay_api.dart';", '');
  final constants = {
    '_sourceId': spec.id,
    '_sourceName': spec.name,
    '_trackIdPattern': spec.trackIdPattern,
    '_artistIdPattern': spec.artistIdPattern,
    '_albumIdPattern': spec.albumIdPattern,
  };
  for (final entry in constants.entries) {
    source = source.replaceFirst(
      RegExp('^const ${entry.key} = .*;\r?\$', multiLine: true),
      'const ${entry.key} = ${_literal(entry.value)};',
    );
  }
  if (!spec.supportsAlbums) {
    source = source
        .replaceFirst(
          'const _supportsAlbums = true;',
          'const _supportsAlbums = false;',
        )
        .replaceFirst(
          'rows = (await queryAlbums(exact(MusicResourceKind.album))).items;',
          'return empty;',
        )
        .replaceFirst(RegExp(r'^ +AlbumsCapability,\r?\n', multiLine: true), '')
        .replaceFirst(
          RegExp(
            r'^  @override\r?\n  Future<Page<Album>> queryAlbums\([\s\S]*?(?=^  @override)',
            multiLine: true,
          ),
          '',
        );
  }
  if (media.isEmpty) {
    source = source
        .replaceFirst(RegExp(r',\s*PlaybackCapability(?=\s*\{)'), '')
        .replaceFirst(
          RegExp(r'^const _mediaOrigins = <String>\[\];\r?\n', multiLine: true),
          '',
        );
    final playback = source.indexOf('  // Optional playback.');
    if (playback < 0) throw StateError('Missing playback template');
    source = '${source.substring(0, playback)}}\n';
  } else {
    source = source.replaceFirst(
      'const _mediaOrigins = <String>[];',
      'const _mediaOrigins = <String>[${media.map(_literal).join(', ')}];',
    );
  }
  if (!direct) {
    final relay = await File.fromUri(
      template.resolve('relay_api.dart'),
    ).readAsString();
    source = _bundle(source, [
      relay.replaceFirst("'https://relay.example.org'", _literal(origin)),
    ]);
  } else {
    final api = await File.fromUri(
      root.resolve('direct_source/api.dart'),
    ).readAsString();
    final helpers = <String>[];
    for (final match in _helper.allMatches(api)) {
      final url = match.group(1)!;
      final helper = url.startsWith('package:')
          ? await Isolate.resolvePackageUri(Uri.parse(url))
          : root.resolve('direct_source/').resolve(url);
      if (helper == null) throw StateError('Missing catalog helper $url');
      helpers.add(await File.fromUri(helper).readAsString());
    }
    source = _bundle(source, [api.replaceAll(_helper, ''), ...helpers]);
  }
  await output.create(recursive: true);
  await File.fromUri(
    root.resolve(spec.iconPath),
  ).copy(File.fromUri(output.uri.resolve('icon.png')).path);
  await File.fromUri(output.uri.resolve('config.dart')).writeAsString(config);
  await File.fromUri(
    output.uri.resolve('extension.dart'),
  ).writeAsString(source);
}

// V2 only signs one file. Inline the selected adapter and its pure helpers.
// The Lab still validates all remaining imports before signing.
final _helper = RegExp(
  r"^import '(package:musaic_public_catalog/[a-z_0-9]+\.dart|qrc\.dart|\.\./\.\./bodian/lib/md5\.dart)';\r?$",
  multiLine: true,
);

String _bundle(String guest, List<String> files) {
  final imports = <String>{};
  final directive = RegExp(r"^import '[^']+';\r?$", multiLine: true);
  final bodies = <String>[];
  for (final file in [guest, ...files]) {
    for (final match in directive.allMatches(file)) {
      imports.add(match[0]!.trim());
    }
    bodies.add(file.replaceAll(directive, '').trim());
  }
  return [imports.join('\n'), ...bodies, ''].join('\n\n');
}

String _literal(String value) => jsonEncode(value).replaceAll(r'$', r'\$');

String _origin(String input) {
  final uri = Uri.tryParse(input);
  if (uri == null ||
      uri.scheme != 'https' ||
      !RegExp(
        r'^(?:[a-z0-9]+(?:-[a-z0-9]+)*\.)+[a-z][a-z0-9-]*$',
      ).hasMatch(uri.host) ||
      uri.host.endsWith('.local') ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/')) {
    throw FormatException(
      'Expected a bare public HTTPS origin on port 443: $input',
    );
  }
  return uri.origin;
}
