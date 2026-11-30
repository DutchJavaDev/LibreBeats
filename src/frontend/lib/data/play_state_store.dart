// Keeps the playback state on device so it comes back on launch. The
// playback service writes it and restores it.
//
// Two keys. The queue key holds the queue, its order, shuffle and repeat,
// and is written only when one of those or the track changes. The position
// key is small and is written every few seconds while playing. The old
// single record (legacyKey) is read once, migrated to the two keys and
// removed.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:liberated_beats/config/helpers.dart';
import 'package:liberated_beats/models/store_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PlayStateStore {
  static const legacyKey = 'librebeats_play_state_v2';
  static const queueKey = 'librebeats_play_queue_v3';
  static const positionKey = 'librebeats_play_position';
  static const defaultVolume = 0.25;

  static PlayStateStore? _playStoreInstance;

  PlayStateStore._(this.saved, this.volume);

  /// What the last session left behind, read once at startup. Null when
  /// there is nothing to restore or the saved queue was unreadable.
  final PlayStateRecord? saved;

  /// The last volume the user set, kept even when nothing was playing.
  double volume;

  /// Reads the saved state. Anything that does not parse is cleared and
  /// ignored, a storage error is left to propagate. A corrupt position is
  /// dropped and the queue is used on its own.
  @visibleForTesting
  static Future<PlayStateStore> load() async {
    final pref = SharedPreferencesAsync();

    final legacy = await pref.getString(legacyKey);
    if (legacy != null) await _migrateLegacy(pref, legacy);

    final queue = await _readQueue(pref);
    final position = await _readPosition(pref);
    final volume = position?.volume ?? defaultVolume;

    return PlayStateStore._(_compose(queue, position, volume), volume);
  }

  /// Writes the queue and the position. Use it when the queue, its order,
  /// shuffle, repeat or the current track changed.
  Future<void> saveQueue(PlayStateRecord record) async {
    volume = record.volume;
    final pref = SharedPreferencesAsync();
    await pref.setString(queueKey, jsonEncode(playQueueRecordToJson(record)));
    await _writePosition(pref, PlayPositionRecord.of(record));
  }

  /// Writes only the position. The queue key is left alone.
  Future<void> savePosition(PlayPositionRecord record) async {
    volume = record.volume;
    await _writePosition(SharedPreferencesAsync(), record);
  }

  /// Forgets the saved queue, for when nothing is left to play.
  Future<void> clear() async {
    final pref = SharedPreferencesAsync();
    await pref.remove(queueKey);
    await pref.remove(positionKey);
    await pref.remove(legacyKey);
  }

  static Future<PlayStateStore> instance() async {
    if (_playStoreInstance != null) {
      return _playStoreInstance!;
    }

    _playStoreInstance = await load();

    return _playStoreInstance!;
  }

  static Future<void> _writePosition(
      SharedPreferencesAsync pref, PlayPositionRecord record) {
    return pref.setString(
        positionKey, jsonEncode(playPositionRecordToJson(record)));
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
    if (position == null) return queue.copyWith(volume: volume);

    final at = queue.queue.indexWhere((b) => b.key == position.beatKey);
    if (at < 0) return queue.copyWith(volume: volume);

    return queue.copyWith(
      beat: queue.queue[at],
      position: position.position,
      index: position.index,
      volume: volume,
    );
  }
}
