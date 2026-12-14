import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/listening_history_store.dart';
import 'package:liberated_beats/models/listening_summary.dart';

PlayEvent play(DateTime at, int seconds) => PlayEvent(
      playedAt: at,
      sourceId: 'srv',
      id: 1,
      title: 'Song',
      artist: 'Artist',
      durationSeconds: seconds,
    );

/// Every day from [from] (inclusive) for [days] days, at [secondsEach].
Map<String, int> days(DateTime from, int days, int secondsEach) => {
      for (var i = 0; i < days; i++)
        dayKeyOf(DateTime(from.year, from.month, from.day + i)): secondsEach,
    };

void main() {
  final today = DateTime(2026, 11, 29, 14);

  test('secondsPerDay sums durations per local day', () {
    final totals = secondsPerDay([
      play(DateTime(2026, 11, 28, 8), 200),
      play(DateTime(2026, 11, 28, 23, 50), 100),
      play(DateTime(2026, 11, 29, 1), 60),
    ]);

    expect(totals, {'2026-11-28': 300, '2026-11-29': 60});
  });

  test('secondsPerDay of nothing is empty', () {
    expect(secondsPerDay(const []), isEmpty);
  });

  test('secondsPerDay sums the listened seconds, not the track length', () {
    final totals = secondsPerDay([
      PlayEvent(
        playedAt: DateTime(2026, 11, 29, 9),
        sourceId: 'srv',
        id: 1,
        title: 'Song',
        artist: 'Artist',
        durationSeconds: 180,
        listenedSeconds: 30,
      ),
    ]);

    expect(totals, {'2026-11-29': 30});
  });

  test('a row without listenedseconds sums its durationSeconds', () {
    final old = PlayEvent.fromJson({
      'playedat': '2026-11-29T09:00:00.000+00:00',
      'sourceid': 'srv',
      'id': 1,
      'title': 'Song',
      'artist': 'Artist',
      'durationseconds': 200,
    });

    expect(old.listenedSeconds, 200);
    expect(secondsPerDay([old]), {dayKeyOf(old.playedAt): 200});
  });

  test('currentStreak counts consecutive days ending today', () {
    final map = days(DateTime(2026, 11, 27), 3, 600); // 27, 28, 29

    expect(currentStreak(map, today), 3);
  });

  test('currentStreak does not break before the day ends', () {
    // today is 2 minutes in: only yesterday and the day before qualify
    final map = {
      ...days(DateTime(2026, 11, 27), 2, 600), // 27, 28
      '2026-11-29': 120,
    };

    expect(currentStreak(map, today), 2);
  });

  test('currentStreak breaks on a missed day', () {
    final map = {
      '2026-11-25': 900,
      // 26 missed
      '2026-11-27': 900,
      '2026-11-28': 900,
      '2026-11-29': 900,
    };

    expect(currentStreak(map, today), 3);
  });

  test('a day under the minimum breaks the streak', () {
    final map = {
      '2026-11-27': 900,
      '2026-11-28': 299, // one second short of 5 minutes
      '2026-11-29': 900,
    };

    expect(currentStreak(map, today), 1);
  });

  test('the minimum can be changed', () {
    final map = {'2026-11-28': 60, '2026-11-29': 60};

    expect(currentStreak(map, today, minSecondsPerDay: 60), 2);
    expect(currentStreak(map, today), 0);
  });

  test('no history gives a zero streak', () {
    expect(currentStreak(const {}, today), 0);
  });

  test('dailyGoalProgress is today\'s seconds, capped at the goal', () {
    final map = {'2026-11-29': 720, '2026-11-28': 9000};

    expect(dailyGoalProgress(map, today, 30), 720);
    expect(dailyGoalProgress(map, today, 10), 600);
    expect(dailyGoalProgress(const {}, today, 30), 0);
  });

  test('dailyGoalMet is true once the goal minutes are listened', () {
    expect(dailyGoalMet({'2026-11-29': 1799}, today, 30), isFalse);
    expect(dailyGoalMet({'2026-11-29': 1800}, today, 30), isTrue);
    expect(dailyGoalMet(const {}, today, 30), isFalse);
  });
}
