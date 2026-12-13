// Keeps the playback state on device so it comes back on launch. The
// playback service writes it and restores it.
//
// The queue key holds the full queue and playback order, and changes only
// when the queue or its settings change. A compact resume key holds the
// current track, while the position key is updated every few seconds. The
// old single record (legacyKey) is migrated and removed.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:liberated_beats/config/helpers.dart';
import 'package:liberated_beats/models/store_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PlayStateStore {
  static const legacyKey = 'librebeats_play_state_v2';
  static const queueKey = 'librebeats_play_queue_v3';
  static const positionKey = 'librebeats_play_position';
  static const resumeKey = 'librebeats_play_resume_v1';
  static const defaultVolume = 1.0;
  static int _revisionCounter = 0;

  static PlayStateStore? _playStoreInstance;

  PlayStateStore._(this.saved, this.volume, {PlayStateRecord? fullQueue})
      : _fullQueue = fullQueue;

  /// What the last session left behind, read once at startup. Null when
  /// there is nothing to restore or the saved queue was unreadable.
  final PlayStateRecord? saved;

  /// Compatibility value for older callers. Playback gain is not persisted.
  double volume;

  PlayStateRecord? _fullQueue;
  Future<PlayStateRecord?>? _loadingQueue;
  Future<void> _writeTail = Future<void>.value();

  /// Reads the saved state. Anything that does not parse is cleared and
  /// ignored, a storage error is left to propagate. A corrupt position is
  /// dropped and the queue is used on its own.
  @visibleForTesting
  static Future<PlayStateStore> load({bool eagerQueue = true}) async {
    final pref = SharedPreferencesAsync();

    final legacy = await pref.getString(legacyKey);
    if (legacy != null) await _migrateLegacy(pref, legacy);

    final rawResume = await pref.getString(resumeKey);
    if (rawResume != null) {
      try {
        final resume = playQueueRecordFromJson(
            jsonDecode(rawResume) as Map<String, dynamic>);
        final storedPosition = await _readPosition(pref);
        final position =
            _sameRevision(resume.queueRevision, storedPosition?.queueRevision)
                ? storedPosition
                : null;
        const volume = defaultVolume;
        if (eagerQueue) {
          final queue = await _readQueue(pref);
          if (queue != null) {
            if (!_sameRevision(queue.queueRevision, resume.queueRevision)) {
              return PlayStateStore._(
                  queue.copyWith(volume: defaultVolume), defaultVolume,
                  fullQueue: queue);
            }
            final beatIndex =
                queue.queue.indexWhere((beat) => beat.key == resume.beat.key);
            final full = queue.copyWith(
              beat: beatIndex < 0 ? resume.beat : queue.queue[beatIndex],
              position: resume.position,
              index: resume.index,
              volume: volume,
              shuffle: resume.shuffle,
              repeat: resume.repeat,
            );
            return PlayStateStore._(full, volume, fullQueue: queue);
          }
        }
        return PlayStateStore._(_compose(resume, position, volume), volume);
      } catch (e) {
        PrintLog('Ignoring unreadable play resume: $e');
        await pref.remove(resumeKey);
      }
    }

    // Older installs have only the full queue record. Read it once, then
    // persist a compact resume snapshot so later launches avoid parsing it.
    final queue = await _readQueue(pref);
    final position = await _readPosition(pref);
    const volume = defaultVolume;
    final saved = _compose(queue, position, volume);
    if (saved != null) await _writeResume(pref, saved);
    return PlayStateStore._(saved, volume, fullQueue: queue);
  }

  /// Loads the large queue record on demand, when playback resumes or the
  /// queue sheet is opened. The resume snapshot remains authoritative for the
  /// current song and position.
  Future<PlayStateRecord?> loadFullQueue(PlayStateRecord resume) async {
    await _writeTail;
    var queue = _fullQueue;
    if (queue == null) {
      final loading = _loadingQueue ??= _readQueue(SharedPreferencesAsync());
      try {
        queue = await loading;
        _fullQueue = queue;
      } finally {
        _loadingQueue = null;
      }
    }
    if (queue == null) return resume;
    if (!_sameRevision(queue.queueRevision, resume.queueRevision)) {
      return queue.copyWith(volume: defaultVolume);
    }
    final beatIndex =
        queue.queue.indexWhere((beat) => beat.key == resume.beat.key);
    return queue.copyWith(
      beat: beatIndex < 0 ? resume.beat : queue.queue[beatIndex],
      position: resume.position,
      index: resume.index,
      volume: defaultVolume,
      shuffle: resume.shuffle,
      repeat: resume.repeat,
      order: resume.order.length > 1 ? resume.order : queue.order,
    );
  }

  /// Writes the queue and current resume snapshot after a queue or setting
  /// change.
  Future<void> saveQueue(PlayStateRecord record) async {
    final saved = record.copyWith(
      queueRevision:
          record.queueRevision.isEmpty ? _newRevision() : record.queueRevision,
      volume: defaultVolume,
    );
    volume = defaultVolume;
    await _serialize(() async {
      final pref = SharedPreferencesAsync();
      await pref.setString(queueKey, jsonEncode(playQueueRecordToJson(saved)));
      _fullQueue = saved;
      await _writeResume(pref, saved);
      await _writePosition(pref, PlayPositionRecord.of(saved));
    });
  }

  /// Persists the small current-track snapshot without rewriting the queue.
  Future<void> saveResume(PlayStateRecord record) async {
    final saved = record.copyWith(
      queueRevision: record.queueRevision.isEmpty
          ? (_fullQueue?.queueRevision ?? this.saved?.queueRevision ?? '')
          : record.queueRevision,
      volume: defaultVolume,
    );
    volume = defaultVolume;
    await _serialize(() async {
      final pref = SharedPreferencesAsync();
      await _writeResume(pref, saved);
      await _writePosition(pref, PlayPositionRecord.of(saved));
    });
  }

  /// Writes only the position. The queue key is left alone.
  Future<void> savePosition(PlayPositionRecord record) async {
    volume = defaultVolume;
    await _serialize(() => _writePosition(
        SharedPreferencesAsync(), _positionWithDeviceVolume(record)));
  }

  static Future<void> _writeResume(
      SharedPreferencesAsync pref, PlayStateRecord record) {
    final compact = record.copyWith(
      queue: [record.beat],
      order: [record.beat.key],
      volume: defaultVolume,
    );
    return pref.setString(
        resumeKey, jsonEncode(playQueueRecordToJson(compact)));
  }

  /// Forgets the saved queue, for when nothing is left to play.
  Future<void> clear() async {
    await _serialize(() async {
      _fullQueue = null;
      final pref = SharedPreferencesAsync();
      await pref.remove(queueKey);
      await pref.remove(positionKey);
      await pref.remove(resumeKey);
      await pref.remove(legacyKey);
    });
  }

  Future<void> _serialize(Future<void> Function() operation) {
    final next = _writeTail.then((_) => operation());
    _writeTail = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  static String _newRevision() =>
      '${DateTime.now().microsecondsSinceEpoch}-${++_revisionCounter}';

  static bool _sameRevision(String? a, String? b) =>
      a == null || b == null || a.isEmpty || b.isEmpty || a == b;

  static PlayPositionRecord _positionWithDeviceVolume(
          PlayPositionRecord record) =>
      PlayPositionRecord(
        beatKey: record.beatKey,
        position: record.position,
        index: record.index,
        volume: defaultVolume,
        queueRevision: record.queueRevision,
      );

  static Future<PlayStateStore> instance() async {
    if (_playStoreInstance != null) {
      return _playStoreInstance!;
    }

    _playStoreInstance = await load(eagerQueue: false);

    return _playStoreInstance!;
  }

  static Future<void> _writePosition(
      SharedPreferencesAsync pref, PlayPositionRecord record) {
    return pref.setString(
        positionKey,
        jsonEncode(
            playPositionRecordToJson(_positionWithDeviceVolume(record))));
  }

  // The old record is only migrated when the new queue key is still empty,
  // a newer queue always wins. The legacy key is removed either way.
  static Future<void> _migrateLegacy(
      SharedPreferencesAsync pref, String raw) async {
    try {
      final record =
          playStateRecordFromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (!await pref.containsKey(queueKey)) {
        await pref.setString(
            queueKey, jsonEncode(playQueueRecordToJson(record)));
        await _writePosition(pref, PlayPositionRecord.of(record));
        await _writeResume(pref, record);
      }
    } catch (e) {
      PrintLog('Ignoring unreadable play state: $e');
    }
    await pref.remove(legacyKey);
  }

  static Future<PlayStateRecord?> _readQueue(
      SharedPreferencesAsync pref) async {
    final raw = await pref.getString(queueKey);
    if (raw == null) return null;
    try {
      return playQueueRecordFromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (e) {
      PrintLog('Ignoring unreadable play queue: $e');
      await pref.remove(queueKey);
      return null;
    }
  }

  static Future<PlayPositionRecord?> _readPosition(
      SharedPreferencesAsync pref) async {
    final raw = await pref.getString(positionKey);
    if (raw == null) return null;
    try {
      return playPositionRecordFromJson(
          jsonDecode(raw) as Map<String, dynamic>);
    } catch (e) {
      PrintLog('Ignoring unreadable play position: $e');
      await pref.remove(positionKey);
      return null;
    }
  }

  // The position wins when it names a track in the queue, otherwise the
  // queue's own record stands.
  static PlayStateRecord? _compose(
      PlayStateRecord? queue, PlayPositionRecord? position, double volume) {
    if (queue == null) return null;
    if (position != null &&
        !_sameRevision(queue.queueRevision, position.queueRevision)) {
      position = null;
    }
    final currentPosition = position;
    if (currentPosition == null) return queue.copyWith(volume: volume);

    final at = queue.queue.indexWhere((b) => b.key == currentPosition.beatKey);
    if (at < 0) return queue.copyWith(volume: volume);

    return queue.copyWith(
      beat: queue.queue[at],
      position: currentPosition.position,
      index: currentPosition.index,
      volume: volume,
    );
  }
}
