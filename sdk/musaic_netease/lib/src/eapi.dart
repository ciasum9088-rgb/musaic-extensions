import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:musaic_sdk/musaic_sdk.dart';
import 'package:musaic_sdk/provider_support.dart';
import 'package:pointycastle/export.dart';

class NeteaseEapi {
  NeteaseEapi(this.sdk);

  final MusicSdk sdk;
  String deviceId = randomHex(16).toUpperCase();
  String? musicU;
  String? csrf;

  Future<({JsonObject body, String cookies})> send(
    String path,
    JsonObject params,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final fields = <String, String>{
      'osver': 'Microsoft-Windows-10-Professional-build-19045-64bit',
      'deviceId': deviceId,
      'os': 'pc',
      'appver': '3.1.17.204416',
      'versioncode': '140',
      'mobilename': '',
      'buildver': '${now ~/ 1000}',
      'resolution': '1920x1080',
      '__csrf': csrf ?? '',
      'channel': 'netease',
      'requestId': '${now}_${(now % 1000).toString().padLeft(4, '0')}',
      if (musicU case final ticket?) 'MUSIC_U': ticket,
    };
    final text = jsonEncode({...params, 'header': fields, 'e_r': false});
    final response = await sdk.request(
      (client) => client.post(
        Uri.https('interface.music.163.com', '/eapi/${path.substring(5)}'),
        headers: {
          'user-agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/91.0.4472.164 NeteaseMusicDesktop/3.1.17.204416',
          'referer': 'https://music.163.com',
          'cookie': fields.entries
              .map((field) {
                return '${field.key}=${Uri.encodeComponent(field.value)}';
              })
              .join('; '),
        },
        body: {'params': _encrypt(path, text)},
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicSdkException(
        'http',
        'NetEase returned HTTP ${response.statusCode}',
      );
    }
    final Object? value;
    try {
      value = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const MusicSdkException('response', 'Invalid NetEase response');
    }
    if (value is! JsonObject)
      throw const MusicSdkException('response', 'Invalid NetEase response');
    return (body: value, cookies: response.headers['set-cookie'] ?? '');
  }

  Future<JsonObject> post(String path, [JsonObject params = const {}]) async {
    final result = await send(path, params);
    check(result.body);
    return result.body;
  }

  static int? code(JsonObject body) =>
      integer(body['code'] ?? at(body, '/data/code'));

  static void check(JsonObject body) {
    final value = code(body);
    if (value == 301)
      throw const MusicSdkException('signedOut', 'NetEase session expired');
    if (value != 200)
      throw platformError(value, str(body['message'] ?? body['msg']));
  }
}

String _encrypt(String path, String body) {
  const separator = '-36cd479b6b5-';
  final digest = md5.convert(
    utf8.encode('nobody${path}use${body}md5forencrypt'),
  );
  final message = utf8.encode('$path$separator$body$separator$digest');
  final padding = 16 - message.length % 16;
  final input = Uint8List.fromList([
    ...message,
    ...List.filled(padding, padding),
  ]);
  final output = Uint8List(input.length);
  final cipher = ECBBlockCipher(AESEngine())
    ..init(
      true,
      KeyParameter(Uint8List.fromList(ascii.encode('e82ckenh8dichen8'))),
    );
  for (var offset = 0; offset < input.length; offset += cipher.blockSize) {
    cipher.processBlock(input, offset, output, offset);
  }
  return output
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}
