part of '../musaic_qq.dart';

// QQ Music app QR login over MQTT v5/WSS, adapted from Folia-rust (AGPL-3.0-only).
const _mqttTimeout = Duration(seconds: 20);
const _mqttMaxSize = 65536;
MusicSdkException _mqttError(String message) =>
    MusicSdkException('qqLogin', message);

List<int> _mqttString(String value) {
  final bytes = utf8.encode(value);
  if (bytes.length > 65535)
    throw _mqttError('QQ Music MQTT string is too long');
  return [bytes.length >> 8, bytes.length & 255, ...bytes];
}

List<int> _mqttLength(int length) {
  final result = <int>[];
  do {
    final digit = length & 127;
    length >>= 7;
    result.add(digit | (length > 0 ? 128 : 0));
  } while (length > 0);
  return result;
}

List<int> _mqttPacket(int type, List<int> payload) => [
  type,
  ..._mqttLength(payload.length),
  ...payload,
];
List<int> _mqttProps(List<int> props) => [
  ..._mqttLength(props.length),
  ...props,
];
List<int> _mqttUsers(Map<String, String> users) => [
  for (final pair in users.entries) ...[
    0x26,
    ..._mqttString(pair.key),
    ..._mqttString(pair.value),
  ],
];

final class _MqttReader {
  _MqttReader(this.data);
  final List<int> data;
  int offset = 0;
  int get remaining => data.length - offset;
  int byte() {
    if (remaining == 0) throw _mqttError('Truncated QQ Music MQTT packet');
    return data[offset++];
  }

  int short() => byte() * 256 + byte();
  List<int> take(int size) {
    if (size > remaining) throw _mqttError('Truncated QQ Music MQTT field');
    final start = offset;
    offset += size;
    return data.sublist(start, offset);
  }

  String string() => utf8.decode(take(short()));
  int varint() {
    var result = 0;
    for (var shift = 0; shift < 28; shift += 7) {
      final digit = byte();
      result |= (digit & 127) << shift;
      if (digit < 128) return result;
    }
    throw _mqttError('Invalid QQ Music MQTT length');
  }

  ({Map<String, String> user, String? reference}) properties() {
    final reader = _MqttReader(take(varint()));
    final values = <String, String>{};
    String? reference;
    while (reader.remaining > 0) {
      switch (reader.byte()) {
        case 0x26:
          final key = reader.string();
          final value = reader.string();
          values.putIfAbsent(key, () => value);
        case 0x1c:
          reference = reader.string();
        case 0x01 || 0x17 || 0x19 || 0x24 || 0x25 || 0x28 || 0x29 || 0x2a:
          reader.take(1);
        case 0x13 || 0x21 || 0x22 || 0x23:
          reader.take(2);
        case 0x02 || 0x11 || 0x18 || 0x27:
          reader.take(4);
        case 0x0b:
          reader.varint();
        case 0x03 || 0x08 || 0x12 || 0x15 || 0x1a || 0x1f:
          reader.string();
        case 0x09 || 0x16:
          reader.take(reader.short());
        default:
          throw _mqttError('Unexpected QQ Music MQTT property');
      }
    }
    return (user: values, reference: reference);
  }
}

final class _MqttSocket {
  _MqttSocket(this.socket) : stream = StreamIterator(socket);
  final WebSocket socket;
  final StreamIterator<dynamic> stream;
  final List<int> pending = [];
  bool closed = false;

  void send(List<int> packet) => socket.add(packet);

  Future<(int, List<int>)> next() async {
    while (!closed) {
      var size = 0;
      for (var i = 1; i < pending.length && i <= 4; i++) {
        final digit = pending[i];
        size |= (digit & 127) << ((i - 1) * 7);
        if (size > _mqttMaxSize || (i == 4 && digit >= 128))
          throw _mqttError('Invalid QQ Music MQTT packet size');
        if (digit >= 128) continue;
        if (pending.length >= i + 1 + size) {
          final kind = pending.first;
          final body = pending.sublist(i + 1, i + 1 + size);
          pending.removeRange(0, i + 1 + size);
          return (kind, body);
        }
        break;
      }
      if (!await stream.moveNext()) break;
      final bytes = stream.current;
      if (bytes is! List<int> || bytes.length + pending.length > _mqttMaxSize) {
        throw _mqttError('Invalid QQ Music MQTT message');
      }
      pending.addAll(bytes);
    }
    throw _mqttError('QQ Music app QR socket disconnected');
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    unawaited(socket.close().catchError((Object _) {}));
    await stream.cancel();
  }

