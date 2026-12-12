part of '../musaic_kugou.dart';

// Catalog response shapes from Folia-rust (AGPL-3.0-only).
Object? _data(JsonObject reply) => reply['data'] ?? reply;

List<Object?> _rows(JsonObject reply) {
  final queue = <Object?>[_data(reply), if (reply['data'] != null) reply];
  const keys = [
    'lists',
    'list',
    'info',
    'data',
    'songs',
    'song_list',
    'songlist',
    'songList',
    'audios',
    'files',
    'items',
    'records',
    'albums',
    'special',
    'specials',
    'special_list',
    'playlist',
    'playlists',
    'recommend_list',
    'recommendations',
    'result',
    'response',
    'info_list',
  ];
  for (var i = 0; i < queue.length && i < 1000; i++) {
    final row = queue[i];
    if (row is List) return arr(row);
    final node = obj(row);
    queue.addAll(keys.map((key) => node[key]).nonNulls);
  }
  return [];
}

int? _total(JsonObject reply) =>
    integer(
      _text(_data(reply), ['total', 'total_count', 'count', 'total_count_num']),
    ) ??
    integer(_text(reply, ['total', 'total_count', 'count']));

Page<T> _page<T extends Object>(
  JsonObject reply,
  int limit,
  int offset,
  T? Function(Object?) decode,
) {
  final rows = _rows(reply);
  final total = _total(reply);
  final next = (offset ~/ limit + 1) * limit;
  return Page(
    items: rows.map(decode).nonNulls.toList(),
    total: total,
    nextOffset: rows.isEmpty ? offset : next,
    hasMore:
        rows.isNotEmpty &&
        (total == null ? rows.length >= limit : next < total),
  );
}

String? _cover(Object? raw) {
  final value = obj(raw);
  final art =
      _text(value['album_info'] ?? value['albumInfo'], [
        'sizable_cover',
        'cover',
      ]) ??
      _text(
        at(value, 'audio_info/trans_param') ??
            at(value, 'audioInfo/transParam') ??
            value['trans_param'],
        ['union_cover'],
      ) ??
      _text(value, [
        'sizable_cover',
        'Image',
        'image',
        'img',
        'pic',
        'picUrl',
        'cover',
        'coverUrl',
        'sizable_avatar',
        'Avatar',
      ]);
  if (art == null) return null;
  final cover = art.trim().replaceAll('{size}', '480');
  if (RegExp(
    r'^\d{8}[^/]*\.(jpg|jpeg|png|webp)$',
    caseSensitive: false,
  ).hasMatch(cover)) {
    return 'https://c1.kgimg.com/stdmusic/480/${cover.substring(0, 8)}/$cover';
  }
  return cover.startsWith('//')
      ? 'https:$cover'
      : cover.replaceFirst('http://', 'https://');
}

List<ArtistCredit> _references(Object? raw) {
  final value = obj(raw);
  final list =
      value['Singers'] ??
      value['singers'] ??
      value['singerinfo'] ??
      value['authors'] ??
      value['artists'];
  final artists = <ArtistCredit>[];
  for (final item in arr(list)) {
    final row = obj(item);
    final artist = row['base'] ?? row;
    final name = _text(artist, ['name', 'author_name', 'singername']);
    if (name != null) {
      artists.add(
        ArtistCredit(
          id:
              _text(artist, [
                'author_id',
                'authorId',
                'AuthorId',
                'AuthorID',
                'id',
              ]) ??
              '',
          name: name,
        ),
      );
    }
  }
  final names = _text(value, [
    'SingerName',
    'singername',
    'author_name',
    'Singer',
  ]);
  if (artists.isEmpty && names != null) {
    for (final name
        in names
            .split(RegExp(r'[、,&/]'))
            .map((name) => name.trim())
            .where((name) => name.isNotEmpty)) {
      artists.add(ArtistCredit(id: '', name: name));
    }
  }
  return artists;
}

({String hash, String album, String audio}) _songKey(String id) {
  final fields = id.split('-');
  return (
    hash: fields.first,
    album: fields.elementAtOrNull(1) ?? '',
    audio: fields.elementAtOrNull(2) ?? '',
  );
}

