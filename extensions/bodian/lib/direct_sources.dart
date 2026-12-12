import 'dart:io';
import 'dart:isolate';

/// Source packages deliver only extension.dart. Inline the three pure Dart
/// helpers before the standard Lab validates and signs the entrypoint.
Future<void> stageDirectSources(Directory source, Directory output) async {
  const helpers = [
    'package:musaic_bodian/lyrics_text.dart',
    'package:musaic_bodian/protocol.dart',
    'package:musaic_bodian_extension/md5.dart',
  ];
  for (final name in ['config.dart', 'icon.png']) {
    await File.fromUri(
      source.uri.resolve(name),
    ).copy(File.fromUri(output.uri.resolve(name)).path);
  }
  var entry = await File.fromUri(
    source.uri.resolve('extension.dart'),
  ).readAsString();
  final parts = <String>[];
  for (final helper in helpers) {
    final directive = "import '$helper';";
    final uri = await Isolate.resolvePackageUri(Uri.parse(helper));
    if (uri == null || !entry.contains(directive)) {
      throw StateError('Missing Bodian helper: $helper');
    }
    entry = entry.replaceFirst(directive, '');
    // Keep the entrypoint's dart:math alias for the lyrics helper.
    final code = await File.fromUri(uri).readAsString();
    parts.add(
      code
          .replaceFirst("import 'dart:convert';", '')
          .replaceFirst("import 'dart:math' as math;", '')
          .trim(),
    );
  }
  await File.fromUri(
    output.uri.resolve('extension.dart'),
  ).writeAsString([entry.trim(), ...parts, ''].join('\n\n'));
}
