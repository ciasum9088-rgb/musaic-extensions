part of '../musaic_qq.dart';

// QQ Music response structures translated from Folia-rust (AGPL-3.0-only).
({String mid, String numeric, String media}) _songKey(String id) {
  final parts = id.split('-');
  return (
    mid: parts.first,
    numeric: parts.elementAtOrNull(1) ?? '',
    media: parts.elementAtOrNull(2) ?? '',
  );
}

String? _albumCover(String? mid) => mid == null || mid.isEmpty
    ? null
    : 'https://y.gtimg.cn/music/photo_new/T002M000$mid.jpg';
String _cover(String url) => url.startsWith('//')
    ? 'https:$url'
    : url.replaceFirst('http://', 'https://');
int? _searchTotal(JsonObject result) =>
    integer(at(result, 'meta/sum')) ?? integer(at(result, 'meta/estimate_sum'));

List<ArtistCredit> _artists(Object? raw) {
  final row = obj(raw);
  return [
    for (final artist in arr(row['singer'] ?? row['singers'] ?? row['artists']))
      if (_text(artist, ['name', 'title', 'singername', 'singerName'])
          case final name?)
        ArtistCredit(
          id:
              _text(artist, ['mid', 'singermid', 'singerMid', 'singerMID']) ??
              '',
          name: name,
        ),
  ];
}

Track? _track(Object? value) {
  var row = obj(value);
  for (final key in ['songInfo', 'track', 'data', 'musicData']) {
    if (_text(row[key], ['mid', 'songmid', 'songMid']) != null) {
      row = obj(row[key]);
      break;
    }
  }
  final mid = _text(row, ['mid', 'songmid', 'songMid']);
  if (mid == null) return null;
  final numeric = _text(row, ['id', 'songid', 'songId']) ?? '';
  final album = obj(row['album']);
  final media =
      _text(row['file'], ['media_mid', 'mediaMid']) ??
      _text(row, ['strMediaMid', 'mediaMid', 'media_mid']) ??
      '';
  final albumId =
      _text(album, ['mid', 'albummid', 'albumMid']) ??
      _text(row, ['albummid', 'albumMid']);
  final picture = _text(album, ['coverUrl', 'picUrl']);
  final artists = _artists(row);
  return Track.create(
    provider: 'qq',
    id: '$mid-${RegExp(r'^\d+$').hasMatch(numeric) ? numeric : ''}-$media',
    title: _text(row, ['title', 'name', 'songname']) ?? '',
    albumId: albumId,
    album:
        _text(album, ['name', 'title', 'albumname']) ??
        _text(row, ['albumname', 'albumName']),
    artist: artists.isEmpty
        ? null
        : artists.map((value) => value.name).join(' / '),
    artists: artists,
    coverUrl: picture == null ? _albumCover(albumId) : _cover(picture),
    durationSeconds:
        double.tryParse(_text(row, ['interval', 'duration']) ?? '') ?? 0,
  );
}

List<Track> _tracks(Object? raw) {
  final records = <String, Track>{};
  for (final row in arr(raw).map(_track).nonNulls) {
    records.putIfAbsent(row.id, () => row);
  }
  return records.values.toList();
}

Artist? _artist(Object? row) {
  final mid = _text(row, ['mid', 'singermid', 'singerMid', 'singerMID']);
  final name = _text(row, ['name', 'singername', 'singerName']);
  if (mid == null || name == null) return null;
  final picture = _text(row, ['singerPic', 'picUrl', 'pic']);
  return Artist(
    provider: 'qq',
    id: mid,
    name: name,
    pictureUrl: picture == null
        ? 'https://y.gtimg.cn/music/photo_new/T001R800x800M000$mid.jpg'
        : _cover(picture),
    description: _text(row, ['singer_brief', 'desc', 'description']),
  );
}

Collection? _album(Object? row) {
  final mid = _text(row, [
    'albumMid',
    'albummid',
    'album_mid',
    'albumMID',
    'mid',
  ]);
  final name = _text(row, [
    'album_name',
    'albumName',
    'albumname',
    'name',
    'title',
  ]);
  if (mid == null || name == null) return null;
  final raw = _text(row, [
    'picUrl',
    'coverUrl',
    'cover',
    'albumPic',
    'picurl',
    'pic',
  ]);
  final artists = _artists(row);
  return Collection(
    provider: 'qq',
    id: mid,
    kind: CollectionKind.album,
    name: name,
    coverUrl: raw == null ? _albumCover(mid) : _cover(raw),
    trackCount: integer(
      _text(row, [
        'song_count',
        'song_count_total',
        'songnum',
        'songNum',
        'totalNum',
        'total_song_num',
        'total',
      ]),
    ),
    creator: artists.isEmpty
        ? _text(row, ['singername', 'singerName', 'singer_name'])
        : artists.map((artist) => artist.name).join(', '),
    description: _text(row, ['desc', 'description', 'intro']),
  );
}

Collection? _playlist(Object? raw, {bool owned = false}) {
  final row = obj(raw);
  final data = row['playlist'] ?? row['diss'] ?? row['playlistInfo'] ?? raw;
  final global = _text(data, [
    'disstid',
    'tid',
    'dissid',
    'playlistId',
    'playlist_id',
  ]);
  final dir = _text(data, ['dirId', 'dirid', 'dir_id']);
  final liked = owned && dir == '201';
  final id = global != null && global != '0' && !liked
      ? global
      : (dir == null ? _text(data, ['id']) : 'dir-$dir');
  final name = _text(data, [
    'dissname',
    'dirName',
    'dir_name',
    'dirname',
    'name',
    'title',
  ]);
  if (id == null || name == null) return null;
  final pic =
      _text(data, [
        'diss_cover',
        'bigpicUrl',
        'picUrl',
        'coverUrl',
        'cover_url',
        'picurl',
        'logo',
        'pic',
        'cover',
      ]) ??
      _text(obj(data)['cover'], [
        'default_url',
        'big_url',
        'medium_url',
        'small_url',
      ]);
  return Collection(
    provider: 'qq',
    id: id,
    kind: CollectionKind.playlist,
    name: name,
    coverUrl: pic == null ? null : _cover(pic),
    trackCount: integer(
      _text(data, [
        'songnum',
        'songNum',
        'song_num',
        'songcount',
        'song_cnt',
        'trackCount',
      ]),
    ),
    creator:
        _text(obj(data)['creator'], ['nick', 'nickname', 'name']) ??
        _text(data, ['creator', 'nick', 'nickname', 'creator_name']),
    description: _text(data, ['desc', 'description']),
    owned: owned && !liked,
  );
}
