import 'package:flutter/foundation.dart';
import 'package:liberated_beats/config/helpers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/listening_history_store.dart';
import '../models/listening_summary.dart';

/// Streak, today's listening and the daily goal, worked out from the local
/// listening history. Refreshed on init and whenever a play is counted.
/// Goal 0 means the goal is off.
class ListeningSummaryProvider extends ChangeNotifier {
  ListeningSummaryProvider(this._history,
      {DateTime Function()? clock, SharedPreferencesAsync? prefs})
      : _clock = clock ?? DateTime.now,
        _prefs = prefs ?? SharedPreferencesAsync();

  static const goalKey = 'librebeats_daily_goal_minutes';
  static const defaultGoalMinutes = 30;

  // history read for the streak, older plays cannot change it
  static const _windowDays = 60;

  final ListeningHistoryStore _history;
  final DateTime Function() _clock;
  final SharedPreferencesAsync _prefs;

  Map<String, int> _secondsPerDay = const {};
  DateTime _today = DateTime(1970);
  int _streakDays = 0;
  int _todaySeconds = 0;
  bool _isLoaded = false;
  int _goalMinutes = defaultGoalMinutes;
  int _seq = 0;

  int get streakDays => _streakDays;
  int get todaySeconds => _todaySeconds;

  /// False until the first history read finished.
  bool get isLoaded => _isLoaded;

  int get goalMinutes => _goalMinutes;

  /// False when the goal is off, the home ring is hidden then.
  bool get goalOn => _goalMinutes > 0;

  /// Today's listening capped at the goal, in seconds.
  int get goalSecondsToday =>
      dailyGoalProgress(_secondsPerDay, _today, _goalMinutes);

  bool get goalMet =>
      goalOn && dailyGoalMet(_secondsPerDay, _today, _goalMinutes);

  /// Loads the saved goal, then the history.
  Future<void> init() async {
    _goalMinutes = await _prefs.getInt(goalKey) ?? defaultGoalMinutes;
    await refresh();
  }

  Future<void> refresh() async {
    final seq = ++_seq;
    final now = _clock();
    final today = DateTime(now.year, now.month, now.day);
    final from = DateTime(today.year, today.month, today.day - _windowDays);
    final to = DateTime(today.year, today.month, today.day + 1);
    try {
      final events = await _history.between(from, to);
      // a newer refresh started while this one was reading
      if (seq != _seq) return;
      _secondsPerDay = secondsPerDay(events);
      _today = today;
      _streakDays = currentStreak(_secondsPerDay, today);
      _todaySeconds = _secondsPerDay[dayKeyOf(today)] ?? 0;
    } catch (e) {
      // keep the last values, the home header degrades instead of failing
      PrintLog('Listening summary refresh failed: $e');
    }
    _isLoaded = true;
    notifyListeners();
  }

  /// Sets the daily goal in minutes, 0 turns it off. Saved on device.
  Future<void> setGoalMinutes(int minutes) async {
    _goalMinutes = minutes;
    notifyListeners();
    await _prefs.setInt(goalKey, minutes);
  }
}
