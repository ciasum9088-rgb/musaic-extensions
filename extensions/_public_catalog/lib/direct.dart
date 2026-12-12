import 'dart:convert';

import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

Map recordOf(Object? value) => value is Map ? value : const {};
List rowsOf(Object? value) => value is List ? value : const [];

String field(Map row, List<String> keys) {
  for (final key in keys) {
    final value = row[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    if (value is int) return value.toString();
  }
  return '';
}

int number(Object? value) => int.tryParse('$value') ?? 0;

String? cover(Object? value) {
  if (value is! String || value.isEmpty) return null;
  final url = value.startsWith('//')
      ? 'https:$value'
      : value.replaceFirst('http://', 'https://');
  final uri = Uri.tryParse(url);
  return uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty &&
          !uri.hasFragment
      ? url
      : null;
}

String? credits(Object? values) {
  final result = <String>[];
  for (final raw in rowsOf(values)) {
    final row = recordOf(raw);
    final name = field(recordOf(row['base'] ?? row), [
      'name',
      'title',
      'author_name',
      'singername',
      'singerName',
    ]);
    if (name.isNotEmpty) result.add(name);
  }
  return result.isEmpty ? null : result.join(' / ');
}

Map decodeCatalog(NetworkResponse reply) {
  if (reply.status != 200) throw StateError('Catalog HTTP ${reply.status}');
  final value = jsonDecode(reply.body);
  if (value is! Map) throw const FormatException('Invalid catalog response');
  return value;
}

// The common guest uses the same resource keys for pagination in both builds.
// Direct adapters consume these keys locally. Only platform URLs leave the app.
class CatalogRequest {
  CatalogRequest(String path, Map<String, String> options)
    : parts = path.split('/'),
      text = options['q'] ?? '',
      limit = int.parse(options['limit'] ?? '1'),
      offset = int.parse(options['offset'] ?? '0');
  final List<String> parts;
  final String text;
  final int limit;
  final int offset;

  String get kind => parts.last;
  String get parent => parts[2];
  String get id => parts.length > 3 ? parts[3] : '';
  bool get exact => parts.length == 4;
  bool get search => parts.length == 3;

  Map page(
    List rows,
    Map Function(Map) convert,
    int size, {
    Object? total,
    Object? more,
  }) {
    final items = <Map>[];
    final ids = <String>{};
    for (final raw in rows.take(size)) {
      final row = convert(recordOf(raw));
      final key = row['id'];
      if (key is! String || key.isEmpty || row['title'] == '' || !ids.add(key))
        continue;
      if (!search &&
          text.isNotEmpty &&
          !(row['title'] as String).toLowerCase().contains(text.toLowerCase()))
        continue;
      items.add(row);
    }
    final next = offset + size;
    final hasNext = more != null
        ? (more == true || more == 1 || more == '1')
        : total != null
        ? next < number(total)
        : rows.length >= size;
    return {
      'items': items,
      'nextOffset': rows.isNotEmpty && hasNext ? next : null,
    };
  }
}
