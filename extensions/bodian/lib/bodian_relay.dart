import 'dart:convert';
import 'dart:io';

import 'package:musaic_bodian/musaic_bodian.dart';

/// Exposes public Bodian SDK operations as the GET requests available to plugins.
final class BodianRelay {
  const BodianRelay(this.source);

  final BodianSdk source;

  Future<void> handle(HttpRequest request) async {
    final response = request.response;
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    try {
      if (request.method != 'GET') {
        response.headers.set(HttpHeaders.allowHeader, 'GET');
        throw const _RelayError(405, 'method_not_allowed');
      }
      final data = await _read(request.uri);
      response.write(jsonEncode(data));
    } on _RelayError catch (error) {
      response.statusCode = error.status;
      response.write(jsonEncode({'error': error.code}));
    } on MusicSdkException catch (error) {
      response.statusCode = switch (error.code) {
        'invalidArgument' => 400,
        'unavailable' => 404,
        'signedOut' => 403,
        'timeout' => 504,
        _ => 502,
      };
      response.write(jsonEncode({'error': error.code}));
    } on FormatException {
      response.statusCode = 502;
      response.write('{"error":"invalid_upstream_response"}');
    } finally {
      await response.close();
    }
  }

  Future<Object> _read(Uri uri) async {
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
      ['v1', 'tracks', final id] => _track(await source.trackDetails(_id(id))),
      ['v1', 'artists'] => _page(
        await source.searchArtists(text, limit: limit, offset: offset),
        _artist,
      ),
      ['v1', 'artists', final id] => _artist(await source.artist(_id(id))),
      ['v1', 'artists', final id, 'tracks'] => _page(
        await source.artistTracks(_id(id), limit: limit, offset: offset),
        _track,
        text: text,
      ),
      ['v1', 'artists', final id, 'albums'] => _page(
        await source.artistAlbums(_id(id), limit: limit, offset: offset),
        _album,
        text: text,
      ),
      ['v1', 'albums', final id] => _album(await source.album(_id(id))),
      ['v1', 'albums', final id, 'tracks'] => _page(
        await source.albumTracks(_id(id), limit: limit, offset: offset),
        _track,
        text: text,
      ),
      ['v1', 'lyrics', final id] => await _lyrics(_id(id)),
      ['v1', 'playback', final id] => await _playback(_id(id)),
      _ => throw const _RelayError(404, 'unknown_route'),
    };
  }

  Future<JsonObject> _playback(String id) async {
    final playable = await source.audioSource(
      source.song(id),
      quality: AudioQuality.standard,
    );
    if (playable.preview) {
      throw const _RelayError(403, 'preview_only');
    }
    if (!_https(playable.url)) {
      throw const _RelayError(403, 'https_audio_required');
    }
    return {'url': playable.url.toString()};
  }

  Future<JsonObject> _lyrics(String id) async {
    final lyrics = await source.lyrics(id);
    if (lyrics == null || lyrics.lines.isEmpty) {
      throw const _RelayError(404, 'lyrics_not_found');
    }
    return {
      'version': 1,
      'origin': {'name': '波点音乐', 'id': 'bodian'},
      'recording': {
        if (lyrics.title != null) 'title': lyrics.title,
        if (lyrics.artist != null) 'artist': lyrics.artist,
        'identifiers': {'bodian': id},
      },
      'lines': [
        for (final line in lyrics.lines)
          {
            'text': line.text,
            'startUs': _micros(line.start),
            'endUs': _micros(line.end),
            if (line.words.isNotEmpty)
              'units': [
                for (final word in line.words)
                  {
                    'text': word.text,
                    'startUs': _micros(word.start),
                    'endUs': _micros(word.end),
                  },
              ],
          },
      ],
    };
  }
}

JsonObject _page<T>(
  Page<T> page,
  JsonObject Function(T) encode, {
  String text = '',
}) {
  final keyword = text.toLowerCase();
  return {
    'items': [
      for (final row in page.items.map(encode))
        if (keyword.isEmpty ||
            (row['title'] as String).toLowerCase().contains(keyword))
          row,
    ],
    'nextOffset': page.hasMore ? page.nextOffset : null,
  };
}

JsonObject _track(Track track) => {
  'id': track.id,
  'title': track.title,
  'albumId': track.albumId,
  'artist': track.artist,
  if (track.durationSeconds.isFinite && track.durationSeconds > 0)
    'durationMs': (track.durationSeconds * 1000).round(),
  'artworkUrl': _artwork(track.coverUrl),
};

JsonObject _artist(Artist artist) => {
  'id': artist.id,
  'title': artist.name,
  'artworkUrl': _artwork(artist.pictureUrl),
};

JsonObject _album(Collection album) => {
  'id': album.id,
  'title': album.name,
  'artist': album.creator,
  'artworkUrl': _artwork(album.coverUrl),
};

String? _artwork(String? value) {
  final uri = value == null ? null : Uri.tryParse(value);
  return uri != null && _https(uri) ? value : null;
}

bool _https(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment;

int _micros(double seconds) =>
    (seconds * Duration.microsecondsPerSecond).round();

int _number(String? value, int fallback, int min, int max) {
  if (value == null) return fallback;
  final number = int.tryParse(value);
  if (number == null || number < min || number > max) {
    throw const _RelayError(400, 'invalid_pagination');
  }
  return number;
}

String _id(String value) {
  if (!RegExp(r'^[1-9][0-9]{0,17}$').hasMatch(value)) {
    throw const _RelayError(400, 'invalid_media_id');
  }
  return value;
}

final class _RelayError implements Exception {
  const _RelayError(this.status, this.code);

  final int status;
  final String code;
}
