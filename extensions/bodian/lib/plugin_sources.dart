import 'dart:convert';
import 'dart:io';

/// Stages the guest source, configuration and shared platform icon. The lab
/// reads capabilities and allowed origins from literal Dart declarations.
Future<void> stageBodianSources({
  required Directory templates,
  required Directory output,
  required String relayOrigin,
  List<String> mediaOrigins = const [],
}) async {
  final origin = _origin(relayOrigin);
  final media = mediaOrigins.map(_origin).toSet().toList();
  var config = await File.fromUri(
    templates.uri.resolve('config.dart'),
  ).readAsString();
  var source = await File.fromUri(
    templates.uri.resolve('extension.dart'),
  ).readAsString();
  final relayLiteral = jsonEncode(origin);
  config = config.replaceFirst("'https://bodian.example.org'", relayLiteral);
  source = source.replaceFirst("'https://bodian.example.org'", relayLiteral);

  if (media.isEmpty) {
    config = config.replaceFirst(
      RegExp(
        r'^ *MusicCapability\.playback, // Playback capability\.\r?\n',
        multiLine: true,
      ),
      '',
    );
    source = source
        .replaceFirst(RegExp(r',\s*PlaybackCapability(?=\s*\{)'), '')
        .replaceFirst(
          RegExp(r'^const _mediaOrigins = <String>\[\];\r?\n', multiLine: true),
          '',
        );
    final block = source.indexOf('  // Playback implementation.');
    if (block < 0) throw StateError('Missing playback template section');
    source = '${source.substring(0, block)}}\n';
  } else {
    source = source.replaceFirst(
      'const _mediaOrigins = <String>[];',
      'const _mediaOrigins = <String>[${media.map(jsonEncode).join(', ')}];',
    );
    final permissions = [
      for (final host in media)
        'NetworkPermission(origin: ${jsonEncode(host)}, '
            "methods: [HttpMethod.get], paths: ['/**']),",
    ];
    config = config.replaceFirst(
      '// Media permissions.',
      permissions.join('\n    '),
    );
  }

  await output.create(recursive: true);
  await File.fromUri(
    templates.uri.resolve('../direct_source/icon.png'),
  ).copy(File.fromUri(output.uri.resolve('icon.png')).path);
  await File.fromUri(output.uri.resolve('config.dart')).writeAsString(config);
  await File.fromUri(
    output.uri.resolve('extension.dart'),
  ).writeAsString(source);
}

String _origin(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      !RegExp(r'^[A-Za-z0-9.-]+$').hasMatch(uri.host) ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/')) {
    throw FormatException('Expected a bare HTTPS origin on port 443: $value');
  }
  return 'https://${uri.host}';
}
