// Pure Dart guest adaptation of musaic_qq/src/qrc.dart (Folia-rust, AGPL-3.0).
// The nibble strings preserve QQ's nonstandard S-box entries. Combine each
// substitution with the round permutation once, outside the per-block loop.
import 'dart:convert';

const _sbox = [
  'e4d12fb83a6c59070f74e2d1a6cb953841e8d62bfc973a50fc8249175b3ea06d',
  'f18e6b34972dc05a3d47f28fc01a69b50e7ba4d158c6932fd8a13f42b67c05e9',
  'a09e63f51dc7b428d709346a285ecbf1d6498f30b12c5ae71ad069874fe3b52c',
  '7de3069a1285bc4fd8b56f03472c1ae9a690cb7df13e52843f06aad8945bc72e',
  '2c417ab6853fd0e9eb2c47d150fa3986421bad78f9c5630eb8c71e2d6f09a453',
  'c1af92680d34e75baf427c9561de0b389ef528c3704a1db6432c95fabe17608d',
  '4b2ef08d3c975a61d0b7491ae35c2f8614bdc37eaf6805926bd814a7950fe23c',
  'd2846fb1a93e50c71fd8a374c56b0e927b419ce206adf35821e74a8dfc90356b',
];
List<List<int>> _substitutions() {
  const permutation = [
    15,
    6,
    19,
    20,
    28,
    11,
    27,
    16,
    0,
    14,
    22,
    25,
    4,
    17,
    30,
    9,
    1,
    7,
    23,
    13,
    31,
    26,
    2,
    8,
    18,
    12,
    29,
    5,
    21,
    10,
    3,
    24,
  ];
  final tables = <List<int>>[];
  for (var box = 0; box < 8; box++) {
    final table = List<int>.filled(64, 0);
    for (var i = 0; i < 64; i++) {
      final index = (i & 32) | ((i & 31) >> 1) | ((i & 1) << 4);
      final nibble = int.parse(_sbox[box][index], radix: 16);
      for (var bit = 0; bit < 4; bit++) {
        if ((nibble & (8 >> bit)) != 0) {
          table[i] |= 1 << (31 - permutation.indexOf(box * 4 + bit));
        }
      }
    }
    tables.add(table);
  }
  return tables;
}

final _qrcKey = utf8.encode(r'!@#)(*$%123ZXC!@!@#)(NHL');
final _qrcSchedules = [
  _schedule(_qrcKey.sublist(16), false),
  _schedule(_qrcKey.sublist(8, 16), true),
  _schedule(_qrcKey.sublist(0, 8), false),
];

int _arrayBit(List<int> bytes, int bit, int place) {
  final index = (bit ~/ 32) * 4 + 3 - (bit % 32) ~/ 8;
  return ((bytes[index] >> (7 - bit % 8)) & 1) << place;
}

int _pickBits(List<int> bytes, List<int> order) {
  var word = 0;
  for (var i = 0; i < order.length; i++) {
    word |= _arrayBit(bytes, order[i], 31 - i);
  }
  return word;
}

int _rightBit(int word, int bit, int place) =>
    ((word >> (31 - bit)) & 1) << place;

