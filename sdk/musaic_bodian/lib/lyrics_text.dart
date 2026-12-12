import 'dart:convert';
import 'dart:math' as math;

final _kuwoTag = RegExp(r'\[kuwo:[^\]]*\]');
final _wordTag = RegExp(r'<(-?\d+),(-?\d+)>');
final _timedLine = RegExp(r'^\[(\d+(?::\d+){1,2})\.(\d{1,3})\](.*)$');

class BodianLyricsText {
  BodianLyricsText.fromBase64(String content)
    : _raw = utf8.decode(base64.decode(content), allowMalformed: true);

  final String _raw;

  String get lrc => _raw.replaceAll(_kuwoTag, '').replaceAll(_wordTag, '');

  /// KRC uses relative word offsets, YRC uses absolute times.
  String? timed({bool yrc = false}) {
    final key = RegExp(r'\[kuwo:([0-7]+)').firstMatch(_raw)?.group(1) ?? '';
    final factors = int.tryParse(key, radix: 8) ?? 11;
    final shift = factors ~/ 10;
    final scale = factors % 10;
    if (shift == 0 || scale == 0) return null;
    final output = StringBuffer();
    for (final rawLine in const LineSplitter().convert(
      _raw.replaceAll(_kuwoTag, ''),
    )) {
      final line = _timedLine.firstMatch(rawLine.trim());
      if (line == null) continue;
      final words = line[3]!;
      final tags = _wordTag.allMatches(words).toList();
      if (tags.isEmpty) continue;
      var seconds = 0;
      for (final part in line[1]!.split(':')) {
        seconds = seconds * 60 + int.parse(part);
      }
      final start = seconds * 1000 + int.parse(line[2]!.padRight(3, '0'));
      final formatted = StringBuffer();
      var cursor = 0;
      for (var i = 0; i < tags.length; i++) {
        final tag = tags[i];
        final left = int.parse(tag[1]!);
        final right = int.parse(tag[2]!);
        final begin = math.max(cursor, ((left + right) ~/ (2 * shift)).abs());
        final duration = math.max(1, ((left - right) ~/ (2 * scale)).abs());
        final end = i + 1 == tags.length ? words.length : tags[i + 1].start;
        final word = words.substring(tag.end, end);
        formatted.write(
          yrc
              ? '(${start + begin},$duration,0)$word'
              : '<$begin,$duration,0>$word',
        );
        cursor = begin + duration;
      }
      output.writeln('[$start,$cursor]$formatted');
    }
    return output.isEmpty ? null : output.toString();
  }
}