Track? _track(Object? raw) {
  final row = obj(raw);
  final base = row['base'];
  final audio = row['audio_info'] ?? row['audioInfo'];
  final album =
      row['album_info'] ?? row['albumInfo'] ?? row['albuminfo'] ?? row['album'];
  final hash =
      (_text(row, [
                'FileHash',
                'fileHash',
                'hash',
                'Hash',
                'audio_hash',
                'audioHash',
                'kgHash',
              ]) ??
              _text(audio, [
                'hash',
                'hash_128',
                'hash128',
                'FileHash',
                'fileHash',
              ]))
          ?.toUpperCase();
  if (hash == null) return null;
  final albumId =
      _text(row, ['AlbumID', 'album_id', 'albumId']) ??
      _text(album, ['album_id', 'albumId']) ??
      _text(base, ['album_id', 'albumId']);
  final audioId =
      _text(row, [
        'album_audio_id',
        'albumAudioId',
        'MixSongID',
        'mixsongid',
        'mixSongId',
      ]) ??
      _text(base, [
        'album_audio_id',
        'albumAudioId',
        'MixSongID',
        'mixsongid',
        'mixSongId',
      ]);
  final duration =
      double.tryParse(
        _text(row, [
              'Duration',
              'duration',
              'timelen',
              'timeLength',
              'timelength',
              'time_length',
            ]) ??
            _text(audio, ['duration', 'timelength', 'duration_128']) ??
            '',
      ) ??
      0;
  final refs = _references(row);
  const titles = [
    'SongName',
    'songname',
    'songName',
    'ori_audio_name',
    'oriAudioName',
    'OriSongName',
    'ori_song_name',
    'oriSongName',
    'FileName',
    'filename',
    'fileName',
    'name',
    'audio_name',
    'audioName',
  ];
  var title =
      _text(row, titles) ?? _text(audio, titles) ?? _text(base, titles) ?? '';
  var artist = refs.isEmpty
      ? null
      : refs.map((entry) => entry.name).join(' / ');
  final parts = title.split(' - ');
  if (parts.length > 1 &&
      (artist == null ||
          parts.first == refs.map((entry) => entry.name).join('、'))) {
    artist ??= parts.first;
    title = parts.skip(1).join(' - ');
  }
  return Track.create(
    provider: 'kugou',
    id: '$hash-${albumId == '0' ? '' : albumId ?? ''}-${audioId ?? ''}',
    title: title,
    artist: artist,
    artists: refs,
    albumId: albumId == '0' ? null : albumId,
    album:
        _text(row, ['AlbumName', 'album_name', 'albumName', 'albumname']) ??
        _text(album, ['name', 'album_name', 'albumName']) ??
        _text(base, ['album_name', 'albumName']),
    coverUrl: _cover(row),
    durationSeconds: duration < 10000 ? duration : duration / 1000,
    metadata: {
      'hash128': hash,
      'hash320':
          _text(audio, ['hash_320']) ?? _text(row, ['HQFileHash', 'hash_320']),
      'hashFlac':
          _text(audio, ['hash_flac']) ??
          _text(row, ['SQFileHash', 'hash_flac']),
      'hashHires':
          _text(audio, ['hash_high']) ??
          _text(row, ['ResFileHash', 'hash_high']),
    },
  );
}

Artist? _artist(Object? row) {
  final id = _text(row, ['author_id', 'AuthorID', 'AuthorId', 'authorId']);
  final name = _text(row, ['author_name', 'AuthorName', 'name', 'singername']);
  if (id == null || id == '0' || name == null) return null;
  return Artist(
    provider: 'kugou',
    id: id,
    name: name,
    pictureUrl: _cover(row),
    description: _text(row, [
      'intro',
      'description',
      'brief_desc',
      'briefDesc',
      'brief_description',
      'desc',
    ]),
  );
}

Collection? _collection(Object? row, CollectionKind kind) {
  final id = _text(
    row,
    kind == CollectionKind.album
        ? [
            'album_id',
            'albumId',
            'AlbumID',
            'musiclib_id',
            'musicLibId',
            'list_create_listid',
            'listid',
          ]
        : [
            'global_collection_id',
            'globalCollectionId',
            'global_id',
            'specialid',
            'specialId',
            'listid',
            'id',
          ],
  );
  final name = _text(row, [
    'album_name',
    'albumName',
    'specialname',
    'list_name',
    'listname',
    'name',
    'title',
    'playlist_name',
    'author_name',
  ]);
  if (id == null || name == null) return null;
  return Collection(
    provider: 'kugou',
    id: id,
    kind: kind,
    name: name,
    coverUrl: _cover(row),
    trackCount: integer(
      _text(row, [
        'count',
        'song_count',
        'songcount',
        'audio_count',
        'songnum',
        'm_count',
        'total',
        'music_num',
      ]),
    ),
    creator: _text(row, [
      'author_name',
      'list_create_username',
      'nickname',
      'creator',
      'username',
    ]),
    description: _text(row, ['intro', 'description', 'desc']),
    owned:
        kind == CollectionKind.playlist &&
        (integer(obj(row)['type']) ?? 0) == 0,
  );
}

Uri? _audioUrl(Object? raw) {
  final rows = raw is String ? [raw] : arr(raw).whereType<String>();
  for (final candidate in rows) {
    for (final text in candidate.split(RegExp(r',\s*(?=https?://)'))) {
      final uri = Uri.tryParse(text.trim());
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty)
        return uri;
    }
  }
  return null;
}

AudioSource _audio(Uri uri, AudioQuality quality) {
  final guess = RegExp(
    r'\.(mp3|flac|ogg|m4a|aac|wav)$',
    caseSensitive: false,
  ).firstMatch(uri.path)?.group(1)?.toLowerCase();
  return AudioSource(
    url: uri,
    extension:
        guess ??
        (quality.index >= AudioQuality.lossless.index ? 'flac' : 'mp3'),
    quality: quality,
  );
}
