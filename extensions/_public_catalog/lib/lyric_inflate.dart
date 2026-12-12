// Bounded zlib/DEFLATE reader for timed lyrics in V1 source packages.
// Only Dart core primitives are available in a guest. RFC 1950 and RFC 1951.
class _Codebook {
  _Codebook(List<int> lengths) {
    final counts = List<int>.filled(16, 0);
    final next = List<int>.filled(16, 0);
    for (final width in lengths) {
      if (width != 0) counts[width]++;
    }
    for (var i = 1; i <= 15; i++) {
      next[i] = (next[i - 1] + counts[i - 1]) << 1;
      if (next[i] + counts[i] > (1 << i))
        throw const FormatException('Oversubscribed codebook');
    }
    // A leading 1 preserves the width of canonical Huffman codes.
    for (var i = 0; i < lengths.length; i++) {
      final width = lengths[i];
      if (width == 0) continue;
      symbols[(1 << width) + next[width]] = i;
      next[width]++;
    }
  }
  final Map<int, int> symbols = {};
}

class _Deflate {
  _Deflate(this.data);
  final List<int> data;
  int pos = 2;
  int buffer = 0;
  int bits = 0;
  final List<int> output = [];
  static const maxBytes = 256 * 1024;

  int _read(int n) {
    while (bits < n) {
      if (pos >= data.length) throw const FormatException('Truncated lyrics');
      buffer |= data[pos++] << bits;
      bits += 8;
    }
    final result = buffer & ((1 << n) - 1);
    buffer >>= n;
    bits -= n;
    return result;
  }

  int _decode(_Codebook table) {
    var code = 1;
    for (var width = 1; width <= 15; width++) {
      code = (code << 1) | _read(1);
      final symbol = table.symbols[code];
      if (symbol != null) return symbol;
    }
    throw const FormatException('Invalid lyric code');
  }

  void _dynamic() {
    final literals = _read(5) + 257;
    final distances = _read(5) + 1;
    final size = _read(4) + 4;
    const order = [
      16,
      17,
      18,
      0,
      8,
      7,
      9,
      6,
      10,
      5,
      11,
      4,
      12,
      3,
      13,
      2,
      14,
      1,
      15,
    ];
    final widths = List<int>.filled(19, 0);
    for (var i = 0; i < size; i++) {
      widths[order[i]] = _read(3);
    }
    final table = _Codebook(widths);
    final lengths = <int>[];
    while (lengths.length < literals + distances) {
      final v = _decode(table);
      if (v < 16) {
        lengths.add(v);
      } else {
        if (v == 16 && lengths.isEmpty)
          throw const FormatException('Missing code length');
        final repeat = v == 16
            ? _read(2) + 3
            : v == 17
            ? _read(3) + 3
            : _read(7) + 11;
        final value = v == 16 ? lengths.last : 0;
        for (var j = 0; j < repeat; j++) {
          lengths.add(value);
        }
      }
    }
    if (lengths.length != literals + distances ||
        lengths[256] == 0 ||
        literals > 286) {
      throw const FormatException('Invalid dynamic codebook');
    }
    _copy(
      _Codebook(lengths.sublist(0, literals)),
      _Codebook(lengths.sublist(literals)),
    );
  }

  void _copy(_Codebook literals, _Codebook distances) {
    const bases = [
      3,
      4,
      5,
      6,
      7,
      8,
      9,
      10,
      11,
      13,
      15,
      17,
      19,
      23,
      27,
      31,
      35,
      43,
      51,
      59,
      67,
      83,
      99,
      115,
      131,
      163,
      195,
      227,
      258,
    ];
    while (true) {
      final code = _decode(literals);
      if (code == 256) return;
      if (output.length >= maxBytes || code > 285)
        throw const FormatException('Invalid lyric block');
      if (code < 256) {
        output.add(code);
        continue;
      }
      final index = code - 257;
      final length =
          bases[index] + (index < 8 || index == 28 ? 0 : _read(index ~/ 4 - 1));
      final dist = _decode(distances);
      if (dist > 29) throw const FormatException('Invalid match distance');
      final extra = dist ~/ 2 - 1;
      final back = dist < 4
          ? dist + 1
          : ((2 + (dist & 1)) << extra) + 1 + _read(extra);
      if (back > output.length || output.length + length > maxBytes)
        throw const FormatException('Invalid lyric match');
      for (var i = 0; i < length; i++) {
        output.add(output[output.length - back]);
      }
    }
  }

  List<int> inflate() {
    if (data.length < 6 ||
        data.length > 65536 ||
        (data[0] & 15) != 8 ||
        data[0] > 120 ||
        (data[1] & 32) != 0 ||
        (data[0] * 256 + data[1]) % 31 != 0) {
      throw const FormatException('Invalid lyric stream');
    }
    var last = false;
    var blocks = 0;
    while (!last) {
      if (++blocks > 64) throw const FormatException('Too many lyric blocks');
      last = _read(1) == 1;
      final type = _read(2);
      if (type == 0) {
        _read(bits);
        final size = _read(16);
        if ((size ^ _read(16)) != 65535 || output.length + size > maxBytes)
          throw const FormatException('Invalid stored block');
        for (var i = 0; i < size; i++) {
          output.add(_read(8));
        }
      } else if (type == 1) {
        final fixed = List<int>.filled(288, 8);
        for (var i = 144; i < 256; i++) {
          fixed[i] = 9;
        }
        for (var i = 256; i < 280; i++) {
          fixed[i] = 7;
        }
        _copy(_Codebook(fixed), _Codebook(List<int>.filled(32, 5)));
      } else if (type == 2) {
        _dynamic();
      } else {
        throw const FormatException('Reserved block type');
      }
    }
    var a = 1;
    var b = 0;
    for (final byte in output) {
      a = (a + byte) % 65521;
      b = (b + a) % 65521;
    }
    if (pos + 4 > data.length ||
        b != data[pos] * 256 + data[pos + 1] ||
        a != data[pos + 2] * 256 + data[pos + 3]) {
      throw const FormatException('Invalid lyric checksum');
    }
    return output;
  }
}

List<int> inflateLyrics(List<int> bytes) => _Deflate(bytes).inflate();
