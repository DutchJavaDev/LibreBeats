// Keeps the playback state on device so it comes back on launch. The
// playback service writes it, BackgroundAudioProvider restores it.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:liberated_beats/config/helpers.dart';
import 'package:liberated_beats/models/store_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PlayStateStore {
  static const playStateKey = 'librebeats_play_state_v2';
  static const defaultVolume = 0.25;

  static PlayStateStore? _playStoreInstance;

  PlayStateStore._(this.saved, this.volume);

  /// What the last session left behind, read once at startup. Null when
  /// there is nothing to restore or the saved record was unreadable.
  final PlayStateRecord? saved;

  /// The last volume the user set, kept even when nothing was playing.
  double volume;

  /// Reads the saved record. A record that does not parse is cleared and
  /// ignored, a storage error is left to propagate.
  @visibleForTesting
  static Future<PlayStateStore> load() async {
    final pref = SharedPreferencesAsync();

    final raw = await pref.getString(playStateKey);
    if (raw == null) return PlayStateStore._(null, defaultVolume);

    try {
      final record =
          playStateRecordFromJson(jsonDecode(raw) as Map<String, dynamic>);
      return PlayStateStore._(record, record.volume);
    } catch (e) {
      PrintLog('Ignoring unreadable play state: $e');
      await pref.remove(playStateKey);
      return PlayStateStore._(null, defaultVolume);
    }
  }

  Future<void> save(PlayStateRecord record) async {
    volume = record.volume;
    final pref = SharedPreferencesAsync();
    await pref.setString(
        playStateKey, jsonEncode(playStateRecordToJson(record)));
  }

  /// Forgets the saved queue, for when nothing is left to play.
  Future<void> clear() async {
    final pref = SharedPreferencesAsync();
    await pref.remove(playStateKey);
  }

  static Future<PlayStateStore> instance() async {
    if (_playStoreInstance != null) {
      return _playStoreInstance!;
    }

    _playStoreInstance = await load();

    return _playStoreInstance!;
  }
}
