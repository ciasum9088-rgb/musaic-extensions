part of '../musaic_qq.dart';

// Musicu and QIMEI requests translated from Folia-rust (AGPL-3.0-only).
final _musicu = Uri.https('u.y.qq.com', '/cgi-bin/musicu.fcg');
const _qqAgent = 'QQMusic 14090008(android 10)';
const _channel = '10003505';
const _appKey = '0AND0HD6FE4HY80F';
const _qimeiKey =
    'c4231830a2eb5fc2827170641e79d80fec51bda9a22e4b4ab37d1f205a4ae44d928cda25879f66a3429051663312a127faf8a246bdaaf63918417e90d7c95b5908aa6a2d0f852e4a6770294a548ac1c2fe8f1f252fb826f4ac86ab9a00e7ce47d002a56e7c4b51eb889acc60ca6adbc9f72e81f4d31b1dd7464805264530ab1d';

String _randomDigits(int count) {
  final random = Random.secure();
  return List.generate(count, (_) => random.nextInt(10)).join();
}

String _imei() {
  final digits = _randomDigits(
    14,
  ).codeUnits.map((digit) => digit - 48).toList();
  var checksum = 0;
  for (var i = 0; i < digits.length; i++) {
    final digit = i.isOdd ? digits[i] * 2 : digits[i];
    checksum += digit > 9 ? digit - 9 : digit;
  }
  return '${digits.join()}${(10 - checksum % 10) % 10}';
}

String _digest(String value) => md5.convert(utf8.encode(value)).toString();

String? _text(Object? value, List<String> keys) {
  final row = obj(value);
  for (final key in keys) {
    if (str(row[key]) case final text?) return text;
  }
  return null;
}

JsonObject _credential(Object? data, int type) {
  var id = str(obj(data)['str_musicid']);
  if (id == null || id == '0') id = str(obj(data)['musicid']);
  final token = _text(data, ['musickey']);
  final givenType = integer(obj(data)['loginType']) ?? (type == 1 ? 1 : null);
  if (id == null ||
      id == '0' ||
      !RegExp(r'^\d+$').hasMatch(id) ||
      token == null ||
      !_cookieValue(token) ||
      givenType != type) {
    throw const MusicSdkException(
      'invalidResponse',
      'QQ Music returned invalid credentials',
    );
  }
  return {
    'musicid': id,
    'musickey': token,
    'login_type': type,
    'encrypt_uin': _text(data, ['encryptUin']),
  };
}

bool _cookieValue(String value) =>
    value.isNotEmpty &&
    value.length <= 512 &&
    RegExp(r'^[\x21-\x7e]+$').hasMatch(value) &&
    !RegExp(r'''[";,\\]''').hasMatch(value);

final class _Client {
  _Client(this.sdk);
  final MusicSdk sdk;
  JsonObject device = {
    'display': 'QMAPI.${_randomDigits(6)}.001',
    'fingerprint':
        'xiaomi/iarim/sagit:10/eomam.200122.001/${_randomDigits(7)}:user/release-keys',
    'proc_version':
        'Linux 5.4.0-54-generic-${randomHex(4)} (android-build@google.com)',
    'imei': _imei(),
    'android_id': randomHex(8),
    'open_udid': randomHex(16),
  };
  JsonObject? credential;
  ({JsonObject device, Future<void> request})? _bootstrapInFlight;

  String get user => str(credential?['musicid']) ?? '';
  String get cookie {
    final token = str(credential?['musickey']) ?? '';
    return 'uin=$user; qqmusic_uin=$user; qm_keyst=$token; qqmusic_key=$token';
  }

