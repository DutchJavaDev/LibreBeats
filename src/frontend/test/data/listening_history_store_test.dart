import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/listening_history_store.dart';
import 'package:sembast/sembast_memory.dart';

Future<ListeningHistoryStore> memStore() async => ListeningHistoryStore(
    database: await newDatabaseFactoryMemory().openDatabase('history.db'));

PlayEvent event(DateTime playedAt, {int id = 1, int seconds = 200}) =>
    PlayEvent(
      playedAt: playedAt,
      sourceId: 'srv',
      id: id,
      title: 'Song $id',
      artist: 'Artist',
      durationSeconds: seconds,
      mixKey: 'srv:9',
      mixTitle: 'Nine',
      mixSourceId: 'srv',
    );

void main() {
  test('add stores the event and reads it back intact', () async {
    final store = await memStore();
    final at = DateTime(2026, 11, 29, 21, 4, 10);

    await store.add(event(at));

    final rows = await store.between(at.subtract(const Duration(hours: 1)),
        at.add(const Duration(hours: 1)));
    expect(rows, hasLength(1));
    final e = rows.single;
    expect(e.playedAt, at);
    expect(e.key, 'srv:1');
    expect(e.title, 'Song 1');
    expect(e.durationSeconds, 200);
    expect(e.mixKey, 'srv:9');
    expect(e.mixTitle, 'Nine');
    expect(e.mixSourceId, 'srv');
  });

  test('a play outside a mix keeps the mix fields null', () async {
    final store = await memStore();
    final at = DateTime(2026, 11, 29, 9);

    await store.add(PlayEvent(
      playedAt: at,
      sourceId: 'srv',
      id: 2,
      title: 'Solo',
      artist: 'Artist',
      durationSeconds: 90,
    ));

    final e =
        (await store.between(at, at.add(const Duration(seconds: 1)))).single;
    expect(e.mixKey, isNull);
    expect(e.mixTitle, isNull);
    expect(e.mixSourceId, isNull);
  });

  test('between returns only the requested range, oldest first', () async {
    final store = await memStore();
    final day = DateTime(2026, 11, 29);
    await store.add(event(day.add(const Duration(hours: 15)), id: 3));
    await store.add(event(day.add(const Duration(hours: 9)), id: 1));
    await store.add(event(day.add(const Duration(hours: 12)), id: 2));
    await store.add(event(day.subtract(const Duration(hours: 1)), id: 4));
    await store.add(event(day.add(const Duration(days: 1)), id: 5));

    final rows = await store.between(day, day.add(const Duration(days: 1)));

    expect([for (final e in rows) e.id], [1, 2, 3]);
  });

  test('the day field matches the local date', () async {
    final db = await newDatabaseFactoryMemory().openDatabase('raw.db');
    final store = ListeningHistoryStore(database: db);
    final at = DateTime(2026, 3, 7, 23, 59);
    await store.add(event(at));

    final raw = await intMapStoreFactory.store('plays').find(db);

    expect(raw.single.value['day'], '2026-03-07');
    expect(raw.single.value['epochms'], at.millisecondsSinceEpoch);
    expect(raw.single.value['playedat'] as String, endsWith(_offsetSuffix(at)));
  });

  test('count and clear', () async {
    final store = await memStore();
    final at = DateTime(2026, 1, 1, 12);
    await store.add(event(at, id: 1));
    await store.add(event(at, id: 2));
    expect(await store.count(), 2);

    await store.clear();

    expect(await store.count(), 0);
    expect(await store.between(at, at.add(const Duration(days: 1))), isEmpty);
  });

  test('add never overwrites: the same play twice is two events', () async {
    final store = await memStore();
    final at = DateTime(2026, 1, 1, 12);
    await store.add(event(at));
    await store.add(event(at));

    expect(await store.count(), 2);
  });
}

String _offsetSuffix(DateTime local) {
  final offset = local.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final abs = offset.abs();
  final hh = abs.inHours.toString().padLeft(2, '0');
  final mm = (abs.inMinutes % 60).toString().padLeft(2, '0');
  return '$sign$hh:$mm';
}
