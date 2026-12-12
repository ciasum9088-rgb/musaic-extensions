// NCBL v3 framing follows Folia's NetEase provider and the MIT-licensed
// api-enhanced/util/ncbl.js. See ../../LICENSE-NCBL and ../../NOTICE-NCBL.

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:musaic_sdk/musaic_sdk.dart';

const _chunkSize = 0x8000;
final _modulus = BigInt.parse(
  'fd90bd466ff9bc8a3fec2fbcf263b90d5c564879fa5d7aab89b31c1d5cb4139d',
  radix: 16,
);
final _exponent = BigInt.from(65537);

/// Encodes one NetEase listening log with its protocol-defined NCBL v3 framing.
Uint8List encodeNcbl(List<int> metadata, List<int> log, Random random) {
  if (metadata.length > 0xffff - 74) {
    throw const MusicSdkException(
      'invalidArgument',
      'NetEase report metadata is too large',
    );
  }
  final key = _randomBytes(random, 32);
  key[0] = min(key[0], 0xa2);
  final uuid = _randomBytes(random, 16);
  uuid[6] = (uuid[6] & 0x0f) | 0x40;
  uuid[8] = (uuid[8] & 0x3f) | 0x80;
  final sequence = random.nextInt(0x10000);

  final wrapped = _wrappedKey(key);
  final compressed = Uint8List.fromList(gzip.encode(log));
  final chunks = (compressed.length + _chunkSize - 1) ~/ _chunkSize;
  final counter = ByteData.sublistView(uuid).getUint32(12, Endian.little) >>> 2;
  final nonce = Uint8List.sublistView(uuid, 0, 12);
  final output = BytesBuilder(copy: false);

  output
    ..add(ascii.encode('NCBL'))
    ..add(_u32(3))
    ..add(_u16(metadata.length + 74))
    ..add(uuid)
    ..add(wrapped)
    ..add(_u32(sequence))
    ..add(_u32(sequence + chunks - 1))
    ..add(_u32(compressed.length + chunks * 6))
    ..add(_u16(0x4343))
    ..add(_u16(metadata.length))
    ..add(_encrypt(metadata, wrapped, nonce, counter));

  for (var index = 0; index < chunks; index++) {
    final begin = index * _chunkSize;
    final end = min(begin + _chunkSize, compressed.length);
    final chunk = Uint8List.sublistView(compressed, begin, end);
    output
      ..add(_u16(chunk.length))
      ..add(_u32(sequence + index))
      ..add(_encrypt(chunk, key, nonce, counter));
  }
  return output.takeBytes();
}

Uint8List _randomBytes(Random random, int count) =>
    Uint8List.fromList(List.generate(count, (_) => random.nextInt(256)));

Uint8List _wrappedKey(Uint8List key) {
  var value = BigInt.zero;
  for (final byte in key) {
    value = (value << 8) | BigInt.from(byte);
  }
  var wrapped = value.modPow(_exponent, _modulus);
  final result = Uint8List(32);
  final mask = BigInt.from(0xff);
  for (var index = result.length - 1; index >= 0; index--) {
    result[index] = (wrapped & mask).toInt();
    wrapped >>= 8;
  }
  return result;
}

/// RFC 8439 ChaCha20 with NCBL's initial block counter. Pointy Castle's
/// ChaCha7539Engine starts at zero and cannot initialize at this counter.
Uint8List _encrypt(
  List<int> input,
  Uint8List key,
  Uint8List nonce,
  int counter,
) {
  final keyData = ByteData.sublistView(key);
  final nonceData = ByteData.sublistView(nonce);
  final state = [
    0x61707865,
    0x3320646e,
    0x79622d32,
    0x6b206574,
    for (var i = 0; i < 32; i += 4) keyData.getUint32(i, Endian.little),
    counter,
    for (var i = 0; i < 12; i += 4) nonceData.getUint32(i, Endian.little),
  ];
  final output = Uint8List(input.length);
  final stream = Uint8List(64);
  final words = ByteData.sublistView(stream);
  for (var offset = 0; offset < input.length; offset += stream.length) {
    final block = List<int>.of(state);
    for (var round = 0; round < 10; round++) {
      _quarterRound(block, 0, 4, 8, 12);
      _quarterRound(block, 1, 5, 9, 13);
      _quarterRound(block, 2, 6, 10, 14);
      _quarterRound(block, 3, 7, 11, 15);
      _quarterRound(block, 0, 5, 10, 15);
      _quarterRound(block, 1, 6, 11, 12);
      _quarterRound(block, 2, 7, 8, 13);
      _quarterRound(block, 3, 4, 9, 14);
    }
    for (var word = 0; word < block.length; word++) {
      words.setUint32(
        word * 4,
        _add32(block[word], state[word]),
        Endian.little,
      );
    }
    final length = min(stream.length, input.length - offset);
    for (var i = 0; i < length; i++) {
      output[offset + i] = input[offset + i] ^ stream[i];
    }
    state[12] = _add32(state[12], 1);
  }
  return output;
}

void _quarterRound(List<int> words, int a, int b, int c, int d) {
  words[a] = _add32(words[a], words[b]);
  words[d] = _rotate32(words[d] ^ words[a], 16);
  words[c] = _add32(words[c], words[d]);
  words[b] = _rotate32(words[b] ^ words[c], 12);
  words[a] = _add32(words[a], words[b]);
  words[d] = _rotate32(words[d] ^ words[a], 8);
  words[c] = _add32(words[c], words[d]);
  words[b] = _rotate32(words[b] ^ words[c], 7);
}

int _add32(int a, int b) => (a + b) & 0xffffffff;

int _rotate32(int value, int count) =>
    ((value << count) | (value >>> (32 - count))) & 0xffffffff;

Uint8List _u16(int number) =>
    (ByteData(2)..setUint16(0, number, Endian.little)).buffer.asUint8List();

Uint8List _u32(int number) =>
    (ByteData(4)..setUint32(0, number, Endian.little)).buffer.asUint8List();
