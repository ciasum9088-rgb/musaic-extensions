part of '../musaic_kugou.dart';

// Translated from Folia-rust's KuGou gateway (AGPL-3.0-only).
const _gateway = 'https://gateway.kugou.com';
const _appid = '3116';
const _clientVer = '11440';
const _sourceAppId = '2919';
const _androidSalt = 'LnT6xpN3khm36zse0QzvmgTZ3waWdRSA';
const _webSalt = 'NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt';
const _rsaModulus =
    'C40A2D0DA76511F3BB1CC2BBD3AFBD8BEA83B4D6B05B6C13EB8920C53F1AF7679B32BA0D0EDB843240EF1B836EFED3EE240734C14C1399FD6594D16AF22F52525D14D72E0155C6DCC8638D4F7BB94F3A0B1F4C29F991972F2A160A25EB0A9E724336BE7F69BBD319FFAB1C6DD8470B021DC434F3FABA89F4A2A01B33BDBDD08B';
const _userAgent = 'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi';

String _digest(String text) => md5.convert(utf8.encode(text)).toString();
String _paramsKey(String text) =>
    _digest('$_appid$_androidSalt$_clientVer$text');

JsonObject _decodeReply(
  List<int> bytes, {
  bool acceptStatusZero = false,
  bool lyricsService = false,
}) {
  final Object? payload;
  try {
    payload = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    throw const MusicSdkException(
      'invalidResponse',
      'KuGou returned invalid JSON',
    );
  }
  if (payload is! JsonObject) {
    throw const MusicSdkException(
      'invalidResponse',
      'KuGou returned an invalid response envelope',
    );
  }
  final errcode = integer(payload['errcode']);
  final code = integer(payload['error_code']);
  final status = integer(payload['status']);
  final message = _text(payload, ['error', 'error_msg', 'msg']);
  if (errcode == 20028 ||
      code == 20028 ||
      (message?.contains('本次请求需要验证') ?? false)) {
    throw const MusicSdkException(
      'platform',
      'KuGou device verification required',
      platformCode: 20028,
    );
  }
  if (code == 152 || errcode == 152) {
    throw const MusicSdkException('signedOut', 'KuGou session expired');
  }
  final failure = code == null || code == 0 ? errcode : code;
  if (failure != null &&
      failure != 0 &&
      !(lyricsService && failure == 200 && status == 200)) {
    throw platformError(failure);
  }
  if (!acceptStatusZero && status == 0) {
    throw platformError(0);
  }
  return payload;
}

String? _text(Object? value, List<String> keys) {
  final record = obj(value);
  for (final key in keys) {
    final text = str(record[key]);
    if (text != null) return text;
  }
  return null;
}

String _signature(Map<String, String> params, String encoding, bool web) {
  final salt = web ? _webSalt : _androidSalt;
  final keys = params.keys.toList()..sort();
  final pairs = [for (final key in keys) '$key=${params[key]}'];
  if (web) pairs.sort();
  return _digest('$salt${pairs.join()}${web ? '' : encoding}$salt');
}

Uint8List _cbc(String secret, Uint8List input, {required bool encrypt}) {
  final digest = _digest(secret);
  final cipher = CBCBlockCipher(AESEngine())
    ..init(
      encrypt,
      ParametersWithIV(
        KeyParameter(Uint8List.fromList(ascii.encode(digest.substring(0, 16)))),
        Uint8List.fromList(ascii.encode(digest.substring(16))),
      ),
    );
  final padding = 16 - input.length % 16;
  if (!encrypt && (input.isEmpty || padding != 16)) {
    throw const MusicSdkException(
      'invalidResponse',
      'Invalid KuGou AES block length',
    );
  }
  final data = encrypt
      ? Uint8List.fromList([...input, ...List.filled(padding, padding)])
      : input;
  final output = Uint8List(data.length);
  for (var offset = 0; offset < data.length; offset += 16) {
    cipher.processBlock(data, offset, output, offset);
  }
  if (encrypt) return output;
  final length = output.last;
  if (length < 1 ||
      length > 16 ||
      output.skip(output.length - length).any((byte) => byte != length)) {
    throw const MusicSdkException(
      'invalidResponse',
      'Invalid KuGou AES response padding',
    );
  }
  return Uint8List.sublistView(output, 0, output.length - length);
}

