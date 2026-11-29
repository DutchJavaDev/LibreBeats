import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:liberated_beats/config/helpers.dart';

import '../data/listening_history_store.dart';
import '../data/play_stats_store.dart';
import '../models/beat_models.dart';

/// The all-time play counts behind the home screen's On repeat and Heavy
/// rotation sections. The audio service reports a counted play through
/// [recordPlay] (wired as a callback in main.dart), the store keeps it on
/// disk, and the top lists here are what the UI watches.
class PlayStatsProvider extends ChangeNotifier {
  PlayStatsProvider(this._store, {ListeningHistoryStore? history})
      : _history = history;

  final PlayStatsStore _store;
  final ListeningHistoryStore? _history;

  static const _topLimit = 10;

  List<BeatPlayStat> _rankedBeats = const [];
  List<BeatPlayStat> _topBeats = const [];
  List<MixPlayStat> _topMixes = const [];

  /// Most played beats, at most 10, empty until something counted.
  List<BeatPlayStat> get topBeats => _topBeats;

  /// Every counted beat, most played first. Screens that hide some beats
  /// filter this and then take their 10, so hidden beats do not eat a slot.
  List<BeatPlayStat> get rankedBeats => _rankedBeats;

  /// Most played mixes, at most 10, empty until something counted.
  List<MixPlayStat> get topMixes => _topMixes;

  /// Hydrates the top lists from disk on startup.
  Future<void> init() async {
    await _refresh();
  }

  /// One counted play: [beat] always counts, [mix] counts too when the
  /// play happened inside a mix queue.
  Future<void> recordPlay(Beat beat, BeatMix? mix) async {
    await _recordHistory(beat, mix);
    await _store.recordBeatPlay(beat);
    // the shuffle-all queue is synthetic, keep it out of heavy rotation
    if (mix != null && mix.sourceId != shuffleAllSourceId) {
      await _store.recordMixPlay(mix, beat);
    }
    await _refresh();
  }

  /// Appends the play to the listening history. A failed write is logged and
  /// dropped, it must never stop the play count or playback.
  Future<void> _recordHistory(Beat beat, BeatMix? mix) async {
    final history = _history;
    if (history == null) return;
    final durationSeconds = beat.duration.inSeconds;
    try {
      await history.add(PlayEvent(
        playedAt: DateTime.now(),
        sourceId: beat.sourceId,
        id: beat.id,
        title: beat.title,
        artist: beat.artist,
        durationSeconds: durationSeconds,
        listenedSeconds: _countPoint(durationSeconds),
        mixKey: mix?.key,
        mixTitle: mix?.title,
        mixSourceId: mix?.sourceId,
      ));
    } catch (e) {
      PrintLog('Listening history write failed: $e');
    }
  }

  /// Seconds listened when a play counts, the same rule as
  /// PlayThresholdCounter: 30s, or half a shorter track. The hook gets no
  /// playback position, so this is the threshold, not the exact position.
  static int _countPoint(int durationSeconds) {
    if (durationSeconds <= 0) return _countCapSeconds;
    return min(_countCapSeconds, durationSeconds ~/ 2);
  }

  static const _countCapSeconds = 30;

  Future<void> _refresh() async {
    _rankedBeats = await _store.topBeats(limit: null);
    _topBeats = _rankedBeats.take(_topLimit).toList();
    _topMixes = await _store.topMixes(limit: _topLimit);
    notifyListeners();
  }
}