  static Future<_MqttSocket> connect(String id) async {
    var path = '/ws/handshake';
    for (var attempt = 0; attempt <= 3; attempt++) {
      // Follow the MQTT server reference on the original WSS origin only.
      final uri = Uri(scheme: 'wss', host: 'mu.y.qq.com', path: path);
      final connection = WebSocket.connect(uri.toString(), protocols: ['mqtt']);
      final socket = await connection.timeout(
        _mqttTimeout,
        onTimeout: () {
          unawaited(
            connection.then(
              (lateSocket) => lateSocket.close(),
              onError: (Object _) {},
            ),
          );
          throw _mqttError('QQ Music app QR socket timed out');
        },
      );
      final session = _MqttSocket(socket);
      var accepted = false;
      try {
        session.send(
          _mqttPacket(0x10, [
            ..._mqttString('MQTT'),
            5,
            2,
            0,
            45,
            ..._mqttProps([
              0x15,
              ..._mqttString('pass'),
              ..._mqttUsers({
                'tmeAppID': 'qqmusic',
                'business': 'management',
                'hashTag': id,
                'clientTag': 'management.user',
                'userID': id,
              }),
            ]),
            ..._mqttString(
              '${DateTime.now().millisecondsSinceEpoch}${_randomDigits(4)}',
            ),
          ]),
        );
        final (kind, data) = await session.next().timeout(_mqttTimeout);
        if (kind != 0x20) throw _mqttError('QQ Music app QR expected CONNACK');
        final reader = _MqttReader(data);
        reader.byte();
        final code = reader.byte();
        final props = reader.properties();
        if (code == 0) {
          accepted = true;
          return session;
        }
        final target = props.reference;
        if (attempt == 3 ||
            (code != 0x9c && code != 0x9d) ||
            target == null ||
            !RegExp(r'^[a-zA-Z0-9_.:-]{1,256}$').hasMatch(target)) {
          throw _mqttError(
            'QQ Music app QR broker rejected connection ($code)',
          );
        }
        final lastSlash = path.lastIndexOf('/');
        path = path.substring(lastSlash + 1).contains(':')
            ? '${path.substring(0, lastSlash)}/$target'
            : '$path/$target';
      } finally {
        if (!accepted) await session.close();
      }
    }
    throw _mqttError('QQ Music app QR exceeded redirect limit');
  }
}

final class _AppChannel {
  _AppChannel(this.socket, this.topic);
  final _MqttSocket socket;
  final String topic;
  LoginResult status = const LoginResult(status: LoginStatus.waiting);
  JsonObject? authorization;
  Timer? ping;
  Timer? expiry;

  static Future<_AppChannel> open(String id, Duration lifetime) async {
    final socket = await _MqttSocket.connect(id);
    final channel = _AppChannel(socket, 'management.qrcode_login/$id');
    try {
      await channel._subscribe().timeout(_mqttTimeout);
    } catch (_) {
      await channel.close();
      rethrow;
    }
    channel.ping = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!socket.closed) socket.send(const [0xc0, 0]);
    });
    channel.expiry = Timer(lifetime, () {
      if (channel.authorization == null)
        channel.status = const LoginResult(status: LoginStatus.expired);
      unawaited(channel.close());
    });
    unawaited(channel._listen());
    return channel;
  }

  Future<void> _subscribe() async {
    socket.send(
      _mqttPacket(0x82, [
        0,
        1,
        ..._mqttProps(
          _mqttUsers({'authorization': 'tmelogin', 'pubsub': 'unicast'}),
        ),
        ..._mqttString(topic),
        0,
      ]),
    );
    while (true) {
      final (kind, data) = await socket.next();
      if (kind == 0x90) {
        final reader = _MqttReader(data);
        final id = reader.short();
        reader.properties();
        if (id == 1 && reader.byte() == 0 && reader.remaining == 0) return;
        throw _mqttError('QQ Music app QR subscription was rejected');
      }
      _accept(kind, data);
    }
  }

  Future<void> _listen() async {
    try {
      while (!socket.closed) {
        if (authorization != null ||
            status.status == LoginStatus.expired ||
            status.status == LoginStatus.failed) {
          await close();
          return;
        }
        final (kind, data) = await socket.next();
        _accept(kind, data);
      }
    } catch (_) {
      if (socket.closed) return;
      status = const LoginResult(
        status: LoginStatus.failed,
        message: 'QQ Music app QR socket disconnected',
      );
      await close();
    }
  }

  void _accept(int kind, List<int> data) {
    if (kind == 0xe0) throw _mqttError('QQ Music app QR broker disconnected');
    if (kind >> 4 != 3) return;
    final reader = _MqttReader(data);
    if (reader.string() != topic)
      throw _mqttError('QQ Music app QR event topic did not match');
    final qos = (kind >> 1) & 3;
    if (qos == 1) {
      final id = reader.short();
      socket.send([0x40, 2, id >> 8, id & 255]);
    } else if (qos != 0) {
      throw _mqttError('QQ Music app QR event uses unexpected QoS');
    }
    switch (reader.properties().user['type']) {
      case 'scanned':
        status = const LoginResult(status: LoginStatus.scanned);
      case 'cookies':
        final payload = obj(
          jsonDecode(utf8.decode(reader.take(reader.remaining))),
        );
        if (payload.isEmpty)
          throw _mqttError('QQ Music app QR confirmation is invalid');
        authorization = payload;
      case 'timeout':
        status = const LoginResult(status: LoginStatus.expired);
      case 'canceled' || 'loginFailed':
        status = const LoginResult(status: LoginStatus.failed);
      default:
        break;
    }
  }

  Future<void> close() async {
    expiry?.cancel();
    ping?.cancel();
    await socket.close();
  }
}