String _rsa(String text, {required bool padded}) {
  final size = _rsaModulus.length ~/ 2;
  final data = utf8.encode(text);
  if (data.length > size - (padded ? 11 : 0)) {
    throw const MusicSdkException(
      'invalidArgument',
      'KuGou RSA payload is too long',
    );
  }
  final List<int> block;
  if (padded) {
    final random = Random.secure();
    block = [
      0,
      2,
      ...List.generate(size - data.length - 3, (_) => random.nextInt(255) + 1),
      0,
      ...data,
    ];
  } else {
    block = [...data, ...List.filled(size - data.length, 0)];
  }
  final number = block.fold(
    BigInt.zero,
    (sum, byte) => (sum << 8) + BigInt.from(byte),
  );
  return number
      .modPow(BigInt.from(65537), BigInt.parse(_rsaModulus, radix: 16))
      .toRadixString(16)
      .padLeft(size * 2, '0');
}

final class _Gateway {
  _Gateway(this.sdk) : guid = randomHex(16).toUpperCase();
  final MusicSdk sdk;
  String guid;
  String get mid => BigInt.parse(_digest(guid), radix: 16).toString();
  String? dfid;
  String? userId;
  String? token;
  Future<void>? _registration;

  bool get signedIn => token != null && userId != null && userId != '0';

  Future<JsonObject> call(
    String path, {
    String base = _gateway,
    Map<String, String> params = const {},
    Map<String, String> extraHeaders = const {},
    JsonObject? body,
    bool post = false,
    bool bare = false,
    bool web = false,
    bool keyed = false,
    bool acceptStatusZero = false,
    String? router,
  }) async {
    await _ensureRegistered();
    final encoded = body == null ? (post ? '' : null) : jsonEncode(body);
    Future<JsonObject> request() async {
      final response = await _send(
        path,
        base: base,
        params: params,
        extraHeaders: extraHeaders,
        body: encoded,
        bare: bare,
        web: web,
        keyed: keyed,
        router: router,
      );
      return _decodeReply(
        response.bodyBytes,
        acceptStatusZero: acceptStatusZero,
        lyricsService: base == 'https://lyrics.kugou.com',
      );
    }

    try {
      return await request();
    } on MusicSdkException catch (error) {
      if (error.platformCode != 20028) rethrow;
      await _ensureRegistered(force: true);
      return request();
    }
  }

  // KuGou deletes the saved account copy by its private list ID.
  Future<void> deleteSavedList(int listId) async {
    final key = _randomKey();
    final now = '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final payload = jsonEncode({'listid': listId, 'total_ver': 0, 'type': 1});
    final sealed = _cbc(
      key,
      Uint8List.fromList(utf8.encode(payload)),
      encrypt: true,
    );
    final response = await _send(
      '/v2/delete_list',
      base: _gateway,
      router: 'cloudlist.service.kugou.com',
      params: {
        'clienttime': now,
        'key': _paramsKey(now),
        'last_area': 'gztx',
        'clientver': _clientVer,
        'appid': _appid,
        'last_time': now,
        'p': _sealKey(key).toUpperCase(),
      },
      body: base64Encode(sealed),
      contentType: 'application/x-www-form-urlencoded',
    );
    _decodeReply(_cbc(key, response.bodyBytes, encrypt: false));
  }

  String _sealKey(String key) => _rsa(
    jsonEncode({'aes': key, 'uid': userId ?? 0, 'token': token ?? ''}),
    padded: true,
  );

  String _randomKey() {
    const alphabet = '1234567890abcdefghijklmnopqrstuvwxyz';
    final random = Random.secure();
    return List.generate(
      6,
      (_) => alphabet[random.nextInt(alphabet.length)],
    ).join();
  }

