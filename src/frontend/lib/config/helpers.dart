import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/models/store_models.dart';

typedef VoidCallbackUpdateProgress = void Function(double, Beat);

final RegExp fetchSourceAndIdExpression =
    RegExp(r'^https?://([^.]+)\.supabase\.co:(\d+)$');

/// Offline downloads are Android-only: the servers ship Opus, which iOS can
/// not decode, and web has no file system. Check this before any download or
/// offline UI. kIsWeb comes first so web never reaches defaultTargetPlatform.
bool get offlineSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

// ignore: non_constant_identifier_names
void PrintLog(Object? object) {
  if (kDebugMode) {
    print("[LIBRE-BEATS]: $object");
  } else {
    // Write to a log file or send to a logging service in production
  }
}

const int playStateVersion = 2;

Map<String, dynamic> playStateRecordToJson(PlayStateRecord r) => {
      'version': playStateVersion,
      'beat': beatToJson(r.beat),
      'position_ms': r.position.inMilliseconds,
      'queue_kind': r.kind.name,
      'queue_sourceid': r.queueSourceId,
      'queue_id': r.queueId,
      'queue_title': r.queueTitle,
      'queue': [for (final b in r.queue) beatToJson(b)],
      'order': r.order,
      'index': r.index,
      'shuffle': r.shuffle,
      'repeat': r.repeat.name,
      'volume': r.volume,
    };

/// Throws on anything it does not recognise, the store treats that as no
/// saved state.
PlayStateRecord playStateRecordFromJson(Map<String, dynamic> json) {
  if (json['version'] != playStateVersion) {
    throw const FormatException('unknown play state version');
  }
  return PlayStateRecord(
    beat: beatFromJson(json['beat']),
    position: Duration(milliseconds: json['position_ms'] as int),
    kind: QueueKind.values.byName(json['queue_kind'] as String),
    queueSourceId: json['queue_sourceid'] as String,
    queueId: json['queue_id'] as int,
    queueTitle: json['queue_title'] as String,
    queue: [for (final b in json['queue'] as List<dynamic>) beatFromJson(b)],
    order: [for (final k in json['order'] as List<dynamic>) k as String],
    index: json['index'] as int,
    shuffle: json['shuffle'] as bool,
    repeat: LoopMode.values.byName(json['repeat'] as String),
    volume: (json['volume'] as num).toDouble(),
  );
}

/// The queue part of the split save: everything except the volume and the
/// position, which live in [playPositionRecordToJson]. The position stays
/// here too, as the fallback when the position key is missing or names a
/// track that is not in the queue.
const int playSplitVersion = 4;

Map<String, dynamic> playQueueRecordToJson(PlayStateRecord r) => {
      'version': playSplitVersion,
      'beat': beatToJson(r.beat),
      'position_ms': r.position.inMilliseconds,
      'queue_kind': r.kind.name,
      'queue_sourceid': r.queueSourceId,
      'queue_id': r.queueId,
      'queue_title': r.queueTitle,
      'queue': [for (final b in r.queue) beatToJson(b)],
      'order': r.order,
      'index': r.index,
      'shuffle': r.shuffle,
      'repeat': r.repeat.name,
      'queue_revision': r.queueRevision,
    };

/// Volume is filled in by the caller, the queue record does not carry it.
PlayStateRecord playQueueRecordFromJson(Map<String, dynamic> json) {
  if (json['version'] != 3 && json['version'] != playSplitVersion) {
    throw const FormatException('unknown play queue version');
  }
  return PlayStateRecord(
    beat: beatFromJson(json['beat']),
    position: Duration(milliseconds: json['position_ms'] as int),
    kind: QueueKind.values.byName(json['queue_kind'] as String),
    queueSourceId: json['queue_sourceid'] as String,
    queueId: json['queue_id'] as int,
    queueTitle: json['queue_title'] as String,
    queue: [for (final b in json['queue'] as List<dynamic>) beatFromJson(b)],
    order: [for (final k in json['order'] as List<dynamic>) k as String],
    index: json['index'] as int,
    shuffle: json['shuffle'] as bool,
    repeat: LoopMode.values.byName(json['repeat'] as String),
    volume: 0,
    queueRevision: json['queue_revision'] as String? ?? '',
  );
}

Map<String, dynamic> playPositionRecordToJson(PlayPositionRecord r) => {
      'version': playSplitVersion,
      'beat_key': r.beatKey,
      'position_ms': r.position.inMilliseconds,
      'index': r.index,
      'volume': r.volume,
      'queue_revision': r.queueRevision,
    };

PlayPositionRecord playPositionRecordFromJson(Map<String, dynamic> json) {
  if (json['version'] != 3 && json['version'] != playSplitVersion) {
    throw const FormatException('unknown play position version');
  }
  return PlayPositionRecord(
    beatKey: json['beat_key'] as String,
    position: Duration(milliseconds: json['position_ms'] as int),
    index: json['index'] as int,
    volume: (json['volume'] as num).toDouble(),
    queueRevision: json['queue_revision'] as String? ?? '',
  );
}

// same field names as the catalog cache, plus the source server
Map<String, dynamic> beatToJson(Beat? b) => {
      'id': b?.id,
      'sourceid': b?.sourceId,
      'title': b?.title,
      'artist': b?.artist,
      'thumbnailurl': b?.thumbnailUrl,
      'streamingurl': b?.audioUrl,
      'duration': b?.duration.inSeconds,
      'mixtitle': b?.mixTitle,
    };

Map<String, dynamic> beatMixToJson(BeatMix? b) => {
      'id': b?.id,
      'sourceid': b?.sourceId,
      'title': b?.title,
      'thumbnailurl': b?.thumbnailUrl,
      'trackcount': b?.trackCount,
      'beats': b?.beats!.map((b) => beatToJson(b)).toList()
    };

Beat beatFromJson(dynamic rawJson) => Beat(
      id: rawJson['id'],
      sourceId: rawJson['sourceid'] as String? ?? 'sample',
      title: rawJson['title'] as String,
      artist: rawJson['artist'] as String? ?? '',
      thumbnailUrl: rawJson['thumbnailurl'] as String? ?? '',
      duration: Duration(seconds: rawJson['duration'] as int? ?? 0),
      color:
          gradientForKey('${rawJson['sourceid'] ?? 'sample'}:${rawJson['id']}'),
      audioUrl: rawJson['streamingurl'] as String?,
      // entries saved before the subtitle rule have no mix title
      mixTitle: rawJson['mixtitle'] as String?,
    );

BeatMix beatMixFromJson(dynamic rawJson) => BeatMix(
    id: rawJson['id'],
    title: rawJson['title'] as String,
    thumbnailUrl: rawJson['thumbnailurl'] as String? ?? '',
    trackCount: rawJson['trackcount'] as int,
    beats: (jsonDecode(rawJson['beats']) as Iterable)
        .map((b) => beatFromJson(b))
        .toList());
