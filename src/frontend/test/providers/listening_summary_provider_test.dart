import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/listening_history_store.dart';
import 'package:liberated_beats/providers/listening_summary_provider.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:sembast/sembast_memory.dart';

final _now = DateTime(2026, 11, 29, 12);

PlayEvent _play(DateTime at, int seconds) => PlayEvent(
      playedAt: at,
      sourceId: 'srv',
      id: 1,
      title: 'Alpha',
      artist: 'artist',
      durationSeconds: seconds,
    );

Future<ListeningHistoryStore> _store(List<PlayEvent> events) async {
  final store = ListeningHistoryStore(
      database: await newDatabaseFactoryMemory().openDatabase('history.db'));
  for (final e in events) {
    await store.add(e);
  }
  return store;
}

ListeningSummaryProvider _provider(ListeningHistoryStore store) =>
    ListeningSummaryProvider(store, clock: () => _now);

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('not loaded until init has read the history', () async {
    final provider = _provider(await _store([]));
    expect(provider.isLoaded, isFalse);

    await provider.init();
    expect(provider.isLoaded, isTrue);
    expect(provider.streakDays, 0);
    expect(provider.todaySeconds, 0);
  });

  test('streak counts consecutive days ending today', () async {
    final store = await _store([
      _play(DateTime(2026, 11, 27, 20), 600),
      _play(DateTime(2026, 11, 28, 8), 600),
      _play(DateTime(2026, 11, 29, 9), 400),
      // a gap before the run does not count
      _play(DateTime(2026, 11, 25, 9), 600),
    ]);
    final provider = _provider(store);
    await provider.init();

    expect(provider.streakDays, 3);
    expect(provider.todaySeconds, 400);
  });

  test('a day under five minutes does not extend the streak', () async {
    final store = await _store([
      _play(DateTime(2026, 11, 28, 9), 600),
      _play(DateTime(2026, 11, 29, 9), 120),
    ]);
    final provider = _provider(store);
    await provider.init();

    // today is still under the minimum, so the streak starts at yesterday
    expect(provider.streakDays, 1);
  });

  test('goal is met at the target and capped in the progress', () async {
    final store = await _store([_play(DateTime(2026, 11, 29, 9), 2100)]);
    final provider = _provider(store);
    await provider.init();

    expect(provider.goalMinutes, 30);
    expect(provider.goalMet, isTrue);
    expect(provider.goalSecondsToday, 1800);
  });

  test('goal below target is not met and shows partial progress', () async {
    final store = await _store([_play(DateTime(2026, 11, 29, 9), 720)]);
    final provider = _provider(store);
    await provider.init();

    expect(provider.goalMet, isFalse);
    expect(provider.goalSecondsToday, 720);
  });

  test('goal 0 is off: never met and the ring is hidden', () async {
    final store = await _store([_play(DateTime(2026, 11, 29, 9), 3600)]);
    final provider = _provider(store);
    await provider.init();
    await provider.setGoalMinutes(0);

    expect(provider.goalOn, isFalse);
    expect(provider.goalMet, isFalse);
    // the streak still works with the goal off
    expect(provider.streakDays, 1);
  });

  test('the chosen goal is saved and read by a new provider', () async {
    final store = await _store([]);
    final first = _provider(store);
    await first.init();
    await first.setGoalMinutes(60);

    final second = _provider(store);
    await second.init();
    expect(second.goalMinutes, 60);
  });

  test('a fresh install defaults to a 30 minute goal', () async {
    final provider = _provider(await _store([]));
    await provider.init();

    expect(provider.goalMinutes, 30);
    expect(provider.goalOn, isTrue);
  });

  test('refresh picks up plays recorded after init and notifies', () async {
    final store = await _store([]);
    final provider = _provider(store);
    await provider.init();
    var notified = 0;
    provider.addListener(() => notified++);

    await store.add(_play(DateTime(2026, 11, 29, 10), 900));
    await provider.refresh();

    expect(provider.todaySeconds, 900);
    expect(notified, greaterThan(0));
  });
}
