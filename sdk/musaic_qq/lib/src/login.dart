part of '../musaic_qq.dart';

// QQ Connect and WeChat translations from Folia-rust (AGPL-3.0-only).
const _ptHost = 'xui.ptlogin2.qq.com';
const _qqAppId = '716027609';
const _clientId = '100497308';
const _loginJump = 'https://graph.qq.com/oauth2.0/login_jump';
const _wxAppId = 'wx48db31d50e334801';
const _redirectUrl = 'https://y.qq.com/portal/wx_redirect.html';

Future<http.Response> _http(
  MusicSdk sdk,
  Uri uri, {
  Map<String, String> headers = const {},
  Object? body,
  int expected = 200,
}) async {
  final request = http.Request(body == null ? 'GET' : 'POST', uri)
    ..followRedirects = false
    ..headers.addAll(headers);
  switch (body) {
    case final String raw:
      request.body = raw;
    case final Map<String, String> fields:
      request.bodyFields = fields;
  }
  final response = await sdk.http
      .send(request)
      .then(http.Response.fromStream)
      .timeout(const Duration(seconds: 20));
  if (response.statusCode != expected) {
    throw MusicSdkException(
      'http',
      'QQ Music returned HTTP ${response.statusCode}',
    );
  }
  return response;
}

int _hash33(String text, int initial) {
  var value = initial;
  for (final code in text.codeUnits) {
    value = ((value * 33) + code) & 0xffffffff;
  }
  return value & 0x7fffffff;
}

String? _readCookie(http.Response response, String name, String domain) {
  final header = response.headers['set-cookie'] ?? '';
  final parts = header.split(RegExp(r',\s*(?=[\w-]+=)'));
  String? found;
  for (final cookie in parts) {
    final fields = cookie.split(';').map((value) => value.trim()).toList();
    final prefix = '$name=';
    if (!fields.first.startsWith(prefix)) continue;
    final attributes = fields.skip(1).map((value) => value.toLowerCase());
    if (!attributes.contains('domain=$domain') &&
        !attributes.contains('domain=.$domain'))
      continue;
    final value = fields.first.substring(prefix.length);
    found = _cookieValue(value) && !attributes.contains('max-age=0')
        ? value
        : null;
  }
  return found;
}

Uri _trusted(String? text, String host, String path) {
  final uri = text == null ? null : Uri.tryParse(text);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host != host ||
      uri.hasPort ||
      uri.userInfo.isNotEmpty ||
      uri.path != path ||
      uri.hasFragment) {
    throw const MusicSdkException(
      'invalidResponse',
      'QQ Connect returned an unexpected redirect',
    );
  }
  return uri;
}

String _uuid() {
  final fields = randomHex(16);
  final variant = (int.parse(fields[16], radix: 16) & 3 | 8).toRadixString(16);
  return '${fields.substring(0, 8)}-${fields.substring(8, 12)}-4${fields.substring(13, 16)}'
      '-$variant${fields.substring(17, 20)}-${fields.substring(20)}';
}

Future<(String, List<int>)> _beginQq(_Client client) async {
  await client.bootstrap(true);
  final response = await _http(
    client.sdk,
    Uri.https(_ptHost, '/ssl/ptqrshow', {
      'appid': _qqAppId,
      'e': '2',
      'l': 'M',
      's': '3',
      'd': '72',
      'v': '4',
      't': '0.${_randomDigits(8)}',
      'daid': '383',
      'pt_3rd_aid': _clientId,
      'u1': _loginJump,
    }),
  );
  final sig = _readCookie(response, 'qrsig', 'ptlogin2.qq.com');
  final png = response.bodyBytes;
  const header = [137, 80, 78, 71, 13, 10, 26, 10];
  if (sig == null ||
      png.length < header.length ||
      Iterable<int>.generate(header.length).any((i) => png[i] != header[i])) {
    throw const MusicSdkException(
      'invalidResponse',
      'QQ Connect did not return a valid QR code',
    );
  }
  return (sig, png);
}