  Future<void> _ensureRegistered({bool force = false}) async {
    if (_registration case final pending?) return pending;
    if (!force && dfid != null) return;
    final pending = _register();
    _registration = pending;
    try {
      await pending;
    } finally {
      _registration = null;
    }
  }

  Future<void> _register({bool retryIncomplete = true}) async {
    dfid = null;
    final report = <String, Object?>{
      'availableRamSize': 4983533568,
      'availableRomSize': 48114719,
      'availableSDSize': 48114717,
      'basebandVer': '',
      'batteryLevel': 100,
      'batteryStatus': 3,
      'brand': 'Redmi',
      'buildSerial': 'unknown',
      'device': 'marble',
      'imei': guid,
      'imsi': '',
      'manufacturer': 'Xiaomi',
      'uuid': guid,
      for (final name in [
        'accelerometer',
        'gravity',
        'gyroscope',
        'light',
        'magnetic',
        'orientation',
        'pressure',
        'step_counter',
        'temperature',
      ]) ...{name: false, '${name}Value': ''},
    };
    final key = _randomKey();
    final response = await _send(
      '/risk/v2/r_register_dev',
      base: 'https://userservice.kugou.com',
      params: {'part': '1', 'platid': '1', 'p': _sealKey(key)},
      body: base64Encode(
        _cbc(
          key,
          Uint8List.fromList(utf8.encode(jsonEncode(report))),
          encrypt: true,
        ),
      ),
      contentType: 'application/x-www-form-urlencoded',
    );
    final answer = _decodeReply(_cbc(key, response.bodyBytes, encrypt: false));
    final id = str(at(answer, 'data/dfid'));
    final success = integer(answer['status']) == 1;
    // A successful response can have empty data. Retry only this case, once,
    // sharing the pending request and retaining the original device identity.
    if (success && id == null && retryIncomplete && guid == report['uuid']) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (guid == report['uuid'] && dfid == null) {
        return _register(retryIncomplete: false);
      }
    }
    if (!success || id == null) {
      throw const MusicSdkException(
        'invalidResponse',
        'KuGou device registration did not return a dfid',
      );
    }
    dfid = id;
  }

  Future<http.Response> _send(
    String path, {
    required String base,
    required Map<String, String> params,
    Map<String, String> extraHeaders = const {},
    String? body,
    bool bare = false,
    bool web = false,
    bool keyed = false,
    String? router,
    String contentType = 'application/json',
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final fields = <String, String>{
      if (!bare) ...{
        'dfid': dfid ?? '-',
        'mid': mid,
        'uuid': '-',
        'appid': _appid,
        'clientver': _clientVer,
        'clienttime': '$now',
        if (token case final token?) 'token': token,
        if (userId case final user?) 'userid': user,
      },
      ...params,
    };
    if (keyed) {
      fields['key'] = _digest(
        '${fields['hash']}185672dd44712f60bb1736df5a377e82'
        '${fields['appid'] ?? _appid}${fields['mid'] ?? ''}${fields['userid'] ?? '0'}',
      );
    }
    fields['signature'] = _signature(fields, body ?? '', web);
    final uri = Uri.parse('$base$path').replace(queryParameters: fields);
    final headers = <String, String>{
      'user-agent': _userAgent,
      'dfid': dfid ?? '-',
      'clienttime': fields['clienttime'] ?? '$now',
      'mid': mid,
      'kg-rc': '1',
      'kg-thash': '5d816a0',
      'kg-rec': '1',
      'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
      if (router != null) 'x-router': router,
      if (body != null) 'content-type': contentType,
      ...extraHeaders,
    };
    final response = await sdk.request(
      (client) => body == null
          ? client.get(uri, headers: headers)
          : client.post(uri, headers: headers, body: body),
    );
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const MusicSdkException(
        'signedOut',
        'KuGou did not accept the session',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MusicSdkException(
        'http',
        'KuGou returned HTTP ${response.statusCode}',
      );
    }
    return response;
  }
}
