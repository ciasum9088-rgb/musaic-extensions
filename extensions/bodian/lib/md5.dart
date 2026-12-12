import 'dart:convert';

const _mask32 = 0xffffffff;
const _shifts = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];
// RFC 1321, floor(2^32 * abs(sin(i + 1))).
const _constants = [
  0xd76aa478,
  0xe8c7b756,
  0x242070db,
  0xc1bdceee,
  0xf57c0faf,
  0x4787c62a,
  0xa8304613,
  0xfd469501,
  0x698098d8,
  0x8b44f7af,
  0xffff5bb1,
  0x895cd7be,
  0x6b901122,
  0xfd987193,
  0xa679438e,
  0x49b40821,
  0xf61e2562,
  0xc040b340,
  0x265e5a51,
  0xe9b6c7aa,
  0xd62f105d,
  0x02441453,
  0xd8a1e681,
  0xe7d3fbc8,
  0x21e1cde6,
  0xc33707d6,
  0xf4d50d87,
  0x455a14ed,
  0xa9e3e905,
  0xfcefa3f8,
  0x676f02d9,
  0x8d2a4c8a,
  0xfffa3942,
  0x8771f681,
  0x6d9d6122,
  0xfde5380c,
  0xa4beea44,
  0x4bdecfa9,
  0xf6bb4b60,
  0xbebfbc70,
  0x289b7ec6,
  0xeaa127fa,
  0xd4ef3085,
  0x04881d05,
  0xd9d4d039,
  0xe6db99e5,
  0x1fa27cf8,
  0xc4ac5665,
  0xf4292244,
  0x432aff97,
  0xab9423a7,
  0xfc93a039,
  0x655b59c3,
  0x8f0ccc92,
  0xffeff47d,
  0x85845dd1,
  0x6fa87e4f,
  0xfe2ce6e0,
  0xa3014314,
  0x4e0811a1,
  0xf7537e82,
  0xbd3af235,
  0x2ad7d2bb,
  0xeb86d391,
];

/// MD5 for the Bodian wire protocol, using Dart Eval's supported primitives.
String bodianMd5(String value) {
  final bytes = utf8.encode(value);
  final padded = List<int>.filled(((bytes.length + 8) ~/ 64 + 1) * 64, 0);
  for (var i = 0; i < bytes.length; i++) {
    padded[i] = bytes[i];
  }
  padded[bytes.length] = 0x80;
  final bits = bytes.length * 8;
  for (var i = 0; i < 8; i++) {
    padded[padded.length - 8 + i] = (bits >> (i * 8)) & 0xff;
  }
  var stateA = 0x67452301;
  var stateB = 0xefcdab89;
  var stateC = 0x98badcfe;
  var stateD = 0x10325476;
  final words = List<int>.filled(16, 0);
  for (var offset = 0; offset < padded.length; offset += 64) {
    for (var i = 0; i < 16; i++) {
      final index = offset + i * 4;
      words[i] =
          padded[index] |
          (padded[index + 1] << 8) |
          (padded[index + 2] << 16) |
          (padded[index + 3] << 24);
    }
    var a = stateA;
    var b = stateB;
    var c = stateC;
    var d = stateD;
    for (var i = 0; i < 64; i++) {
      int mix;
      int word;
      if (i < 16) {
        mix = (b & c) | (~b & d);
        word = i;
      } else if (i < 32) {
        mix = (d & b) | (~d & c);
        word = (5 * i + 1) % 16;
      } else if (i < 48) {
        mix = b ^ c ^ d;
        word = (3 * i + 5) % 16;
      } else {
        mix = c ^ (b | ~d);
        word = (7 * i) % 16;
      }
      final shift = _shifts[(i ~/ 16) * 4 + i % 4];
      final sum = (a + mix + _constants[i] + words[word]) & _mask32;
      final rotated = (sum << shift) | (sum >> (32 - shift));
      a = d;
      d = c;
      c = b;
      b = (b + rotated) & _mask32;
    }
    stateA = (stateA + a) & _mask32;
    stateB = (stateB + b) & _mask32;
    stateC = (stateC + c) & _mask32;
    stateD = (stateD + d) & _mask32;
  }
  final output = StringBuffer();
  for (final word in [stateA, stateB, stateC, stateD]) {
    for (var shift = 0; shift < 32; shift += 8) {
      output.write(((word >> shift) & 0xff).toRadixString(16).padLeft(2, '0'));
    }
  }
  return output.toString();
}
