import 'dart:convert';
import 'dart:typed_data';

typedef JsonObject = Map<String, Object?>;

List<T> readList<T>(Object? value, T Function(JsonObject) fromJson) =>
    List.unmodifiable(
      (value as List).map((item) => fromJson(item as JsonObject)),
    );

T? readOptional<T>(Object? value, T Function(JsonObject) fromJson) =>
    value == null ? null : fromJson(value as JsonObject);

enum AudioQuality { standard, high, ultra, lossless, hires }

enum CollectionKind { playlist, album, dailySongs, personalFm }

enum ExploreKind { dailySongs, dailyPlaylists, charts, block }

enum LoginStatus { waiting, scanned, confirmed, expired, failed }

final class Page<T> {
  Page({
    required List<T> items,
    required this.nextOffset,
    this.hasMore = false,
    this.total,
  }) : items = List.unmodifiable(items);

  Page.fromJson(JsonObject json, T Function(JsonObject) decode)
    : items = readList(json['items'], decode),
      total = json['total'] as int?,
      hasMore = json['hasMore'] as bool,
      nextOffset = json['nextOffset'] as int;

  final List<T> items;
  final int? total;
  final bool hasMore;
  final int nextOffset;
}

final class Track {
  factory Track.create({
    required String provider,
    required String id,
    required String title,
    String? artist,
    String? album,
    String? albumId,
    String? coverUrl,
    double durationSeconds = 0,
    List<ArtistCredit> artists = const [],
    JsonObject metadata = const {},
  }) => Track.fromJson({
    'online': {'id': id, 'provider': provider},
    'title': title,
    'artist': artist,
    'album': album,
    'cover_url': coverUrl,
    'duration': durationSeconds,
    'online_info': {
      'album_id': albumId,
      'artists': [
        for (final credit in artists) {'id': credit.id, 'name': credit.name},
      ],
    },
    'metadata': metadata,
  });

  Track.fromJson(JsonObject json)
    : _wire = jsonEncode(json),
      id = (json['online'] as JsonObject)['id'] as String,
      provider = (json['online'] as JsonObject)['provider'] as String,
      title = json['title'] as String,
      artist = json['artist'] as String?,
      album = json['album'] as String?,
      albumId = (json['online_info'] as JsonObject?)?['album_id'] as String?,
      albumArtist = json['album_artist'] as String?,
      coverUrl = json['cover_url'] as String?,
      durationSeconds = (json['duration'] as num).toDouble(),
      metadata = Map.unmodifiable(json['metadata'] as JsonObject? ?? const {}),
      artists = readList(
        (json['online_info'] as JsonObject?)?['artists'] ?? [],
        ArtistCredit.fromJson,
      );

  /// Use a platform song ID directly when catalog metadata is unavailable.
  factory Track.reference({required String provider, required String id}) =>
      Track.fromJson({
        'id': 0,
        'path': '',
        'title': '',
        'duration': 0.0,
        'online': {'provider': provider, 'id': id},
      });

  final String _wire;
  final String id;
  final String provider;
  final String title;
  final String? artist;
  final String? album;
  final String? albumId;
  final String? albumArtist;
  final String? coverUrl;
  final double durationSeconds;
  final List<ArtistCredit> artists;
  final JsonObject metadata;

  /// Includes the provider metadata needed to resolve audio and catalog entries.
  JsonObject toJson() => jsonDecode(_wire) as JsonObject;
}

final class Collection {
  const Collection({
    required this.provider,
    required this.id,
    required this.kind,
    this.name = '',
    this.coverUrl,
    this.trackCount,
    this.creator,
    this.description,
    this.owned = false,
  });

  Collection.fromJson(JsonObject json)
    : this(
        provider: json['provider'] as String,
        id: json['id'] as String,
        kind: CollectionKind.values.byName(json['kind'] as String),
        name: json['name'] as String,
        coverUrl: json['coverUrl'] as String?,
        trackCount: json['trackCount'] as int?,
        creator: json['creator'] as String?,
        description: json['description'] as String?,
        owned: json['owned'] as bool,
      );

  final String provider;
  final String id;
  final CollectionKind kind;
  final String name;
  final String? coverUrl;
  final int? trackCount;
  final String? creator;
  final String? description;
  final bool owned;

  JsonObject toJson() => {
    'provider': provider,
    'id': id,
    'kind': kind.name,
    'name': name,
    'coverUrl': coverUrl,
    'trackCount': trackCount,
    'creator': creator,
    'description': description,
    'owned': owned,
  };
}

final class LoginChallenge {
  LoginChallenge({
    required this.key,
    this.qrUrl,
    this.browserUrl,
    List<int>? imageBytes,
  }) : imageBytes = imageBytes == null
           ? null
           : Uint8List.fromList(imageBytes).asUnmodifiableView();