List<String> _ptArgs(String text) {
  final matched = RegExp(
    r'^ptuiCB\((.*)\)\s*;?$',
    dotAll: true,
  ).firstMatch(text.trim());
  if (matched == null)
    throw const MusicSdkException(
      'invalidResponse',
      'Invalid QQ Connect poll response',
    );
  final quoted = RegExp(r"'((?:\\.|[^'\\])*)'");
  final values = quoted.allMatches(matched.group(1)!).map((value) {
    return value.group(1)!.replaceAllMapped(
      RegExp(r'\\(x[0-9a-fA-F]{2}|u[0-9a-fA-F]{4}|.)'),
      (escape) {
        final token = escape.group(1)!;
        if (token.length > 1)
          return String.fromCharCode(int.parse(token.substring(1), radix: 16));
        return switch (token) {
          'n' => '\n',
          'r' => '\r',
          't' => '\t',
          _ => token,
        };
      },
    );
  }).toList();
  if (values.length < 6 ||
      values.length > 7 ||
      int.tryParse(values.first) == null) {
    throw const MusicSdkException(
      'invalidResponse',
      'Invalid QQ Connect poll response',
    );
  }
  return values;
}

Future<(LoginResult, JsonObject?)> _pollQq(_Client client, String sig) async {
  final response = await _http(
    client.sdk,
    Uri.https(_ptHost, '/ssl/ptqrlogin', {
      'u1': _loginJump,
      'from_ui': '1',
      'aid': _qqAppId,
      'daid': '383',
      'pt_3rd_aid': _clientId,
      'ptqrtoken': '${_hash33(sig, 0)}',
    }),
    headers: {'cookie': 'qrsig=$sig'},
  );
  final args = _ptArgs(utf8.decode(response.bodyBytes, allowMalformed: true));
  final code = int.parse(args.first);
  switch (code) {
    case 66:
      return (const LoginResult(status: LoginStatus.waiting), null);
    case 67:
      return (const LoginResult(status: LoginStatus.scanned), null);
    case 65:
      return (const LoginResult(status: LoginStatus.expired), null);
    case 0:
      final credential = await _exchangeQq(client, args[2]);
      return (const LoginResult(status: LoginStatus.confirmed), credential);
    default:
      return (
        LoginResult(status: LoginStatus.failed, code: code, message: args[4]),
        null,
      );
  }
}

Future<JsonObject> _exchangeQq(_Client client, String signature) async {
  final checked = await _http(
    client.sdk,
    _trusted(signature, 'ssl.ptlogin2.graph.qq.com', '/check_sig'),
    expected: 302,
  );
  final jump = _trusted(
    checked.headers['location'],
    'graph.qq.com',
    '/oauth2.0/login_jump',
  );
  final values = {
    for (final name in ['p_uin', 'p_skey', 'pt_oauth_token'])
      name:
          _readCookie(checked, name, 'graph.qq.com') ??
          (throw const MusicSdkException(
            'invalidResponse',
            'QQ Connect authorization cookies are missing',
          )),
  };
  await _http(client.sdk, jump);
  final state = randomHex(16);
  final callback = Uri.parse(
    _redirectUrl,
  ).replace(queryParameters: {'login_type': '1', 'surl': 'https://y.qq.com/'});
  final authorized = await _http(
    client.sdk,
    Uri.https('graph.qq.com', '/oauth2.0/authorize'),
    headers: {
      'cookie': values.entries
          .map((field) => '${field.key}=${field.value}')
          .join('; '),
    },
    expected: 302,
    body: {
      'response_type': 'code',
      'client_id': _clientId,
      'redirect_uri': callback.toString(),
      'scope': 'get_user_info,get_app_friends',
      'state': state,
      'switch': '',
      'from_ptlogin': '1',
      'src': '1',
      'update_auth': '1',
      'openapi': '1010_1030',
      'g_tk': '${_hash33(values['p_skey']!, 5381)}',
      'auth_time': '${DateTime.now().millisecondsSinceEpoch}',
      'ui': _uuid(),
    },
  );
  final linked = _trusted(
    authorized.headers['location'],
    'y.qq.com',
    '/portal/wx_redirect.html',
  );
  final codes = linked.queryParametersAll['code'] ?? const [];
  final states = linked.queryParametersAll['state'] ?? const [];
  if (codes.length != 1 ||
      states.length != 1 ||
      states.single != state ||
      !RegExp(r'^[0-9A-F]{32}$').hasMatch(codes.single)) {
    throw const MusicSdkException(
      'invalidResponse',
      'QQ Connect callback did not match the sign-in request',
    );
  }

  final response = await _http(
    client.sdk,
    _musicu,
    headers: {'content-type': 'application/x-www-form-urlencoded'},
    body: jsonEncode({
      'comm': {'g_tk': 5381, 'platform': 'yqq', 'ct': 24, 'cv': 0},
      'req': {
        'module': 'QQConnectLogin.LoginServer',
        'method': 'QQLogin',
        'param': {'code': codes.single},
      },
    }),
  );
  return _credential(
    client._unpack(obj(jsonDecode(utf8.decode(response.bodyBytes))), 'req'),
    2,
  );
}

