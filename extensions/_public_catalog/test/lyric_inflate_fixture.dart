import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:musaic_public_catalog/lyric_inflate.dart';

void expectInvalid(List<int> bytes) {
  try {
    inflateLyrics(bytes);
    throw StateError('Accepted invalid compressed lyric');
  } on FormatException {
    // Expected for damaged, incomplete or oversized payloads.
  }
}

void main() {
  final random = Random(42);
  final samples = [
    <int>[],
    utf8.encode('[1250,500]<0,250,0>副<250,250,0>歌'),
    utf8.encode('[1250,500]副(1250,250)歌(1500,250)\n' * 200),
    List<int>.generate(4096, (_) => random.nextInt(256)),
    List<int>.generate(15000, (_) => random.nextInt(13)),
  ];
  for (final input in samples) {
    for (final level in [0, 1, 6, 9]) {
      final bytes = ZLibEncoder(level: level).convert(input);
      if (base64Encode(inflateLyrics(bytes)) != base64Encode(input)) {
        throw StateError('DEFLATE mismatch at level $level');
      }
      expectInvalid(bytes.sublist(0, bytes.length - 1));
      expectInvalid([...bytes.take(bytes.length - 1), bytes.last ^ 1]);
    }
  }
  expectInvalid(zlib.encode(List<int>.filled(256 * 1024 + 1, 97)));
  expectInvalid([120, 156, 7, 0, 0, 0, 0]);
  print('Lyric decompression passed for stored, fixed and dynamic blocks');
}
