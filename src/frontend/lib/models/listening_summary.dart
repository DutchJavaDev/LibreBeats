import '../data/listening_history_store.dart';

/// Listened seconds per local day key ('yyyy-MM-dd'). Sums what was actually
/// listened to, not the track length.
Map<String, int> secondsPerDay(Iterable<PlayEvent> events) {
  final totals = <String, int>{};
  for (final e in events) {
    final day = dayKeyOf(e.playedAt);
    totals[day] = (totals[day] ?? 0) + e.listenedSeconds;
  }
  return totals;
}

/// Consecutive days with at least [minSecondsPerDay] listened, ending today.
/// While today is still under the minimum the count starts at yesterday, so
/// the streak is not broken before the day is over.
int currentStreak(Map<String, int> secondsPerDay, DateTime today,
    {int minSecondsPerDay = 300}) {
  var day = DateTime(today.year, today.month, today.day);
  if ((secondsPerDay[dayKeyOf(day)] ?? 0) < minSecondsPerDay) {
    day = DateTime(day.year, day.month, day.day - 1);
  }
  var streak = 0;
  while ((secondsPerDay[dayKeyOf(day)] ?? 0) >= minSecondsPerDay) {
    streak++;
    day = DateTime(day.year, day.month, day.day - 1);
  }
  return streak;
}

/// Seconds listened today, capped at the goal.
int dailyGoalProgress(
    Map<String, int> secondsPerDay, DateTime today, int goalMinutes) {
  final goalSeconds = goalMinutes * 60;
  final soFar = secondsPerDay[dayKeyOf(today)] ?? 0;
  return soFar > goalSeconds ? goalSeconds : soFar;
}

bool dailyGoalMet(
        Map<String, int> secondsPerDay, DateTime today, int goalMinutes) =>
    dailyGoalProgress(secondsPerDay, today, goalMinutes) >= goalMinutes * 60;
