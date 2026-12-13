import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:musaic_sdk/musaic_sdk.dart';

import 'spec.dart';

typedef CatalogPage<T> =
    Future<Page<T>> Function(
      String id, {
      required int limit,
      required int offset,
    });

/// Projects a guest-only provider onto the fixed HTTPS catalog protocol.
/// Authentication state and upstream request options are never taken from clients.
class CatalogRelay {
  CatalogRelay(
    this.spec,
    this.source, {
    required this.track,
    this.albumTracks,
    this.audio,
  }) : _trackPattern = RegExp('^(?:${spec.trackIdPattern})\$'),
       _artistPattern = RegExp('^(?:${spec.artistIdPattern})\$'),
       _albumPattern = RegExp('^(?:${spec.albumIdPattern})\$');

  final CatalogSpec spec;
  final MusicProvider source;
  final Future<Track?> Function(String id) track;
  final CatalogPage<Track>? albumTracks;
  final Future<AudioSource> Function(String id)? audio;
  final RegExp _trackPattern, _artistPattern, _albumPattern;

  Future<void> handle(HttpRequest request) async {
    final response = request.response;
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    try {
      if (request.method != 'GET') {
        response.headers.set(HttpHeaders.allowHeader, 'GET');
        throw const _RelayError(405, 'method_not_allowed');
      }
      final encoded = utf8.encode(jsonEncode(await _read(request.uri)));
      if (encoded.length > 256 * 1024) {
        throw const _RelayError(502, 'upstream_response_too_large');
      }
      response.add(encoded);
    } on _RelayError catch (error) {
      response.statusCode = error.status;
      response.write(jsonEncode({'error': error.code}));
    } on MusicSdkException catch (error) {
      response.statusCode = switch (error.code) {
        'invalidArgument' => 400,
        'unavailable' || 'notFound' => 404,
        'signedOut' || 'subscriptionRequired' => 403,
        'timeout' => 504,
        _ => error.platformCode == 404 ? 404 : 502,
      };
      response.write(
        jsonEncode({
          'error': error.code,
          if (error.platformCode != null) 'upstreamCode': error.platformCode,
        }),
      );
    } on FormatException {
      response.statusCode = 502;
      response.write('{"error":"invalid_upstream_response"}');
    } on Object catch (error, stack) {
      stderr.writeln('[${spec.id}] relay error (${error.runtimeType})\n$stack');
      response.statusCode = 500;
      response.write('{"error":"relay_error"}');
    } finally {
      try {
        await response.close();
      } on SocketException {
        // The requesting client disconnected.
      }
    }
  }

  Future<JsonObject> _read(Uri uri) async {
    final query = uri.queryParameters;
    final text = (query['q'] ?? '').trim();
    if (text.length > 256) throw const _RelayError(400, 'invalid_query');
    final limit = _number(query['limit'], 20, 1, 50);
    final offset = _number(query['offset'], 0, 0, 10000);
    return switch (uri.pathSegments) {
      ['v1', 'tracks'] => _page(
        await source.search(text, limit: limit, offset: offset),
        _track,
      ),
      ['v1', 'tracks', final id] => _need(
        await track(_validId(id, _trackPattern)),
        _track,
      ),
      ['v1', 'artists'] => _page(
        await source.searchArtists(text, limit: limit, offset: offset),
        _artist,
      ),
      ['v1', 'artists', final id] => _need(
        await source.artist(_validId(id, _artistPattern)),
        _artist,
      ),
      ['v1', 'artists', final id, 'tracks'] => _page(
        await source.artistTracks(
          _validId(id, _artistPattern),
          limit: limit,
          offset: offset,
        ),
        _track,
        text: text,
      ),
      ['v1', 'artists', final id, 'albums'] when spec.supportsAlbums => _page(
        await source.artistAlbums(
          _validId(id, _artistPattern),
          limit: limit,
          offset: offset,
        ),
        _album,
        text: text,
      ),
      ['v1', 'albums', final id] when spec.supportsAlbums => _need(
        await source.album(_validId(id, _albumPattern)),
        _album,
      ),
      ['v1', 'albums', final id, 'tracks']
          when spec.supportsAlbums && albumTracks != null =>
        _page(
          await albumTracks!(
            _validId(id, _albumPattern),
            limit: limit,
            offset: offset,
          ),
          _track,
          text: text,
        ),
      ['v1', 'lyrics', final id] => _lyrics(_validId(id, _trackPattern)),
      ['v1', 'playback', final id] => _playback(_validId(id, _trackPattern)),
      _ => throw const _RelayError(404, 'unknown_route'),
    };
  }

  JsonObject? _track(Track track) {
    if (!_trackPattern.hasMatch(track.id) || track.title.trim().isEmpty) {
      return null;
    }
    final albumId = track.albumId;
    return {
      'id': track.id,
      'title': track.title,
      if (albumId != null && _albumPattern.hasMatch(albumId))
        'albumId': albumId,
      'albumTitle': track.album,
      'artist': track.artist,
      if (track.durationSeconds.isFinite && track.durationSeconds > 0)
        'durationMs': (track.durationSeconds * 1000).round(),
      'artworkUrl': _artwork(track.coverUrl),
    };
  }