final _wechatToken = RegExp(r'^[a-zA-Z0-9_-]{8,128}$');

Future<(String, List<int>)> _beginWechat(_Client client) async {
  final connect = Uri.https('open.weixin.qq.com', '/connect/qrconnect');
  final response = await _http(
    client.sdk,
    connect.replace(
      queryParameters: {
        'appid': _wxAppId,
        'redirect_uri': '$_redirectUrl?login_type=2&surl=https://y.qq.com/',
        'response_type': 'code',
        'scope': 'snsapi_login',
        'state': 'STATE',
        'href':
            'https://y.qq.com/mediastyle/music_v17/src/css/popup_wechat.css#wechat_redirect',
      },
    ),
  );
  final html = utf8.decode(response.bodyBytes, allowMalformed: true);
  final uuid = RegExp(
    r'uuid=([a-zA-Z0-9_-]{8,128})(?![a-zA-Z0-9_-])',
  ).firstMatch(html)?.group(1);
  if (uuid == null)
    throw const MusicSdkException(
      'invalidResponse',
      'WeChat QR identifier is missing',
    );
  final image = await _http(
    client.sdk,
    Uri.https(connect.host, '/connect/qrcode/$uuid'),
    headers: {'referer': '$connect'},
  );
  if (image.bodyBytes.isEmpty)
    throw const MusicSdkException(
      'invalidResponse',
      'WeChat QR image is empty',
    );
  return (uuid, image.bodyBytes);
}

Future<(LoginResult, JsonObject?)> _pollWechat(
  _Client client,
  String id,
) async {
  if (!_wechatToken.hasMatch(id))
    throw const MusicSdkException(
      'invalidArgument',
      'Invalid WeChat session identifier',
    );
  final response = await _http(
    client.sdk,
    Uri.https('lp.open.weixin.qq.com', '/connect/l/qrconnect', {
      'uuid': id,
      '_': '${DateTime.now().millisecondsSinceEpoch}',
    }),
    headers: {'referer': 'https://open.weixin.qq.com/'},
  );
  final body = utf8.decode(response.bodyBytes, allowMalformed: true);
  final code = int.tryParse(
    RegExp(r'window\.wx_errcode\s*=\s*(\d+)').firstMatch(body)?.group(1) ?? '',
  );
  switch (code) {
    case 408:
      return (const LoginResult(status: LoginStatus.waiting), null);
    case 404:
      return (const LoginResult(status: LoginStatus.scanned), null);
    case 402:
      return (const LoginResult(status: LoginStatus.expired), null);
    case 405:
      final code = RegExp(
        r'''window\.wx_code\s*=\s*['"]([a-zA-Z0-9_-]{8,128})['"]''',
      ).firstMatch(body)?.group(1);
      if (code == null)
        throw const MusicSdkException(
          'invalidResponse',
          'WeChat authorization code is missing',
        );
      await client.bootstrap(true);
      final data = await client._post(
        'music.login.LoginServer',
        'Login',
        {'code': code, 'strAppid': _wxAppId},
        {...client._comm(), 'tmeLoginType': 1},
        {'user-agent': _qqAgent},
      );
      return (
        const LoginResult(status: LoginStatus.confirmed),
        _credential(data, 1),
      );
    case null:
      throw const MusicSdkException(
        'invalidResponse',
        'Malformed WeChat poll response',
      );
    default:
      return (LoginResult(status: LoginStatus.failed, code: code), null);
  }
}