Future<(String, List<int>, _AppChannel)> _beginApp(_Client client) async {
  await client.bootstrap(true);
  final data = await client._post(
    'music.login.LoginServer',
    'CreateQRCode',
    {'tmeAppID': 'qqmusic', 'ct': 11, 'cv': 14090008},
    {...client._comm(), 'ct': 23, 'cv': 0},
    {'user-agent': _qqAgent},
  );
  final id = str(data['qrcodeID']);
  final encoded = str(data['qrcode']);
  if (id == null || id.length > 512 || encoded == null)
    throw _mqttError('QQ Music app QR data is missing');
  final image = base64Decode(encoded.split(',').last);
  const png = [137, 80, 78, 71, 13, 10, 26, 10];
  if (image.length < png.length ||
      Iterable<int>.generate(png.length).any((i) => image[i] != png[i])) {
    throw _mqttError('Invalid QQ Music app QR image');
  }
  final remaining = (integer(data['expiresIn']) ?? 180).clamp(1, 180);
  return (id, image, await _AppChannel.open(id, Duration(seconds: remaining)));
}

Future<JsonObject> _finishApp(
  _Client client,
  String id,
  JsonObject authorization,
) async {
  final user = str(at(authorization, 'cookies/qqmusic_uin/value'));
  final numeric = user == null ? null : int.tryParse(user);
  final token = str(at(authorization, 'cookies/qqmusic_key/value'));
  if (numeric == null ||
      numeric <= 0 ||
      token == null ||
      !_cookieValue(token)) {
    throw _mqttError('Invalid QQ Music app QR credential');
  }
  final type = str(at(authorization, 'cookies/tmeLoginType/value')) == '1'
      ? 1
      : 6;
  JsonObject data;
  try {
    data = await client._post(
      'music.login.LoginServer',
      'Login',
      {'musicid': numeric, 'qrCodeID': id, 'token': token},
      {...client._comm(), 'tmeLoginType': 6},
      {'user-agent': _qqAgent},
    );
  } on MusicSdkException {
    // The Folia provider validates the credential pushed through MQTT if the exchange fails.
    final direct = <String, Object?>{
      'musicid': user,
      'musickey': token,
      'login_type': type,
    };
    await client._post(
      'music.UserInfo.userInfoServer',
      'GetLoginUserInfo',
      {},
      client._comm(direct),
      {
        'user-agent': _qqAgent,
        'cookie':
            'uin=$user; qqmusic_uin=$user; qm_keyst=$token; qqmusic_key=$token',
      },
      authenticated: true,
    );
    return direct;
  }
  final loginType = integer(data['loginType']) ?? type;
  if (!const [1, 2, 6].contains(loginType))
    throw _mqttError('Invalid QQ Music app login type');
  return _credential({...data, 'loginType': loginType}, loginType);
}