  JsonObject? _artist(Artist artist) =>
      !_artistPattern.hasMatch(artist.id) || artist.name.trim().isEmpty
      ? null
      : {
          'id': artist.id,
          'title': artist.name,
          'artworkUrl': _artwork(artist.pictureUrl),
        };

  JsonObject? _album(Collection album) =>
      !_albumPattern.hasMatch(album.id) || album.name.trim().isEmpty
      ? null
      : {
          'id': album.id,
          'title': album.name,
          'artist': album.creator,
          'artworkUrl': _artwork(album.coverUrl),
        };

  Future<JsonObject> _playback(String id) async {
    final playable =
        await (audio?.call(id) ??
            source.audioSource(
              source.song(id),
              quality: AudioQuality.standard,
            ));
    if (!_https(playable.url)) {
      throw const _RelayError(403, 'https_audio_required');
    }
    return {'url': playable.url.toString(), 'preview': playable.preview};
  }

  Future<JsonObject> _lyrics(String id) async {
    final lyrics = await source.lyrics(id);
    if (lyrics == null || lyrics.lines.isEmpty) {
      throw const _RelayError(404, 'lyrics_not_found');
    }
    return {
      'version': 1,
      'origin': {'name': spec.name, 'id': spec.id},
      'recording': {
        if (lyrics.title != null) 'title': lyrics.title,
        if (lyrics.artist != null) 'artist': lyrics.artist,
        'identifiers': {spec.id: id},
      },
      'lines': [
        for (final line in lyrics.lines.take(4000))
          {
            'text': line.text,
            'startUs': _micros(line.start),
            'endUs': _micros(line.end < line.start ? line.start : line.end),
            if (line.words.isNotEmpty)
              'units': [
                for (final word in line.words.take(4096))
                  {
                    'text': word.text,
                    'startUs': _micros(word.start),
                    'endUs': _micros(
                      word.end < word.start ? word.start : word.end,
                    ),
                  },
              ],
            if (line.translation != null || line.romanization != null)
              'annotations': [
                if (line.translation case final translation?)
                  {'kind': 'translation', 'text': translation},
                if (line.romanization case final romanization?)
                  {'kind': 'transliteration', 'text': romanization},
              ],
          },
      ],
    };
  }
}

Future<void> serveCatalog(
  List<String> args,
  CatalogSpec spec,
  CatalogRelay Function(MusicSdk) create, {
  required int defaultPort,
}) async {
  final port = args.isEmpty ? defaultPort : int.tryParse(args.first);
  if (args.length > 1 || port == null || port < 1 || port > 65535) {
    stderr.writeln('Usage: dart run bin/relay.dart [port]');
    exitCode = 64;
    return;
  }
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  final sdk = MusicSdk(timeout: const Duration(seconds: 8));
  try {
    final relay = create(sdk);
    stdout.writeln(
      '${spec.id} relay listening on http://127.0.0.1:${server.port}',
    );
    await server.forEach((request) => unawaited(relay.handle(request)));
  } finally {
    await server.close(force: true);
    await sdk.close();
  }
}

JsonObject _need<T extends Object>(T? entity, JsonObject? Function(T) encode) {
  final row = entity == null ? null : encode(entity);
  return row ?? (throw const _RelayError(404, 'not_found'));
}

JsonObject _page<T>(
  Page<T> page,
  JsonObject? Function(T) encode, {
  String text = '',
}) {
  final keyword = text.toLowerCase();
  return {
    'items': [
      for (final row in page.items.map(encode).nonNulls)
        if (keyword.isEmpty ||
            (row['title'] as String).toLowerCase().contains(keyword))
          row,
    ],
    'nextOffset': page.hasMore ? page.nextOffset : null,
  };
}

String? _artwork(String? address) {
  final uri = address == null ? null : Uri.tryParse(address);
  return uri != null && _https(uri) ? address : null;
}

bool _https(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment;

int _micros(double seconds) => seconds.isFinite && seconds >= 0
    ? (seconds * Duration.microsecondsPerSecond).round()
    : 0;

int _number(String? input, int defaultValue, int min, int max) {
  if (input == null) return defaultValue;
  final value = int.tryParse(input);
  if (value == null || value < min || value > max) {
    throw const _RelayError(400, 'invalid_pagination');
  }
  return value;
}

String _validId(String value, RegExp pattern) {
  final match = pattern.firstMatch(value);
  if (match == null || match.end != value.length) {
    throw const _RelayError(400, 'invalid_media_id');
  }
  return value;
}

class _RelayError implements Exception {
  const _RelayError(this.status, this.code);

  final int status;
  final String code;
}