  JsonObject _comm([JsonObject? auth]) => {
    'ct': 11,
    'cv': 14090008,
    'v': 14090008,
    'chid': _channel,
    'tmeAppID': 'qqmusic',
    'QIMEI': device['qimei'] ?? '',
    'QIMEI36': device['qimei36'] ?? '',
    'OpenUDID': device['open_udid'],
    'udid': device['open_udid'],
    'OpenUDID2': device['open_udid'],
    'aid': device['android_id'],
    'os_ver': '10',
    'phonetype': 'MI 6',
    'devicelevel': '29',
    'newdevicelevel': '29',
    'rom': device['fingerprint'],
    if (device['session_uid'] case final uid?) 'uid': uid,
    if (device['session_sid'] case final sid?) 'sid': sid,
    if (auth != null) ...{
      'qq': auth['musicid'],
      'authst': auth['musickey'],
      'tmeLoginType': auth['login_type'],
    },
  };

  Future<JsonObject> call(
    String module,
    String method,
    JsonObject param, {
    bool signedIn = false,
    bool lite = false,
    bool detailedLite = false,
  }) async {
    if (signedIn) {
      final auth = credential;
      if (auth == null)
        throw const MusicSdkException('signedOut', 'QQ Music requires sign-in');
      await bootstrap(false);
      _requireSameAccount(auth);
      return _post(module, method, param, _comm(auth), {
        'user-agent': _qqAgent,
        'cookie': cookie,
      }, authenticated: true);
    }
    if (lite || detailedLite) {
      return _post(
        module,
        method,
        param,
        {
          'ct': 11,
          'cv': '1003006',
          'v': '1003006',
          'tmeAppID': 'qqmusiclight',
          'nettype': 'NETWORK_WIFI',
          'udid': '0',
          'uid': '0',
          if (detailedLite) ...{
            'os_ver': '15',
            'phonetype': '24122RKC7C',
            'rom':
                'Redmi/miro/miro:15/AE3A.240806.005/OS2.0.102.0.VOMCNXM:user/release-keys',
          },
        },
        {'cookie': 'tmeLoginType=-1', 'user-agent': 'okhttp/3.14.9'},
        slot: detailedLite ? 'request' : 'req_0',
      );
    }
    return _post(module, method, param, {'ct': 24, 'cv': 0}, const {});
  }

  void _requireSameAccount(JsonObject auth) {
    if (!identical(credential, auth)) {
      throw const MusicSdkException('signedOut', 'QQ Music session changed');
    }
  }

  Future<JsonObject> _post(
    String module,
    String method,
    JsonObject param,
    JsonObject comm,
    Map<String, String> headers, {
    String slot = 'req_0',
    bool authenticated = false,
  }) async {
    final reply = obj(
      await sdk.postJson(_musicu, {
        'comm': comm,
        slot: {'module': module, 'method': method, 'param': param},
      }, headers: headers),
    );
    return _unpack(reply, slot, authenticated: authenticated);
  }

  JsonObject _unpack(
    JsonObject reply,
    String slot, {
    bool authenticated = false,
  }) {
    final outer = integer(reply['code']);
    final inner = integer(at(reply, '$slot/code'));
    final error = outer == 0 ? inner : outer;
    if (error != 0) {
      if (authenticated && const [1000, 104401, 104400].contains(error)) {
        throw const MusicSdkException(
          'signedOut',
          'QQ Music refused the stored session',
        );
      }
      throw platformError(error);
    }
    return obj(at(reply, '$slot/data'));
  }

  Future<void> bootstrap(bool forceSession) async {
    final activeDevice = device;
    if (_bootstrapInFlight case final inFlight?
        when identical(inFlight.device, activeDevice)) {
      return inFlight.request;
    }
    final pending = _bootstrap(activeDevice, forceSession);
    _bootstrapInFlight = (device: activeDevice, request: pending);
    try {
      await pending;
    } finally {
      if (identical(_bootstrapInFlight?.request, pending)) {
        _bootstrapInFlight = null;
      }
    }
  }

