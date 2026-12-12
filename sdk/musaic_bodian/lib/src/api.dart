import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:musaic_sdk/musaic_sdk.dart';
import 'package:musaic_sdk/provider_support.dart';

import '../protocol.dart';

class BodianApi {
  BodianApi(this.sdk);

  final MusicSdk sdk;
  String deviceId = randomHex(16);
  String? uid;
  String? token;
  String? nickname;
  String? avatarUrl;

  bool get signedIn => uid != null && token != null;

  Future<JsonObject> call(
    String path, {
    Map<String, String> query = const {},
    JsonObject? body,
    bool post = false,
    bool signed = false,
    bool anonymous = false,
    bool lyric = false,
  }) async {
    final authenticated = !anonymous && signedIn;
    final params = <String, String>{
      ...query,
      'uid': authenticated ? uid! : '-1',
      'token': authenticated ? token! : '',
    };
    final text = body == null ? '' : jsonEncode(body);
    if (signed) {
      params['timestamp'] = DateTime.now().millisecondsSinceEpoch.toString();
      params['sign'] = bodianSignature(path, params, text, _md5);
    }
    final uri = Uri.https(
      lyric ? bodianLyricsHost : bodianApiHost,
      path,
      params,
    );
    final request = http.Request(post ? 'POST' : 'GET', uri);
    request.headers.addAll({
      ...bodianHeaders(deviceId),
      if (authenticated) ...{'uid': uid!, 'token': token!},
    });
    if (text.isNotEmpty) request.bodyBytes = utf8.encode(text);
    final response = await sdk.request(
      (client) => client.send(request).then(http.Response.fromStream),
    );
    if (response.statusCode == 401)
      throw const MusicSdkException('signedOut', 'Bodian session expired');
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicSdkException(
        'http',
        'Bodian returned HTTP ${response.statusCode}',
      );
    }
    final JsonObject answer;
    try {
      answer = obj(jsonDecode(utf8.decode(response.bodyBytes)));
    } on FormatException {
      throw const MusicSdkException('response', 'Invalid Bodian response');
    }
    return switch (integer(answer['code'])) {
      200 => answer,
      11012 => throw const MusicSdkException(
        'signedOut',
        'Bodian session expired',
      ),
      20018 => throw const MusicSdkException(
        'unavailable',
        'Bodian media unavailable',
      ),
      final code => throw platformError(
        code,
        str(answer['message'] ?? answer['msg']),
      ),
    };
  }
}

String _md5(String value) => md5.convert(utf8.encode(value)).toString();