  final String key;
  final Uri? browserUrl;

  /// Encode this URL into a QR code for the user to scan.
  final Uri? qrUrl;

  /// Provider-rendered QR image. Can be used directly with Flutter Image.memory.
  final Uint8List? imageBytes;
}

final class ProviderInfo {
  const ProviderInfo({required this.id, required this.displayName});

  ProviderInfo.fromJson(JsonObject json)
    : id = json['id'] as String,
      displayName = json['displayName'] as String;

  final String id;
  final String displayName;
}

final class ProviderCapabilities {
  const ProviderCapabilities({
    this.artistSearch = false,
    this.artists = false,
    this.albums = false,
    this.likes = false,
    this.playlistTrackMutations = false,
    this.createPlaylist = false,
    this.dailySongs = false,
    this.audioQualities = const [],
  });

  ProviderCapabilities.fromJson(JsonObject json)
    : artistSearch = json['artistSearch'] as bool,
      artists = json['artists'] as bool,
      albums = json['albums'] as bool,
      likes = json['likes'] as bool,
      playlistTrackMutations = json['playlistTrackMutations'] as bool,
      createPlaylist = json['createPlaylist'] as bool,
      dailySongs = json['dailySongs'] as bool,
      audioQualities = List.unmodifiable(
        (json['audioQualities'] as List).cast<String>().map(
          AudioQuality.values.byName,
        ),
      );

  final bool artistSearch;
  final bool artists;
  final bool albums;
  final bool likes;
  final bool playlistTrackMutations;
  final bool createPlaylist;
  final bool dailySongs;
  final List<AudioQuality> audioQualities;
}

final class ArtistCredit {
  const ArtistCredit({required this.id, required this.name});

  ArtistCredit.fromJson(JsonObject json)
    : id = json['id'] as String,
      name = json['name'] as String;

  final String id;
  final String name;
}

final class Artist {
  const Artist({
    required this.provider,
    required this.id,
    required this.name,
    this.pictureUrl,
    this.description,
  });

  Artist.fromJson(JsonObject json)
    : provider = json['provider'] as String,
      id = json['id'] as String,
      name = json['name'] as String,
      pictureUrl = json['pictureUrl'] as String?,
      description = json['description'] as String?;

  final String provider;
  final String id;
  final String name;
  final String? pictureUrl;
  final String? description;
}

final class TrackCatalog {
  TrackCatalog({required List<ArtistCredit> artists, this.album})
    : artists = List.unmodifiable(artists);

  TrackCatalog.fromJson(JsonObject json)
    : artists = readList(json['artists'], ArtistCredit.fromJson),
      album = readOptional(json['album'], Collection.fromJson);

  final List<ArtistCredit> artists;
  final Collection? album;
}

final class AudioSource {
  const AudioSource({
    required this.url,
    required this.extension,
    required this.quality,
    this.preview = false,
  });

  AudioSource.fromJson(JsonObject json)
    : url = Uri.parse(json['url'] as String),
      extension = json['extension'] as String,
      preview = json['preview'] as bool,
      quality = AudioQuality.values.byName(json['quality'] as String);

  final Uri url;
  final String extension;
  final bool preview;
  final AudioQuality quality;
}

final class Lyrics {
  Lyrics({
    required List<LyricLine> lines,
    this.title,
    this.artist,
    this.wordTimed = false,
  }) : lines = List.unmodifiable(lines);

  Lyrics.fromJson(JsonObject json)
    : lines = readList(json['lines'], LyricLine.fromJson),
      title = json['title'] as String?,
      artist = json['artist'] as String?,
      wordTimed = json['word_timed'] as bool;

  final List<LyricLine> lines;
  final String? title;
  final String? artist;
  final bool wordTimed;
}

final class LyricLine {
  const LyricLine({
    required this.text,
    required this.start,
    required this.end,
    this.translation,
    this.romanization,
    this.songPart,
    this.blockIndex,
    this.isChorus = false,
    this.agentId,
    this.words = const [],
    this.backgroundVocals = const [],
  });

  LyricLine.fromJson(JsonObject json)
    : text = json['text'] as String,
      start = (json['start'] as num).toDouble(),
      end = (json['end'] as num).toDouble(),
      translation = json['translation'] as String?,
      romanization = json['romanization'] as String?,
      songPart = json['song_part'] as String?,
      blockIndex = json['block_index'] as int?,
      isChorus = json['is_chorus'] as bool,
      agentId = json['agent_id'] as String?,
      words = readList(json['words'], LyricWord.fromJson),
      backgroundVocals = readList(
        json['background_vocals'],
        BackgroundVocal.fromJson,
      );