List<int> decodeQrcBlocks(String hex) {
  if (hex.isEmpty ||
      hex.length % 16 != 0 ||
      hex.length > 65536 ||
      !RegExp(r'^[0-9a-fA-F]+$').hasMatch(hex)) {
    throw const FormatException('Invalid QRC data');
  }
  final tables = _substitutions();
  final keys = <List<int>>[];
  for (final schedule in _qrcSchedules) {
    for (final k in schedule) {
      keys.add([
        k[0] >> 2,
        ((k[0] & 3) << 4) | (k[1] >> 4),
        ((k[1] & 15) << 2) | (k[2] >> 6),
        k[2] & 63,
        k[3] >> 2,
        ((k[3] & 3) << 4) | (k[4] >> 4),
        ((k[4] & 15) << 2) | (k[5] >> 6),
        k[5] & 63,
      ]);
    }
  }
  final out = <int>[];
  for (var start = 0; start < hex.length; start += 16) {
    final data = <int>[];
    for (var j = 0; j < 16; j += 2) {
      data.add(int.parse(hex.substring(start + j, start + j + 2), radix: 16));
    }
    var left = _pickBits(data, const [
      57,
      49,
      41,
      33,
      25,
      17,
      9,
      1,
      59,
      51,
      43,
      35,
      27,
      19,
      11,
      3,
      61,
      53,
      45,
      37,
      29,
      21,
      13,
      5,
      63,
      55,
      47,
      39,
      31,
      23,
      15,
      7,
    ]);
    var right = _pickBits(data, const [
      56,
      48,
      40,
      32,
      24,
      16,
      8,
      0,
      58,
      50,
      42,
      34,
      26,
      18,
      10,
      2,
      60,
      52,
      44,
      36,
      28,
      20,
      12,
      4,
      62,
      54,
      46,
      38,
      30,
      22,
      14,
      6,
    ]);
    // The final permutation and the next initial permutation cancel.
    for (var i = 0; i < 48; i++) {
      final key = keys[i];
      final wrapped = (right << 1) | (right >> 31) | ((right & 1) << 33);
      final value =
          tables[0][((wrapped >> 28) & 63) ^ key[0]] |
          tables[1][((wrapped >> 24) & 63) ^ key[1]] |
          tables[2][((wrapped >> 20) & 63) ^ key[2]] |
          tables[3][((wrapped >> 16) & 63) ^ key[3]] |
          tables[4][((wrapped >> 12) & 63) ^ key[4]] |
          tables[5][((wrapped >> 8) & 63) ^ key[5]] |
          tables[6][((wrapped >> 4) & 63) ^ key[6]] |
          tables[7][(wrapped & 63) ^ key[7]];
      left ^= value;
      if (i % 16 != 15) {
        final temp = left;
        left = right;
        right = temp;
      }
    }
    for (final bit in [4, 5, 6, 7, 0, 1, 2, 3]) {
      out.add(
        _rightBit(right, bit, 7) |
            _rightBit(left, bit, 6) |
            _rightBit(right, bit + 8, 5) |
            _rightBit(left, bit + 8, 4) |
            _rightBit(right, bit + 16, 3) |
            _rightBit(left, bit + 16, 2) |
            _rightBit(right, bit + 24, 1) |
            _rightBit(left, bit + 24, 0),
      );
    }
  }
  return out;
}

List<List<int>> _schedule(List<int> key, bool encrypt) {
  const shifts = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1];
  const permC = [
    56,
    48,
    40,
    32,
    24,
    16,
    8,
    0,
    57,
    49,
    41,
    33,
    25,
    17,
    9,
    1,
    58,
    50,
    42,
    34,
    26,
    18,
    10,
    2,
    59,
    51,
    43,
    35,
  ];
  const permD = [
    62,
    54,
    46,
    38,
    30,
    22,
    14,
    6,
    61,
    53,
    45,
    37,
    29,
    21,
    13,
    5,
    60,
    52,
    44,
    36,
    28,
    20,
    12,
    4,
    27,
    19,
    11,
    3,
  ];
  const compression = [
    13,
    16,
    10,
    23,
    0,
    4,
    2,
    27,
    14,
    5,
    20,
    9,
    22,
    18,
    11,
    3,
    25,
    7,
    15,
    6,
    26,
    19,
    12,
    1,
    40,
    51,
    30,
    36,
    46,
    54,
    29,
    39,
    50,
    44,
    32,
    47,
    43,
    48,
    38,
    55,
    33,
    52,
    45,
    41,
    49,
    35,
    28,
    31,
  ];
  var c = _pickBits(key, permC);
  var d = _pickBits(key, permD);
  final schedule = <List<int>>[];
  for (final shift in shifts) {
    c = ((c << shift) | (c >> (28 - shift))) & 0xfffffff0;
    d = ((d << shift) | (d >> (28 - shift))) & 0xfffffff0;
    final round = List<int>.filled(6, 0);
    for (var i = 0; i < 48; i++) {
      final bit = compression[i];
      round[i ~/ 8] |= _rightBit(
        i < 24 ? c : d,
        i < 24 ? bit : bit - 27,
        7 - i % 8,
      );
    }
    schedule.add(round);
  }
  return encrypt ? schedule : schedule.reversed.toList();
}

// XML parsers turn literal line breaks in attribute values into spaces.
// Keep XML entities intact and let the host decode them exactly once.
String preserveQrcLines(String text) {
  final attribute = RegExp(r'''\bLyricContent\s*=\s*["']''').firstMatch(text);
  if (attribute == null) return text;
  final start = attribute.end;
  final end = text.indexOf(text[start - 1], start);
  if (end < 0) throw const FormatException('Incomplete QRC lyric content');
  final lines = text
      .substring(start, end)
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll('\n', '&#10;');
  return text.replaceRange(start, end, lines);
}
