part of '../musaic_qishui.dart';

class _QrAttempt {
  _QrAttempt(this.key);
  final String key;
  final DateTime expires = DateTime.now().add(const Duration(minutes: 10));
  Future<LoginResult>? request;
}

class _GuardCredential {
  const _GuardCredential({
    required this.key,
    required this.ticket,
    required this.certificate,
    required this.signature,
    required this.accessCode,
    required this.openId,
    required this.expiresAt,
    this.userId,
    this.nickname,
    this.avatarUrl,
  });

  factory _GuardCredential.fromJson(JsonObject data) {
    final key = BigInt.tryParse(str(data['guard_key']) ?? '', radix: 16);
    if (key == null || key <= BigInt.zero || key >= _curve.n) {
      throw const MusicSdkException('session', 'Invalid Qishui guard key');
    }
    return _GuardCredential(
      key: key,
      ticket: _required(data['ticket'], 'Qishui ticket'),
      certificate: _required(data['guard_cert'], 'Qishui guard certificate'),
      signature: _required(
        data['guard_ts_sign'],
        'Qishui guard timestamp signature',
      ),
      accessCode: _required(data['access_code'], 'Qishui access code'),
      openId: str(data['open_id']) ?? '',
      expiresAt: integer(data['expires_at']) ?? 0,
      userId: str(data['user_id']),
      nickname: str(data['nickname']),
      avatarUrl: str(data['avatar_url']),
    );
  }

  final BigInt key;
  final String ticket;
  final String certificate;
  final String signature;
  final String accessCode;
  final String openId;
  final int expiresAt;
  final String? userId;
  final String? nickname;
  final String? avatarUrl;

  _GuardCredential withAccount(Account account) => _GuardCredential(
    key: key,
    ticket: ticket,
    certificate: certificate,
    signature: signature,
    accessCode: accessCode,
    openId: openId,
    expiresAt: expiresAt,
    userId: account.id,
    nickname: account.nickname,
    avatarUrl: account.avatarUrl,
  );

  JsonObject toJson() => {
    'guard_key': key.toRadixString(16),
    'ticket': ticket,
    'guard_cert': certificate,
    'guard_ts_sign': signature,
    'access_code': accessCode,
    'open_id': openId,
    'expires_at': expiresAt,
    'user_id': userId,
    'nickname': nickname,
    'avatar_url': avatarUrl,
  };

  Map<String, String> headers(String path, int timestamp) {
    final content = 'ticket=$ticket&path=$_prefix$path&timestamp=$timestamp';
    final requestSignature = _sign(key, utf8.encode(content));
    final proof = {
      'ts_sign': signature,
      'req_content': 'ticket,path,timestamp',
      'req_sign': base64Encode(requestSignature),
      'timestamp': timestamp,
    };
    return {
      'access-token': ticket,
      'bd-ticket-guard-version': '1',
      'bd-ticket-guard-client-cert': certificate,
      'bd-ticket-guard-client-data': base64Encode(
        utf8.encode(jsonEncode(proof)),
      ),
    };
  }
}

final _curve = ECCurve_secp256r1();

({BigInt key, String csr}) _newGuard() {
  final random = Random.secure();
  final entropy = Uint8List.fromList(
    List.generate(32, (_) => random.nextInt(256)),
  );
  final rng = FortunaRandom()..seed(KeyParameter(entropy));
  final generator = ECKeyGenerator()
    ..init(ParametersWithRandom(ECKeyGeneratorParameters(_curve), rng));
  final pair = generator.generateKeyPair();
  final privateKey = pair.privateKey;
  final publicKey = pair.publicKey;
  final key = privateKey.d!;
  final publicBytes = publicKey.Q!.getEncoded(false);
  final spki = _der(0x30, [
    _der(0x30, [
      _der(0x06, const [
        [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01],
      ]),
      _der(0x06, const [
        [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07],
      ]),
    ]),
    _der(0x03, [
      const [0],
      publicBytes,
    ]),
  ]);
  final subject = _der(0x30, [
    for (final (name, value) in [(3, 'bd-ticket-guard'), (11, ''), (10, '')])
      _der(0x31, [
        _der(0x30, [
          _der(0x06, [
            [0x55, 0x04, name],
          ]),
          _der(0x0c, [utf8.encode(value)]),
        ]),
      ]),
  ]);
  final requestInfo = _der(0x30, [
    _der(0x02, const [
      [0],
    ]),
    subject,
    spki,
    _der(0xa0, const []),
  ]);
  final algorithm = _der(0x30, [
    _der(0x06, const [
      [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02],
    ]),
  ]);
  final signed = _sign(key, requestInfo);
  final request = base64Encode(
    _der(0x30, [
      requestInfo,
      algorithm,
      _der(0x03, [
        const [0],
        signed,
      ]),
    ]),
  );
  final pem = StringBuffer('-----BEGIN CERTIFICATE REQUEST-----\n');
  for (var start = 0; start < request.length; start += 64) {
    pem.writeln(request.substring(start, min(start + 64, request.length)));
  }
  pem.write('-----END CERTIFICATE REQUEST-----\n');
  return (key: key, csr: base64Encode(utf8.encode(pem.toString())));
}

Uint8List _sign(BigInt key, List<int> input) {
  final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64));
  signer.init(true, PrivateKeyParameter(ECPrivateKey(key, _curve)));
  final result =
      signer.generateSignature(Uint8List.fromList(input)) as ECSignature;
  return _der(0x30, [
    _der(0x02, [_integerBytes(result.r)]),
    _der(0x02, [_integerBytes(result.s)]),
  ]);
}

List<int> _integerBytes(BigInt number) {
  final bytes = <int>[];
  var remaining = number;
  while (remaining > BigInt.zero) {
    bytes.add((remaining & BigInt.from(255)).toInt());
    remaining >>= 8;
  }
  if (bytes.isEmpty || bytes.last >= 128) bytes.add(0);
  return bytes.reversed.toList();
}

Uint8List _der(int tag, List<List<int>> parts) {
  final length = parts.fold(0, (count, element) => count + element.length);
  return Uint8List.fromList([
    tag,
    if (length < 128)
      length
    else if (length < 256) ...[
      0x81,
      length,
    ] else ...[
      0x82,
      length >> 8,
      length & 255,
    ],
    for (final part in parts) ...part,
  ]);
}

int _expiry(Object? raw) {
  final value = integer(raw) ?? 0;
  final now = DateTime.now().millisecondsSinceEpoch;
  if (value > 1000000000000) return value;
  if (value > 1000000000) return value * 1000;
  return now + (value > 0 ? value : 21600) * 1000;
}
