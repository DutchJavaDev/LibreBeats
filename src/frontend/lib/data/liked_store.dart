import 'package:path_provider/path_provider.dart';
import 'package:sembast/sembast_io.dart';

/// One liked beat. Carries a full metadata snapshot so it stays playable
/// after its server is removed. Paths are relative to the app support dir,
/// absolute paths go stale on iOS (container id changes between updates).
class LikedBeat {
  final int id;
  final String sourceId;
  final String title;
  final String artist;
  final String thumbnailUrl; // remote
  final String streamingUrl; // remote
  final Duration duration;
  final DateTime likedAt;

  /// none (liked, not downloaded) | pending | done | failed
  final String state;
  final String audioPath; // relative
  final String artPath; // relative

  /// The mix the beat came from when it was liked, null for standalone
  /// likes and records from before the subtitle rule.
  final String? mixTitle;

  const LikedBeat({
    required this.id,
    required this.sourceId,
    required this.title,
    required this.artist,
    required this.thumbnailUrl,
    required this.streamingUrl,
    required this.duration,
    required this.likedAt,
    required this.state,
    required this.audioPath,
    required this.artPath,
    this.mixTitle,
  });

  String get key => '$sourceId:$id';

  bool get downloaded => state == 'done';

  LikedBeat withState(String state) => LikedBeat(
        id: id,
        sourceId: sourceId,
        title: title,
        artist: artist,
        thumbnailUrl: thumbnailUrl,
        streamingUrl: streamingUrl,
        duration: duration,
        likedAt: likedAt,
        state: state,
        audioPath: audioPath,
        artPath: artPath,
        mixTitle: mixTitle,
      );

  // same field names as the catalog cache where they overlap
  Map<String, Object?> toJson() => {
        'id': id,
        'sourceid': sourceId,
        'title': title,
        'artist': artist,
        'thumbnailurl': thumbnailUrl,
        'streamingurl': streamingUrl,
        'duration': duration.inSeconds,
        'likedat': likedAt.toIso8601String(),
        'state': state,
        'audiopath': audioPath,
        'artpath': artPath,
        'mixtitle': mixTitle,
      };

