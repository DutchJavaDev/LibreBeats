import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/listening_history_store.dart';
import 'package:liberated_beats/data/play_stats_store.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/models/listening_summary.dart';
import 'package:liberated_beats/providers/play_stats_provider.dart';
import 'package:sembast/sembast_memory.dart';

import '../fakes.dart';

Future<PlayStatsStore> memStore() async => PlayStatsStore(
    database: await newDatabaseFactoryMemory().openDatabase('stats.db'));

void main() {
  test('recordPlay updates both top lists and notifies', () async {
    final provider = PlayStatsProvider(await memStore());
    var notified = 0;
    provider.addListener(() => notified++);

    final b = beat('srv', 1, 'Alpha');
    await provider.recordPlay(b, mix('srv', 9, 'Nine', [b]));

    expect(provider.topBeats.single.beat.key, b.key);
    expect(provider.topBeats.single.plays, 1);
    expect(provider.topMixes.single.title, 'Nine');
    expect(provider.topMixes.single.distinctSongs, 1);
    expect(notified, greaterThan(0));
  });

  test('a solo play touches no mix', () async {
    final provider = PlayStatsProvider(await memStore());

    await provider.recordPlay(beat('srv', 1), null);

    expect(provider.topBeats, hasLength(1));
    expect(provider.topMixes, isEmpty);
  });

  test('the shuffle-all queue counts its beats but never the mix', () async {
    final provider = PlayStatsProvider(await memStore());

    final b = beat('srv', 1);
    await provider.recordPlay(
        b, mix(shuffleAllSourceId, 0, 'All playlists', [b]));

    expect(provider.topBeats.single.plays, 1);
    expect(provider.topMixes, isEmpty);
  });

  test('the liked songs queue still counts as a mix', () async {
    final provider = PlayStatsProvider(await memStore());

    final b = beat('srv', 1);
    await provider.recordPlay(b, mix('liked', 0, 'Liked Songs', [b]));

    expect(provider.topMixes.single.title, 'Liked Songs');
  });

  test('a counted play writes one listening history event', () async {
    final history = ListeningHistoryStore(
        database: await newDatabaseFactoryMemory().openDatabase('history.db'));
    final provider = PlayStatsProvider(await memStore(), history: history);

    final b = beat('srv', 1, 'Alpha');
    await provider.recordPlay(b, mix('srv', 9, 'Nine', [b]));

    expect(await history.count(), 1);
    final e = (await history.between(DateTime(2000), DateTime(3000))).single;
    expect(e.key, 'srv:1');
    expect(e.title, 'Alpha');
    expect(e.mixKey, 'srv:9');
    expect(e.mixTitle, 'Nine');
  });

  test('a 3 minute track counted at 30s adds 30s to the day, not 180s',
      () async {
    final history = ListeningHistoryStore(
        database: await newDatabaseFactoryMemory().openDatabase('long.db'));
    final provider = PlayStatsProvider(await memStore(), history: history);

    final long = Beat(
      id: 1,
      sourceId: 'srv',
      title: 'Long',
      artist: 'artist',
      duration: const Duration(minutes: 3),
      color: beat('srv', 1).color,
    );
    await provider.recordPlay(long, null);

    final e = (await history.between(DateTime(2000), DateTime(3000))).single;
    expect(e.durationSeconds, 180);
    expect(e.listenedSeconds, 30);
    expect(secondsPerDay([e]).values.single, 30);
  });

  test('a short track counts at half its length', () async {
    final history = ListeningHistoryStore(
        database: await newDatabaseFactoryMemory().openDatabase('short.db'));
    final provider = PlayStatsProvider(await memStore(), history: history);

    final short = Beat(
      id: 1,
      sourceId: 'srv',
      title: 'Short',
      artist: 'artist',
      duration: const Duration(seconds: 20),
      color: beat('srv', 1).color,
    );
    await provider.recordPlay(short, null);

    final e = (await history.between(DateTime(2000), DateTime(3000))).single;
    expect(e.listenedSeconds, 10);
  });

  test('a failing history write does not stop the play count', () async {
    final db = await newDatabaseFactoryMemory().openDatabase('closed.db');
    final history = ListeningHistoryStore(database: db);
    await db.close();
    final provider = PlayStatsProvider(await memStore(), history: history);

    await provider.recordPlay(beat('srv', 1, 'Alpha'), null);

    expect(provider.topBeats.single.plays, 1);
  });

  test('init hydrates what an earlier run counted', () async {
    final store = await memStore();
    await store.recordBeatPlay(beat('srv', 1, 'Alpha'));
    await store.recordBeatPlay(beat('srv', 1, 'Alpha'));

    // same database, fresh provider: the app restarted
    final provider = PlayStatsProvider(store);
    expect(provider.topBeats, isEmpty);

    await provider.init();
    expect(provider.topBeats.single.plays, 2);
  });
}
