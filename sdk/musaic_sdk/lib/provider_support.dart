import 'dart:convert';
import 'dart:math';

import 'src/error.dart';
import 'src/models.dart';

JsonObject obj(Object? value) => value is JsonObject ? value : const {};
List<Object?> arr(Object? value) => value is List<Object?> ? value : const [];

Object? at(Object? value, String slashPath) {
  for (final segment in slashPath.split('/')) {
    if (segment.isEmpty) continue;
    if (value is List) {
      final index = int.tryParse(segment);
      value = index != null && index >= 0 && index < value.length
          ? value[index]
          : null;
    } else {
      value = obj(value)[segment];
    }
  }
  return value;
}

String? str(Object? value) => switch (value) {
  String text when text.isNotEmpty => text,
  num number => number.toString(),
  _ => null,
};

int? integer(Object? value) => switch (value) {
  int number => number,
  num number when number.isFinite => number.toInt(),
  String text => int.tryParse(text),
  _ => null,
};

String randomHex(int byteLength) {
  final random = Random.secure();
  return List.generate(
    byteLength,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

MusicSdkException platformError(int? code, [String? message]) =>
    MusicSdkException(
      'platform',
      message ?? 'Music service returned an error',
      platformCode: code,
    );

final _lrc = RegExp(r'\[(\d+):(\d{1,2})(?:[.:](\d{1,3}))?\]');
final _timedLine = RegExp(r'^\[(\d+),(\d+)\](.*)$');
final _krcWord = RegExp(r'<(\d+),(\d+),-?\d+>(.*?)(?=<\d+,\d+,-?\d+>|$)');
final _yrcWord = RegExp(r'\((\d+),(\d+),-?\d+\)(.*?)(?=\(\d+,\d+,-?\d+\)|$)');
final _qrcWord = RegExp(r'(.*?)\((\d+),(\d+)\)');
final _offset = RegExp(r'\[offset:([+-]?\d+)\]', caseSensitive: false);

typedef _Line = ({int start, int? end, String text, List<LyricWord> words});

List<_Line> _readLines(String content) {
  final result = <_Line>[];
  final shift = int.tryParse(_offset.firstMatch(content)?.group(1) ?? '') ?? 0;
  for (final raw in const LineSplitter().convert(
    content.replaceAll('\u0000', ''),
  )) {
    final line = raw.trim();
    final timed = _timedLine.firstMatch(line);
    if (timed != null) {
      final start = int.parse(timed[1]!);
      final end = start + int.parse(timed[2]!);
      final body = timed[3]!;
      final words = <LyricWord>[];
      void add(String text, int from, int duration) {
        words.add(
          LyricWord(
            text: text,
            start: max(0, from + shift) / 1000,
            end: max(0, from + duration + shift) / 1000,
          ),
        );
      }

      for (final word in _krcWord.allMatches(body)) {
        add(word[3]!, start + int.parse(word[1]!), int.parse(word[2]!));
      }
      if (words.isEmpty) {
        final yrc = _yrcWord.allMatches(body).toList();
        if (yrc.isNotEmpty) {
          for (final word in yrc) {
            add(word[3]!, int.parse(word[1]!), int.parse(word[2]!));
          }
        } else {
          for (final word in _qrcWord.allMatches(body)) {
            add(word[1]!, int.parse(word[2]!), int.parse(word[3]!));
          }
        }
      }
      final text = words.isEmpty ? body : words.map((word) => word.text).join();
      if (text.trim().isNotEmpty) {
        result.add((
          start: max(0, start + shift),
          end: max(0, end + shift),
          text: text.trim(),
          words: List.unmodifiable(words),
        ));
      }
      continue;
    }
    final stamps = _lrc.allMatches(line).toList();
    if (stamps.isEmpty) continue;
    final text = line.substring(stamps.last.end).trim();
    if (text.isEmpty) continue;
    for (final time in stamps) {
      final millis = int.parse((time[3] ?? '').padRight(3, '0'));
      final total =
          int.parse(time[1]!) * 60000 + int.parse(time[2]!) * 1000 + millis;
      result.add((
        start: max(0, total + shift),
        end: null,
        text: text,
        words: const [],
      ));
    }
  }
  return result..sort((a, b) => a.start.compareTo(b.start));
}

/// Normalizes LRC, KRC, QRC and YRC timestamps to seconds.
Lyrics? parseLyrics(String main, {String? translation, String? romanization}) {
  final primary = _readLines(main);
  if (primary.isEmpty) return null;
  Map<int, String> indexed(String? content) => {
    if (content != null)
      for (final line in _readLines(content)) line.start: line.text,
  };
  final translations = indexed(translation);
  final romanizations = indexed(romanization);
  return Lyrics(
    title: RegExp(
      r'\[ti:([^\]]+)\]',
      caseSensitive: false,
    ).firstMatch(main)?[1],
    artist: RegExp(
      r'\[ar:([^\]]+)\]',
      caseSensitive: false,
    ).firstMatch(main)?[1],
    wordTimed: primary.any((line) => line.words.isNotEmpty),
    lines: [
      for (final (index, line) in primary.indexed)
        LyricLine(
          text: line.text,
          start: line.start / 1000,
          end:
              (line.end ??
                  (index + 1 < primary.length
                      ? primary[index + 1].start
                      : line.start + 4000)) /
              1000,
          translation: translations[line.start],
          romanization: romanizations[line.start],
          words: line.words,
        ),
    ],
  );
}