  static LikedBeat fromJson(Map<String, Object?> json) => LikedBeat(
        id: json['id'] as int,
        sourceId: json['sourceid'] as String? ?? 'sample',
        title: json['title'] as String? ?? '',
        artist: json['artist'] as String? ?? '',
        thumbnailUrl: json['thumbnailurl'] as String? ?? '',
        streamingUrl: json['streamingurl'] as String? ?? '',
        duration: Duration(seconds: json['duration'] as int? ?? 0),
        likedAt: DateTime.tryParse(json['likedat'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        state: json['state'] as String? ?? 'none',
        audioPath: json['audiopath'] as String? ?? '',
        artPath: json['artpath'] as String? ?? '',
        mixTitle: json['mixtitle'] as String?,
      );
}

/// A liked beatmix: the mix metadata plus a snapshot of its beats, each
/// with its own download state. The snapshot keeps the mix playable after
/// its server is gone. Beats here do not show up in Liked Songs.
///
/// [offline] is the per-mix "available offline" switch. Only an offline
/// mix keeps its beats on disk.
class LikedMix {
  final int id;
  final String sourceId;
  final String title;
  final String thumbnailUrl; // remote
  final String artPath; // relative, the mix cover on disk
  final DateTime likedAt;
  final List<LikedBeat> beats;
  final bool offline;

  const LikedMix({
    required this.id,
    required this.sourceId,
    required this.title,
    required this.thumbnailUrl,
    required this.artPath,
    required this.likedAt,
    required this.beats,
    this.offline = false,
  });

  String get key => '$sourceId:$id';

  int get downloadedCount => beats.where((b) => b.downloaded).length;

  bool get complete => beats.every((b) => b.downloaded);

  LikedMix withBeats(List<LikedBeat> beats) => LikedMix(
        id: id,
        sourceId: sourceId,
        title: title,
        thumbnailUrl: thumbnailUrl,
        artPath: artPath,
        likedAt: likedAt,
        beats: beats,
        offline: offline,
      );

  LikedMix withOffline(bool offline) => LikedMix(
        id: id,
        sourceId: sourceId,
        title: title,
        thumbnailUrl: thumbnailUrl,
        artPath: artPath,
        likedAt: likedAt,
        beats: beats,
        offline: offline,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'sourceid': sourceId,
        'title': title,
        'thumbnailurl': thumbnailUrl,
        'artpath': artPath,
        'likedat': likedAt.toIso8601String(),
        'offline': offline,
        'beats': [for (final b in beats) b.toJson()],
      };

  static LikedMix fromJson(Map<String, Object?> json) => LikedMix(
        id: json['id'] as int,
        sourceId: json['sourceid'] as String? ?? 'sample',
        title: json['title'] as String? ?? '',
        thumbnailUrl: json['thumbnailurl'] as String? ?? '',
        artPath: json['artpath'] as String? ?? '',
        likedAt: DateTime.tryParse(json['likedat'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        offline: json['offline'] as bool? ?? false,
        beats: [
          for (final b in (json['beats'] as List<dynamic>? ?? []))
            LikedBeat.fromJson((b as Map).cast<String, Object?>())
        ],
      );
}

/// A beat the user does not want to hear. Client-side only, it hides the
/// beat everywhere and keeps its files off the device.
class DislikedBeat {
  final int id;
  final String sourceId;
  final String title;
  final String artist;
  final DateTime dislikedAt;

  const DislikedBeat({
    required this.id,
    required this.sourceId,
    required this.title,
    required this.artist,
    required this.dislikedAt,
  });

  String get key => '$sourceId:$id';

  Map<String, Object?> toJson() => {
        'id': id,
        'sourceid': sourceId,
        'title': title,
        'artist': artist,
        'dislikedat': dislikedAt.toIso8601String(),
      };

  static DislikedBeat fromJson(Map<String, Object?> json) => DislikedBeat(
        id: json['id'] as int,
        sourceId: json['sourceid'] as String? ?? 'sample',
        title: json['title'] as String? ?? '',
        artist: json['artist'] as String? ?? '',
        dislikedAt: DateTime.tryParse(json['dislikedat'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );
}

/// Liked beats, liked beatmixes and dislikes on disk, a sembast database in
/// the app support dir.
class LikedStore {
  LikedStore({Database? database}) : _database = database;

  /// 1 was the unversioned original, 2 added the offline flag, the 'none'
  /// state and the dislikes store.
  static const version = 2;

  Database? _database;
  static final _records = stringMapStoreFactory.store('liked');
  static final _mixes = stringMapStoreFactory.store('likedmix');
  static final _dislikes = stringMapStoreFactory.store('disliked');

  Future<Database> _db() async {
    if (_database != null) return _database!;
    final dir = await getApplicationSupportDirectory();
    _database =
        await openFile(databaseFactoryIo, '${dir.path}/librebeats_liked.db');
    return _database!;
  }

  /// Opens the database at [path] at the current [version], running
  /// [migrate] when the file was written by an older build.
  static Future<Database> openFile(DatabaseFactory factory, String path) =>
      factory.openDatabase(path, version: version, onVersionChanged: migrate);

  /// v1 -> v2. Before this change, liking a mix downloaded it, so every
  /// liked mix becomes offline. Pending and failed liked songs were the old
  /// retry loop, they become 'none' (liked, not downloaded) instead. Fresh
  /// installs have no data to move. Safe to run twice.
  static Future<void> migrate(
      Database db, int oldVersion, int newVersion) async {
    if (oldVersion == 0 || oldVersion >= 2) return;

    for (final row in await _mixes.find(db)) {
      if (row.value['offline'] != true) {
        await _mixes.record(row.key).update(db, {'offline': true});
      }
    }
    for (final row in await _records.find(db)) {
      final state = row.value['state'];
      if (state == 'pending' || state == 'failed') {
        await _records.record(row.key).update(db, {'state': 'none'});
      }
    }
  }

  /// Newest like first.
  Future<List<LikedBeat>> all() async {
    final rows = await _records.find(await _db(),
        finder: Finder(sortOrders: [SortOrder('likedat', false)]));
    return [for (final r in rows) LikedBeat.fromJson(r.value)];
  }

  Future<LikedBeat?> find(String key) async {
    final row = await _records.record(key).get(await _db());
    return row == null ? null : LikedBeat.fromJson(row);
  }

  Future<void> put(LikedBeat beat) async {
    await _records.record(beat.key).put(await _db(), beat.toJson());
  }

  Future<void> remove(String key) async {
    await _records.record(key).delete(await _db());
  }

  /// Newest liked mix first.
  Future<List<LikedMix>> allMixes() async {
    final rows = await _mixes.find(await _db(),
        finder: Finder(sortOrders: [SortOrder('likedat', false)]));
    return [for (final r in rows) LikedMix.fromJson(r.value)];
  }

  Future<LikedMix?> findMix(String key) async {
    final row = await _mixes.record(key).get(await _db());
    return row == null ? null : LikedMix.fromJson(row);
  }

  Future<void> putMix(LikedMix mix) async {
    await _mixes.record(mix.key).put(await _db(), mix.toJson());
  }

  Future<void> removeMix(String key) async {
    await _mixes.record(key).delete(await _db());
  }

  /// Newest dislike first.
  Future<List<DislikedBeat>> allDislikes() async {
    final rows = await _dislikes.find(await _db(),
        finder: Finder(sortOrders: [SortOrder('dislikedat', false)]));
    return [for (final r in rows) DislikedBeat.fromJson(r.value)];
  }

  Future<DislikedBeat?> findDislike(String key) async {
    final row = await _dislikes.record(key).get(await _db());
    return row == null ? null : DislikedBeat.fromJson(row);
  }

  Future<void> putDislike(DislikedBeat beat) async {
    await _dislikes.record(beat.key).put(await _db(), beat.toJson());
  }

  Future<void> removeDislike(String key) async {
    await _dislikes.record(key).delete(await _db());
  }

  Future<void> clearDislikes() async {
    await _dislikes.delete(await _db());
  }

  /// Wipes liked songs and liked mixes. Dislikes are a preference and stay,
  /// use [clearDislikes] for those.
  Future<void> clear() async {
    final db = await _db();
    await _records.delete(db);
    await _mixes.delete(db);
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
