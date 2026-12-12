import 'package:musaic_public_catalog/catalog.dart';
import 'package:musaic_qq/musaic_qq.dart';

const _mid = r'[A-Za-z0-9]{1,32}';
const catalog = CatalogSpec(
  id: 'qq',
  name: 'QQ 音乐',
  trackIdPattern: r'[A-Za-z0-9]{1,32}-[0-9]{0,20}-[A-Za-z0-9]{0,32}',
  artistIdPattern: _mid,
  albumIdPattern: _mid,
);

CatalogRelay createRelay(MusicSdk sdk) {
  final source = QqMusicSdk(sdk);
  return CatalogRelay(
    catalog,
    source,
    track: (id) async {
      final track = await source.trackDetails(id);
      if (track == null || track.id == id) return track;
      // Search may omit the optional numeric or media part of the same MID.
      final requested = id.split('-');
      final canonical = track.id.split('-');
      if (requested[1].isNotEmpty && requested[1] != canonical[1]) return null;
      if (requested[2].isNotEmpty &&
          canonical[2].isNotEmpty &&
          requested[2] != canonical[2])
        return null;
      return Track.create(
        provider: track.provider,
        id: id,
        title: track.title,
        artist: track.artist,
        artists: track.artists,
        album: track.album,
        albumId: track.albumId,
        coverUrl: track.coverUrl,
        durationSeconds: track.durationSeconds,
        metadata: track.metadata,
      );
    },
    albumTracks: (id, {required limit, required offset}) async {
      final detail = await source.collectionDetail(
        Collection(
          provider: 'qq',
          id: id,
          kind: CollectionKind.album,
          name: '',
        ),
      );
      final items = detail.tracks.skip(offset).take(limit).toList();
      final next = offset + items.length;
      return Page<Track>(
        items: items,
        total: detail.tracks.length,
        hasMore: next < detail.tracks.length,
        nextOffset: next,
      );
    },
  );
}
