import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:sembast/sembast_io.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  LikedBeat liked(String sourceId, int id,
          {DateTime? at, String state = 'pending'}) =>
      LikedBeat(
        id: id,
        sourceId: sourceId,
        title: 'Beat $id',
        artist: 'artist',
        thumbnailUrl: 'https://a.example.com/art/$id.jpg',
        streamingUrl: 'https://a.example.com/audio/$id.opus',
        duration: const Duration(seconds: 90),
        likedAt: at ?? DateTime(2026, 8, id + 1),
        state: state,
        audioPath: 'offline/tracks/aa_$id.opus',
        artPath: 'offline/art/aa_$id.jpg',
      );

  Future<LikedStore> store() async => LikedStore(
      database: await newDatabaseFactoryMemory().openDatabase('liked.db'));

  test('round trips every field', () async {
    final s = await store();
    final beat = liked('https://a.example.com', 7, state: 'done');
    await s.put(beat);

    final back = (await s.find(beat.key))!;
    expect(back.key, beat.key);
    expect(back.title, 'Beat 7');
    expect(back.artist, 'artist');
    expect(back.thumbnailUrl, beat.thumbnailUrl);
    expect(back.streamingUrl, beat.streamingUrl);
    expect(back.duration, const Duration(seconds: 90));
    expect(back.likedAt, beat.likedAt);
    expect(back.state, 'done');
    expect(back.audioPath, beat.audioPath);
    expect(back.artPath, beat.artPath);
  });

  test('all() returns newest like first', () async {
    final s = await store();
    await s.put(liked('a', 1, at: DateTime(2026, 8, 1)));
    await s.put(liked('a', 2, at: DateTime(2026, 8, 3)));
    await s.put(liked('a', 3, at: DateTime(2026, 8, 2)));

    expect([for (final b in await s.all()) b.id], [2, 3, 1]);
  });

  test('put with the same key overwrites', () async {
    final s = await store();
    await s.put(liked('a', 1));
    await s.put(liked('a', 1).withState('done'));

    expect((await s.all()).single.state, 'done');
  });

  test('remove deletes the record, missing keys are fine', () async {
    final s = await store();
    await s.put(liked('a', 1));
    await s.remove('a:1');
    await s.remove('a:1');

    expect(await s.all(), isEmpty);
    expect(await s.find('a:1'), isNull);
  });

  test('the none state round trips', () async {
    final s = await store();
    await s.put(liked('a', 1, state: 'none'));

    expect((await s.find('a:1'))!.state, 'none');
    expect((await s.find('a:1'))!.downloaded, isFalse);
  });

  test('a liked mix keeps its offline flag, off by default', () async {
    final s = await store();
    LikedMix mix(int id) => LikedMix(
          id: id,
          sourceId: 'a',
          title: 'Mix $id',
          thumbnailUrl: '',
          artPath: 'offline/art/mix_$id.jpg',
          likedAt: DateTime(2026, 8, id),
          beats: [liked('a', id, state: 'none')],
        );

    await s.putMix(mix(1));
    await s.putMix(mix(2).withOffline(true));

    expect((await s.findMix('a:1'))!.offline, isFalse);
    expect((await s.findMix('a:2'))!.offline, isTrue);
    expect((await s.findMix('a:2'))!.beats.single.state, 'none');
  });

  test('a mix can go offline off with its beats reset, and stays in the store',
      () async {
    final s = await store();
    final offline = LikedMix(
      id: 1,
      sourceId: 'a',
      title: 'Mix 1',
      thumbnailUrl: '',
      artPath: 'offline/art/mix_1.jpg',
      likedAt: DateTime(2026, 8, 1),
      beats: [liked('a', 1, state: 'done'), liked('a', 2, state: 'done')],
      offline: true,
    );
    await s.putMix(offline);

    await s.putMix(offline.withOffline(false).withBeats([
      for (final b in offline.beats) b.withState('none'),
    ]));

    final back = (await s.findMix('a:1'))!;
    expect(back.offline, isFalse);
    expect([for (final b in back.beats) b.state], ['none', 'none']);
    expect(await s.allMixes(), hasLength(1));
  });

  test('dislikes round trip, newest first, and removing is per key', () async {
    final s = await store();
    DislikedBeat disliked(int id, DateTime at) => DislikedBeat(
          id: id,
          sourceId: 'a',
          title: 'Beat $id',
          artist: 'artist',
          dislikedAt: at,
        );
    await s.putDislike(disliked(1, DateTime(2026, 8, 1)));
    await s.putDislike(disliked(2, DateTime(2026, 8, 3)));
    await s.putDislike(disliked(3, DateTime(2026, 8, 2)));

    expect([for (final d in await s.allDislikes()) d.id], [2, 3, 1]);

    final back = (await s.findDislike('a:2'))!;
    expect(back.title, 'Beat 2');
    expect(back.dislikedAt, DateTime(2026, 8, 3));

    await s.removeDislike('a:2');
    expect(await s.findDislike('a:2'), isNull);
    expect(await s.allDislikes(), hasLength(2));
  });

  test('clear keeps dislikes, clearDislikes keeps likes', () async {
    final s = await store();
    await s.put(liked('a', 1));
    await s.putDislike(DislikedBeat(
      id: 2,
      sourceId: 'a',
      title: 'Beat 2',
      artist: 'artist',
      dislikedAt: DateTime(2026, 8, 1),
    ));

    await s.clear();
    expect(await s.all(), isEmpty);
    expect(await s.allDislikes(), hasLength(1));

    await s.put(liked('a', 1));
    await s.clearDislikes();
    expect(await s.allDislikes(), isEmpty);
    expect(await s.all(), hasLength(1));
  });

  group('migration to version 2', () {
    late Directory temp;
    late String path;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('liked_migrate');
      path = '${temp.path}/librebeats_liked.db';
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    // what the unversioned build wrote: a version 1 file
    Future<void> writeVersionOne() async {
      final old = await databaseFactoryIo.openDatabase(path);
      final records = stringMapStoreFactory.store('liked');
      final mixes = stringMapStoreFactory.store('likedmix');

      for (final (id, state) in [
        (1, 'pending'),
        (2, 'failed'),
        (3, 'done'),
      ]) {
        await records
            .record('a:$id')
            .put(old, liked('a', id, state: state).toJson());
      }

      // mixes from before the flag: no 'offline' key at all
      final legacy = LikedMix(
        id: 9,
        sourceId: 'a',
        title: 'Old mix',
        thumbnailUrl: '',
        artPath: 'offline/art/mix_a_9.jpg',
        likedAt: DateTime(2026, 8, 1),
        beats: [liked('a', 4, state: 'pending'), liked('a', 5, state: 'done')],
      ).toJson();
      legacy.remove('offline');
      await mixes.record('a:9').put(old, legacy);
      await old.close();
    }

    test('liked songs that were pending or failed become none', () async {
      await writeVersionOne();

      final s = LikedStore(
          database: await LikedStore.openFile(databaseFactoryIo, path));
      expect((await s.find('a:1'))!.state, 'none');
      expect((await s.find('a:2'))!.state, 'none');
      expect((await s.find('a:3'))!.state, 'done');
      await s.close();
    });

    test('every liked mix becomes offline and keeps its beat states', () async {
      await writeVersionOne();

      final s = LikedStore(
          database: await LikedStore.openFile(databaseFactoryIo, path));
      final mix = (await s.findMix('a:9'))!;
      expect(mix.offline, isTrue);
      expect([for (final b in mix.beats) b.state], ['pending', 'done']);
      await s.close();
    });

    test('running the migration again changes nothing', () async {
      await writeVersionOne();

      var s = LikedStore(
          database: await LikedStore.openFile(databaseFactoryIo, path));
      await s.close();

      s = LikedStore(
          database: await LikedStore.openFile(databaseFactoryIo, path));
      expect((await s.find('a:1'))!.state, 'none');
      expect((await s.findMix('a:9'))!.offline, isTrue);
      expect(await s.all(), hasLength(3));
      await s.close();
    });

    test('a fresh install opens empty at version 2', () async {
      final db = await LikedStore.openFile(databaseFactoryIo, path);
      expect(db.version, LikedStore.version);
      final s = LikedStore(database: db);
      expect(await s.all(), isEmpty);
      expect(await s.allMixes(), isEmpty);
      await s.close();
    });
  });
}
