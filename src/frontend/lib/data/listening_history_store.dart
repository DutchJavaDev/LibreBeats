import 'package:path_provider/path_provider.dart';
import 'package:sembast/sembast_io.dart';

/// Local calendar day as 'yyyy-MM-dd', the key used for per-day queries.
String dayKeyOf(DateTime local) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${local.year.toString().padLeft(4, '0')}-'
      '${two(local.month)}-${two(local.day)}';
}

/// ISO 8601 with the local UTC offset, e.g. 2026-11-29T21:04:10.000+01:00.
/// DateTime.toIso8601String() drops the offset for local times.
String isoWithOffset(DateTime local) {
  final offset = local.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final abs = offset.abs();
  final hh = abs.inHours.toString().padLeft(2, '0');
  final mm = (abs.inMinutes % 60).toString().padLeft(2, '0');
  return '${local.toIso8601String()}$sign$hh:$mm';
}

/// One play of one track, written when the play counts. Carries a snapshot
/// of the track so the history stays readable after its server is removed.
class PlayEvent {
  final DateTime playedAt; // local time
  final String sourceId;
  final int id;
  final String title;
  final String artist;

  /// Length of the track.
  final int durationSeconds;

  /// Seconds listened at the moment the play counted (30s, or half a shorter
  /// track). Rows written before this field existed have none, and read as
  /// [durationSeconds].
  final int listenedSeconds;

  /// The mix it was played from, null when played outside a mix.
  final String? mixKey;
  final String? mixTitle;
  final String? mixSourceId;

  PlayEvent({
    required this.playedAt,
    required this.sourceId,
    required this.id,
    required this.title,
    required this.artist,
    required this.durationSeconds,
    int? listenedSeconds,
    this.mixKey,
    this.mixTitle,
    this.mixSourceId,
  }) : listenedSeconds = listenedSeconds ?? durationSeconds;

  String get key => '$sourceId:$id';

  Map<String, Object?> toJson() => {
        'playedat': isoWithOffset(playedAt),
        'sourceid': sourceId,
        'id': id,
        'title': title,
        'artist': artist,
        'durationseconds': durationSeconds,
        'listenedseconds': listenedSeconds,
        'mixkey': mixKey,
        'mixtitle': mixTitle,
        'mixsourceid': mixSourceId,
      };

  static PlayEvent fromJson(Map<String, Object?> json) => PlayEvent(
        playedAt: (DateTime.tryParse(json['playedat'] as String? ?? '') ??
                DateTime.fromMillisecondsSinceEpoch(0))
            .toLocal(),
        sourceId: json['sourceid'] as String? ?? 'sample',
        id: json['id'] as int,
        title: json['title'] as String? ?? '',
        artist: json['artist'] as String? ?? '',
        durationSeconds: json['durationseconds'] as int? ?? 0,
        // missing on rows written before listenedseconds existed
        listenedSeconds: json['listenedseconds'] as int?,
        mixKey: json['mixkey'] as String?,
        mixTitle: json['mixtitle'] as String?,
        mixSourceId: json['mixsourceid'] as String?,
      );
}

/// Every counted play, append-only, in its own sembast database in the app
/// support dir. Stays on the device.
class ListeningHistoryStore {
  ListeningHistoryStore({Database? database}) : _database = database;

  Database? _database;
  static final _plays = intMapStoreFactory.store('plays');

  Future<Database> _db() async {
    if (_database != null) return _database!;
    final dir = await getApplicationSupportDirectory();
    _database = await databaseFactoryIo
        .openDatabase('${dir.path}/librebeats_history.db');
    return _database!;
  }

  /// Appends [event]. sembast assigns the key, nothing is overwritten.
  Future<void> add(PlayEvent event) async {
    await _plays.add(await _db(), {
      ...event.toJson(),
      // epoch ms drives the range filter and sort, the ISO string keeps the offset
      'epochms': event.playedAt.millisecondsSinceEpoch,
      'day': dayKeyOf(event.playedAt),
    });
  }

  /// Plays with from <= playedAt < to, oldest first.
  Future<List<PlayEvent>> between(DateTime from, DateTime to) async {
    final rows = await _plays.find(await _db(),
        finder: Finder(
          filter: Filter.and([
            Filter.greaterThanOrEquals('epochms', from.millisecondsSinceEpoch),
            Filter.lessThan('epochms', to.millisecondsSinceEpoch),
          ]),
          sortOrders: [SortOrder('epochms')],
        ));
    return [for (final r in rows) PlayEvent.fromJson(r.value)];
  }

  Future<int> count() async => _plays.count(await _db());

  /// Wipes the whole history. No UI calls this yet.
  Future<void> clear() async {
    await _plays.delete(await _db());
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