  final String text;
  final double start;
  final double end;
  final String? translation;
  final String? romanization;
  final String? songPart;
  final int? blockIndex;
  final bool isChorus;
  final String? agentId;
  final List<LyricWord> words;
  final List<BackgroundVocal> backgroundVocals;
}

final class LyricWord {
  const LyricWord({required this.text, required this.start, required this.end});

  LyricWord.fromJson(JsonObject json)
    : text = json['text'] as String,
      start = (json['start'] as num).toDouble(),
      end = (json['end'] as num).toDouble();

  final String text;
  final double start;
  final double end;
}

final class BackgroundVocal {
  BackgroundVocal.fromJson(JsonObject json)
    : text = json['text'] as String,
      start = (json['start'] as num).toDouble(),
      end = (json['end'] as num).toDouble(),
      translation = json['translation'] as String?,
      romanization = json['romanization'] as String?,
      agentId = json['agent_id'] as String?,
      words = readList(json['words'], LyricWord.fromJson);

  final String text;
  final double start;
  final double end;
  final String? translation;
  final String? romanization;
  final String? agentId;
  final List<LyricWord> words;
}

final class ChorusRange {
  const ChorusRange({required this.start, required this.end});

  ChorusRange.fromJson(JsonObject json)
    : start = (json['start'] as num).toDouble(),
      end = (json['end'] as num).toDouble();

  final double start;
  final double end;
}

final class LoginMethod {
  const LoginMethod({required this.id, required this.labelKey});

  LoginMethod.fromJson(JsonObject json)
    : id = json['id'] as String,
      labelKey = json['labelKey'] as String;

  final String id;
  final String labelKey;
}

final class LoginResult {
  const LoginResult({required this.status, this.code, this.message});

  LoginResult.fromJson(JsonObject json)
    : status = LoginStatus.values.byName(json['status'] as String),
      code = json['code'] as int?,
      message = json['message'] as String?;

  final LoginStatus status;
  final int? code;
  final String? message;
}

final class Account {
  const Account({
    required this.id,
    required this.nickname,
    this.avatarUrl,
    this.vip = false,
  });

  Account.fromJson(JsonObject json)
    : id = json['id'] as String,
      nickname = json['nickname'] as String,
      avatarUrl = json['avatarUrl'] as String?,
      vip = json['vip'] as bool;

  final String id;
  final String nickname;
  final String? avatarUrl;
  final bool vip;
}

final class CollectionDetail {
  const CollectionDetail({
    this.artists = const [],
    this.tracks = const [],
    this.subscribed,
    this.owner,
    this.publishedAt,
  });

  CollectionDetail.fromJson(JsonObject json)
    : artists = readList(json['artists'], ArtistCredit.fromJson),
      tracks = readList(json['tracks'], Track.fromJson),
      subscribed = json['subscribed'] as bool?,
      owner = json['owner'] as String?,
      publishedAt = switch (json['published']) {
        int ms => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
        _ => null,
      };

  final List<ArtistCredit> artists;
  final List<Track> tracks;
  final bool? subscribed;
  final String? owner;
  final DateTime? publishedAt;
}

final class RadioFeed {
  const RadioFeed({
    this.personalFm = const [],
    this.dailySongs = const [],
    this.recommended = const [],
    this.partial = false,
  });

  RadioFeed.fromJson(JsonObject json)
    : personalFm = readList(json['personalFm'], Track.fromJson),
      dailySongs = readList(json['dailySongs'], Track.fromJson),
      recommended = readList(json['recommended'], Collection.fromJson),
      partial = json['partial'] as bool;

  final List<Track> personalFm;
  final List<Track> dailySongs;
  final List<Collection> recommended;
  final bool partial;
}

final class ExploreSection {
  const ExploreSection({
    required this.key,
    required this.kind,
    this.title,
    required this.entries,
  });

  ExploreSection.fromJson(JsonObject json)
    : key = json['key'] as String,
      kind = ExploreKind.values.byName(json['kind'] as String),
      title = json['title'] as String?,
      entries = readList(json['entries'], ExploreEntry.fromJson);

  final String key;
  final ExploreKind kind;
  final String? title;
  final List<ExploreEntry> entries;
}

final class ExploreEntry {
  const ExploreEntry.track(Track this.track) : collection = null;
  const ExploreEntry.collection(Collection this.collection) : track = null;

  ExploreEntry.fromJson(JsonObject json)
    : track = readOptional(json['track'], Track.fromJson),
      collection = readOptional(json['collection'], Collection.fromJson);

  final Track? track;
  final Collection? collection;
}
