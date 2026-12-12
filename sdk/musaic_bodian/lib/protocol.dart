import 'dart:convert';

const bodianApiHost = 'bd-api.kuwo.cn';
const bodianLyricsHost = 'mlyric.kuwo.cn';

Map<String, String> bodianHeaders(String deviceId) => {
  'user-agent': 'Dart/3.3 (dart:io)',
  'plat': 'win',
  'channel': 'W1',
  'ver': '1.1.7',
  'svrver': '13',
  'api-ver': 'application/json',
  'brand': 'Windows',
  'net': 'wifi',
  'content-type': 'application/json',
  'devid': deviceId,
  'qimei36': deviceId,
};

String bodianSignature(
  String path,
  Map<String, String> query,
  String body,
  String Function(String) digest,
) {
  final encoded = StringBuffer();
  for (final pair in query.entries) {
    encoded.write('${_form(pair.key)}=${_form(pair.value)}&');
  }
  final chars = encoded
      .toString()
      .replaceAll(RegExp(r'[^A-Za-z0-9]'), '')
      .codeUnits
      .toList();
  chars.sort();
  const seed = 'kuwotest';
  final bodyDigest = body.isEmpty ? '' : digest('$body$seed');
  return digest('$seed${String.fromCharCodes(chars)}$bodyDigest$path');
}

String _form(String value) {
  final encoded = StringBuffer();
  for (final byte in utf8.encode(value)) {
    if ((byte >= 65 && byte <= 90) ||
        (byte >= 97 && byte <= 122) ||
        (byte >= 48 && byte <= 57) ||
        byte == 42 ||
        byte == 45 ||
        byte == 46 ||
        byte == 95) {
      encoded.writeCharCode(byte);
    } else if (byte == 32) {
      encoded.write('+');
    } else {
      encoded.write('%${byte.toRadixString(16).padLeft(2, '0').toUpperCase()}');
    }
  }
  return encoded.toString();
}

Map<String, String> bodianLyricsQuery(String id) {
  final text =
      'type=lyric&req=2&lrcx=1&rid=$id&songname=&artist=&corp=kuwo&fromchannel=bodian';
  return {'f': 'bodian', 'q': base64.encode(utf8.encode(text))};
}

String? bodianString(Object? value) {
  if (value is String) return value.isEmpty ? null : value;
  if (value is num) return value.toString();
  return null;
}

bool bodianValidId(String id) => RegExp(r'^[1-9][0-9]*$').hasMatch(id);

String? bodianAccountId(Map login, Map user) {
  String? id;
  for (final value in [login['id'], login['uid'], user['id'], user['uid']]) {
    final candidate = bodianString(value);
    if (candidate == null) continue;
    if (!bodianValidId(candidate) || (id != null && id != candidate)) {
      return null;
    }
    id = candidate;
  }
  return id;
}

Uri bodianQrUrl(String key) => Uri.https(
  'bodian-oia.kuwo.cn',
  '/bodian/download.html',
  {'pageName': 'login_pc', 'pt': '3', 'id': key},
);
