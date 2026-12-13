import 'dart:convert';
import 'package:musaic_extension_sdk/musaic_extension_sdk.dart';

const _origin = 'https://relay.example.org';

class CatalogApi {
  CatalogApi(this._context);
  final ExtensionContext _context;

  // The relay protocol has no recommendations endpoint.
  Future<List<Map>> home() async => [];

  Future<Map?> read(String path, [Map<String, String> query = const {}]) async {
    final uri = Uri.parse(
      '$_origin$path',
    ).replace(queryParameters: query.isEmpty ? null : query);
    final response = await _context.request('GET', uri.toString());
    if (response.status == 404) return null;
    final value = jsonDecode(response.body);
    if (value is! Map) throw const FormatException('Invalid catalog response');
    if (response.status != 200) {
      final code = value['error'] ?? response.status;
      final upstreamCode = value['upstreamCode'];
      final detail = upstreamCode == null ? '' : ' ($upstreamCode)';
      throw StateError('Catalog request failed: $code$detail');
    }
    return value;
  }

  Future<LyricsPayload?> lyrics(String id) async {
    final row = await read('/v1/lyrics/$id');
    return row == null
        ? null
        : LyricsPayload.canonical(LyricsDocument.fromWire(row));
  }
}