  Future<void> _bootstrap(JsonObject activeDevice, bool forceSession) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final savedAt = integer(activeDevice['qimei_saved_at']) ?? 0;
    if (activeDevice['qimei'] == null ||
        activeDevice['qimei36'] == null ||
        now - savedAt >= 86400) {
      final (q16, q36) = await _requestQimei(now);
      if (!identical(activeDevice, device)) {
        throw const MusicSdkException('signedOut', 'QQ Music session changed');
      }
      activeDevice.addAll({
        'qimei': q16,
        'qimei36': q36,
        'qimei_saved_at': now,
      });
    }
    if (forceSession ||
        activeDevice['session_uid'] == null ||
        activeDevice['session_sid'] == null) {
      final data = await _post(
        'music.getSession.session',
        'GetSession',
        {'uid': activeDevice['session_uid'] ?? '', 'vkey': 0, 'caller': 0},
        _comm(),
        {'user-agent': _qqAgent},
      );
      final uid = str(at(data, 'session/uid'));
      final sid = str(at(data, 'session/sid'));
      if (uid == null || sid == null) {
        throw const MusicSdkException(
          'invalidResponse',
          'QQ Music session is missing uid/sid',
        );
      }
      if (!identical(activeDevice, device)) {
        throw const MusicSdkException('signedOut', 'QQ Music session changed');
      }
      activeDevice.addAll({'session_uid': uid, 'session_sid': sid});
    }
  }

  Future<(String, String)> _requestQimei(int now) async {
    final key = randomHex(8);
    final nonce = randomHex(8);
    final sealed = base64Encode(_sealQimeiKey(ascii.encode(key)));
    final params = base64Encode(
      _encryptQimei(key, jsonEncode(_deviceReport(now))),
    );
    const extra = '{"appKey":"$_appKey"}';
    final signed = _digest(
      '$sealed$params${now * 1000}${nonce}ZdJqM15EeO2zWc08$extra',
    );
    final reply = obj(
      await sdk.postJson(
        Uri.https('api.tencentmusic.com', '/tme/trpc/proxy'),
        {
          'app': 0,
          'os': 1,
          'qimeiParams': {
            'key': sealed,
            'params': params,
            'time': '$now',
            'nonce': nonce,
            'sign': signed,
            'extra': extra,
          },
        },
        headers: {
          'method': 'GetQimei',
          'service': 'trpc.tme_datasvr.qimeiproxy.QimeiProxy',
          'appid': 'qimei_qq_android',
          'user-agent': 'QQMusic',
          'timestamp': '$now',
          'sign': _digest(
            'qimei_qq_androidpzAuCmaFAaFaHrdakPjLIEqKrGnSOOvH$now',
          ),
        },
      ),
    );
    final raw = reply['data'];
    final data = raw is String ? jsonDecode(raw) : raw;
    final q16 = str(at(data, 'data/q16'));
    final q36 = str(at(data, 'data/q36'));
    if (q16 == null || q36 == null)
      throw platformError(integer(reply['code']), 'QQ Music QIMEI was refused');
    return (q16, q36);
  }

  JsonObject _deviceReport(int now) {
    final random = Random.secure();
    final datetime = DateTime.fromMillisecondsSinceEpoch(
      now * 1000,
      isUtc: true,
    );
    final start = datetime.subtract(Duration(seconds: random.nextInt(14401)));
    final month = datetime.toIso8601String().substring(0, 7);
    final dated = '$month-01${_randomDigits(6)}.${_randomDigits(9)}';
    const datedKeys = {
      1,
      2,
      13,
      14,
      17,
      18,
      21,
      22,
      25,
      26,
      29,
      30,
      33,
      34,
      37,
      38,
    };
    final beacon = [
      for (var i = 1; i <= 40; i++)
        'k$i:${datedKeys.contains(i) ? dated : switch (i) {
                3 => '0000000000000000',
                4 => randomHex(8).replaceAll('0', '1'),
                _ => random.nextInt(10000),
              }};',
    ].join();
    return {
      'androidId': device['android_id'],
      'platformId': 1,
      'appKey': _appKey,
      'appVersion': '14.9.0.8',
      'beaconIdSrc': beacon,
      'brand': 'Xiaomi',
      'channelId': _channel,
      'cid': '',
      'imei': device['imei'],
      'imsi': '',
      'mac': '',
      'model': 'MI 6',
      'networkType': 'unknown',
      'oaid': '',
      'osVersion': 'Android 10,level 29',
      'qimei': '',
      'qimei36': '',
      'sdkVersion': '1.2.13.6',
      'targetSdkVersion': '33',
      'audit': '',
      'userId': '{}',
      'packageId': 'com.tencent.qqmusic',
      'deviceType': 'Phone',
      'sdkName': '',
      'reserved': jsonEncode({
        'harmony': '0',
        'clone': '0',
        'containe': '',
        'oz': 'UhYmelwouA+V2nPWbOvLTgN2/m8jwGB+yUB5v9tysQg=',
        'oo': 'Xecjt+9S1+f8Pz2VLSxgpw==',
        'kelong': '0',
        'uptimes': start
            .toIso8601String()
            .substring(0, 19)
            .replaceFirst('T', ' '),
        'multiUser': '0',
        'bod': 'Xiaomi',
        'dv': 'sagit',
        'firstLevel': '',
        'manufact': 'Xiaomi',
        'name': 'MI 6',
        'host': 'se.infra',
        'kernel': device['proc_version'],
      }),
    };
  }

  Future<JsonObject> legacy(String path, Map<String, String> params) async {
    final reply = await _http(
      sdk,
      Uri.https('c.y.qq.com', path, params),
      headers: {
        'referer': 'https://c.y.qq.com/',
        if (credential != null) 'cookie': cookie,
      },
    );
    final raw = utf8.decode(reply.bodyBytes).trim();
    final text = !raw.startsWith('{') && raw.endsWith(')') && raw.contains('(')
        ? raw.substring(raw.indexOf('(') + 1, raw.length - 1)
        : raw;
    return obj(jsonDecode(text));
  }

  Future<JsonObject> guestVkey(String filename, String mid) async {
    final params = {
      'req_0': {
        'module': 'vkey.GetVkeyServer',
        'method': 'CgiGetVkey',
        'param': {
          'filename': [filename],
          'guid': '1429839143',
          'songmid': [mid],
          'songtype': [0],
          'uin': '0',
          'loginflag': 1,
          'platform': '20',
        },
      },
      'loginUin': '0',
      'comm': {'uin': '0', 'format': 'json', 'ct': 24, 'cv': 0},
    };
    final reply = await sdk.getJson(
      _musicu.replace(
        queryParameters: {
          'format': 'json',
          'sign': 'zzannc1o6o9b4i971602f3554385022046ab796512b7012',
          'data': jsonEncode(params),
        },
      ),
      headers: {'referer': 'https://y.qq.com/portal/player.html'},
    );
    return obj(at(reply, 'req_0/data'));
  }
}

List<int> _sealQimeiKey(List<int> bytes) {
  final size = _qimeiKey.length ~/ 2;
  final random = Random.secure();
  final data = [
    0,
    2,
    ...List.generate(size - bytes.length - 3, (_) => 1 + random.nextInt(255)),
    0,
    ...bytes,
  ];
  final number = data.fold(
    BigInt.zero,
    (acc, byte) => (acc << 8) | BigInt.from(byte),
  );
  final hex = number
      .modPow(BigInt.from(65537), BigInt.parse(_qimeiKey, radix: 16))
      .toRadixString(16)
      .padLeft(size * 2, '0');
  return [
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
}

List<int> _encryptQimei(String key, String text) {
  final secret = Uint8List.fromList(ascii.encode(key));
  final data = utf8.encode(text);
  final pad = 16 - data.length % 16;
  final input = Uint8List.fromList([...data, ...List.filled(pad, pad)]);
  final cipher = CBCBlockCipher(AESEngine())
    ..init(true, ParametersWithIV(KeyParameter(secret), secret));
  final output = Uint8List(input.length);
  for (var offset = 0; offset < input.length; offset += 16) {
    cipher.processBlock(input, offset, output, offset);
  }
  return output;
}
