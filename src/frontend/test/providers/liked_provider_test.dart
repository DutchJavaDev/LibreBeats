import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/config/helpers.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:liberated_beats/data/offline_media_store.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:sembast/sembast_memory.dart';

import '../fakes.dart';

void main() {
  late Directory temp;
  late LikedStore store;
  late OfflineMediaStore files;
  late FakeDownloader downloader;
  late LikedProvider provider;

  Beat beat(int id, {String source = 'https://a.example.com'}) => Beat(
        id: id,
        sourceId: source,
        title: 'Beat $id',
        artist: 'artist',
        thumbnailUrl: 'https://a.example.com/art/$id.jpg',
        duration: const Duration(seconds: 90),
        color: sampleTracks.first.color,
        audioUrl: 'https://a.example.com/audio/$id.opus',
      );

  BeatMix mixOf(int id, List<Beat> beats) => BeatMix(
        id: id,
        sourceId: 'https://a.example.com',
        title: 'Mix $id',
        thumbnailUrl: 'https://a.example.com/mixart/$id.jpg',
        trackCount: beats.length,
        beats: beats,
      );

  bool onDisk(String relPath) => File('${temp.path}/$relPath').existsSync();

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liked_test');
    store = LikedStore(
        database: await newDatabaseFactoryMemory().openDatabase('liked.db'));
    files = OfflineMediaStore(rootProvider: () async => temp.path);
    downloader = FakeDownloader(temp.path);
    provider = LikedProvider(store, files, downloader, supportsDownloads: true);
    await provider.init();
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  test('like only records the song, nothing downloads', () async {
    await provider.toggleLike(beat(1));

    final record = provider.liked.single;
    expect(record.state, 'none');
    expect(provider.isLiked(record.key), isTrue);
    expect(downloader.fetchCount, 0);
    expect(onDisk(record.audioPath), isFalse);
    expect(provider.localAudioFor(record.key), isNull);
  });

  test('downloadSong downloads audio + art and likes the song', () async {
    await provider.downloadSong(beat(1));

    final record = provider.liked.single;
    expect(record.state, 'done');
    expect(provider.isLiked(record.key), isTrue);
    expect(downloader.fetchCount, 2);
    expect(onDisk(record.audioPath), isTrue);
    expect(onDisk(record.artPath), isTrue);
  });

  test('unlike removes the record and both files', () async {
    await provider.downloadSong(beat(1));
    final record = provider.liked.single;

    await provider.toggleLike(beat(1));

    expect(provider.liked, isEmpty);
    expect(provider.isLiked(record.key), isFalse);
    expect(onDisk(record.audioPath), isFalse);
    expect(onDisk(record.artPath), isFalse);
  });

  test('failed download keeps the like, init retries it', () async {
    downloader.failing = true;
    await provider.downloadSong(beat(1));
    expect(provider.liked.single.state, 'failed');

    // "restart": same db, downloads work again
    downloader.failing = false;
    final second = LikedProvider(store, files, downloader);
    await second.init();

    expect(second.liked.single.state, 'done');
  });

  test('a like that was never requested is not retried on init', () async {
    await provider.toggleLike(beat(1));

    final second = LikedProvider(store, files, downloader);
    await second.init();

    expect(second.liked.single.state, 'none');
    expect(downloader.fetchCount, 0);
  });

  test('unlike while the download runs does not resurrect the record',
      () async {
    downloader.gate = Completer<void>();
    final download = provider.downloadSong(beat(1));
    // the record is in before the download finishes
    while (provider.liked.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(provider.liked, hasLength(1));

    await provider.toggleLike(beat(1)); // unlike immediately
    downloader.gate!.complete();
    downloader.gate = null;
    await download;

    expect(provider.liked, isEmpty);
    expect(await store.all(), isEmpty);
    final tracks = Directory('${temp.path}/${OfflineMediaStore.tracksDir}');
    expect(tracks.listSync().whereType<File>(), isEmpty);
  });

  test('beats keep remote urls, the resolver points at the file', () async {
    await provider.downloadSong(beat(1));
    final record = provider.liked.single;

    // remote urls stay the identity so history never stores a device path
    final playable = provider.beatFor(record);
    expect(playable.audioUrl, 'https://a.example.com/audio/1.opus');
    expect(playable.thumbnailUrl, 'https://a.example.com/art/1.jpg');
    expect(playable.localArtPath, '${temp.path}/${record.artPath}');

    // the player asks per play and gets the downloaded file
    expect(
        provider.localAudioFor(record.key), '${temp.path}/${record.audioPath}');
  });

  test('resolver goes null when not downloaded, unliked or file gone',
      () async {
    await provider.toggleLike(beat(1));
    expect(provider.localAudioFor('https://a.example.com:1'), isNull);

    await provider.downloadSong(beat(2));
    final record = provider.liked.firstWhere((b) => b.id == 2);
    expect(provider.localAudioFor(record.key), isNotNull);

    // file vanishes from under a done record
    File('${temp.path}/${record.audioPath}').deleteSync();
    expect(provider.localAudioFor(record.key), isNull);

    // never liked at all
    expect(provider.localAudioFor('https://a.example.com:99'), isNull);
  });

  test('liked list survives a restart, newest first', () async {
    await provider.toggleLike(beat(1));
    // likes in the same millisecond share a timestamp, the order between them is not defined
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await provider.toggleLike(beat(2));

    final second = LikedProvider(store, files, downloader);
    await second.init();

    expect([for (final b in second.liked) b.id], [2, 1]);
  });

  test('init sweeps orphan files and re-downloads missing ones', () async {
    await provider.downloadSong(beat(1));
    final record = provider.liked.single;

    // an orphan nothing points at, and the liked file goes missing
    final orphan = File('${temp.path}/${OfflineMediaStore.tracksDir}/zz.opus');
    await orphan.writeAsString('stray');
    File('${temp.path}/${record.audioPath}').deleteSync();

    final second = LikedProvider(store, files, downloader);
    await second.init();

    expect(orphan.existsSync(), isFalse);
    expect(second.liked.single.state, 'done');
    expect(onDisk(record.audioPath), isTrue);
  });

  test('likedDuration follows likes and unlikes', () async {
    expect(provider.likedDuration, Duration.zero);

    // the beat helper makes 90 second songs
    await provider.toggleLike(beat(1));
    await provider.toggleLike(beat(2));
    expect(provider.likedDuration, const Duration(seconds: 180));

    await provider.toggleLike(beat(1));
    expect(provider.likedDuration, const Duration(seconds: 90));
  });

  test('likedDuration drops a song once it is disliked', () async {
    await provider.toggleLike(beat(1));
    await provider.toggleLike(beat(2));
    expect(provider.likedDuration, const Duration(seconds: 180));

    await provider.dislike(beat(2));

    expect(provider.count, 1);
    expect(provider.likedDuration, const Duration(seconds: 90));
  });

  test('offlineBytes tracks what is actually on disk', () async {
    expect(provider.offlineBytes, 0);

    // the fake writes two 11 byte marker files (audio + art)
    await provider.downloadSong(beat(1));
    expect(provider.offlineBytes, 22);

    await provider.toggleLike(beat(1));
    expect(provider.offlineBytes, 0);
  });

  test('clearAll removes only the files, likes and playlists stay', () async {
    await provider.downloadSong(beat(1));
    await provider.toggleLike(beat(2));
    await provider.setMixOffline(mixOf(1, [beat(3)]), true);
    expect(provider.offlineBytes, greaterThan(0));

    await provider.clearAll();

    expect(provider.offlineBytes, 0);
    expect({
      for (final b in provider.liked) b.id: b.state
    }, {
      1: 'none',
      2: 'none',
    });
    expect(provider.mixCount, 1);
    expect(provider.isOfflineMix('https://a.example.com:1'), isFalse);
    expect([
      for (final b in provider.likedMixes.single.beats) b.state
    ], [
      'none',
    ]);
    expect(await store.all(), hasLength(2));
    expect(await store.allMixes(), hasLength(1));
    expect((await store.allMixes()).single.offline, isFalse);
    for (final dir in [OfflineMediaStore.tracksDir, OfflineMediaStore.artDir]) {
      final folder = Directory('${temp.path}/$dir');
      expect(folder.listSync().whereType<File>(), isEmpty);
    }
  });

  test('clearAll keeps the liked songs playable as streams', () async {
    await provider.downloadSong(beat(1));

    await provider.clearAll();

    final record = provider.liked.single;
    expect(provider.localAudioFor(record.key), isNull);
    expect(provider.beatFor(record).audioUrl, record.streamingUrl);
  });

  test('offlineSupported is Android only', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(offlineSupported, isFalse);

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(offlineSupported, isTrue);
  });

  test('the default provider on a non-Android host does not download',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final desktop = LikedProvider(store, files, downloader);
    await desktop.init();

    expect(desktop.supportsDownloads, isFalse);
    await desktop.downloadSong(beat(1));
    expect(desktop.isLiked('https://a.example.com:1'), isFalse);
    expect(downloader.fetchCount, 0);
  });

  test('beats from different servers never collide on disk', () async {
    await provider.toggleLike(beat(1, source: 'https://a.example.com'));
    await provider.toggleLike(beat(1, source: 'https://b.example.com'));

    expect(provider.liked, hasLength(2));
    final paths = {for (final b in provider.liked) b.audioPath};
    expect(paths, hasLength(2));
  });

  test('adding a mix to the library only adds a reference', () async {
    await provider.toggleLikeMix(mixOf(1, [beat(1), beat(2)]));

    final record = provider.likedMixes.single;
    expect(record.offline, isFalse);
    expect(record.beats.every((b) => b.state == 'none'), isTrue);
    expect(downloader.fetchCount, 0);
    // mix beats stay out of the liked songs list
    expect(provider.liked, isEmpty);
    expect(provider.isLiked('https://a.example.com:1'), isFalse);
    expect(provider.isMixLiked('https://a.example.com:1'), isTrue);
    expect(provider.isOfflineMix('https://a.example.com:1'), isFalse);
  });

  test('setMixOffline downloads the cover and every beat', () async {
    final mix = mixOf(1, [beat(1), beat(2)]);
    await provider.setMixOffline(mix, true);

    final record = provider.likedMixes.single;
    expect(record.offline, isTrue);
    expect(record.complete, isTrue);
    // cover + two beats worth of audio and art
    expect(downloader.fetchCount, 5);
    expect(onDisk(record.artPath), isTrue);
    for (final b in record.beats) {
      expect(onDisk(b.audioPath), isTrue);
    }
  });

  test('setMixOffline skips disliked tracks', () async {
    await provider.dislike(beat(2));
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2), beat(3)]), true);

    final record = provider.likedMixes.single;
    expect(onDisk(record.beats[0].audioPath), isTrue);
    expect(onDisk(record.beats[1].audioPath), isFalse);
    expect(onDisk(record.beats[2].audioPath), isTrue);
    // cover + beats 1 and 3
    expect(downloader.fetchCount, 5);
  });

  test('enabling offline adds the mix to the library first', () async {
    expect(provider.isMixLiked('https://a.example.com:1'), isFalse);

    await provider.setMixOffline(mixOf(1, [beat(1)]), true);

    expect(provider.isMixLiked('https://a.example.com:1'), isTrue);
    expect(provider.isOfflineMix('https://a.example.com:1'), isTrue);
  });

  test('turning offline off deletes what nothing else needs', () async {
    final mix = mixOf(1, [beat(1), beat(2)]);
    await provider.downloadSong(beat(1));
    await provider.setMixOffline(mix, true);
    final record = provider.likedMixes.single;
    final shared = record.beats.firstWhere((b) => b.id == 1);
    final own = record.beats.firstWhere((b) => b.id == 2);

    await provider.setMixOffline(mix, false);

    // beat 1 is still liked, beat 2 is owned by nothing
    expect(provider.isMixLiked('https://a.example.com:1'), isTrue);
    expect(provider.isOfflineMix('https://a.example.com:1'), isFalse);
    expect(onDisk(shared.audioPath), isTrue);
    expect(onDisk(own.audioPath), isFalse);
    // the cover stays while the mix is in the library
    expect(onDisk(record.artPath), isTrue);
  });

  test('removing an offline mix from the library deletes its files', () async {
    final mix = mixOf(1, [beat(1)]);
    await provider.setMixOffline(mix, true);
    final record = provider.likedMixes.single;

    await provider.toggleLikeMix(mix);

    expect(provider.likedMixes, isEmpty);
    expect(onDisk(record.beats.single.audioPath), isFalse);
    expect(onDisk(record.artPath), isFalse);
  });

  test('a beat shared with an offline mix stays until the last owner goes',
      () async {
    await provider.downloadSong(beat(1));
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), true);
    final mixRecord = provider.likedMixes.single;
    final shared = mixRecord.beats.firstWhere((b) => b.id == 1);

    // unliking the song keeps the file, the offline mix still needs it
    await provider.toggleLike(beat(1));
    expect(onDisk(shared.audioPath), isTrue);

    // turning the mix offline off removes the last owner
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), false);
    expect(onDisk(shared.audioPath), isFalse);
  });

  test('a file stays while the liked song still needs it', () async {
    await provider.downloadSong(beat(1));
    await provider.setMixOffline(mixOf(1, [beat(1)]), true);

    // the mix goes offline-off, the liked song keeps the file
    await provider.setMixOffline(mixOf(1, [beat(1)]), false);
    final record = provider.liked.single;
    expect(onDisk(record.audioPath), isTrue);

    await provider.toggleLike(beat(1));
    expect(onDisk(record.audioPath), isFalse);
  });

  test('liking a song that is already on disk shows it as done', () async {
    await provider.setMixOffline(mixOf(1, [beat(1)]), true);

    await provider.toggleLike(beat(1));

    expect(provider.liked.single.state, 'done');
    expect(provider.localAudioFor(provider.liked.single.key), isNotNull);
  });

  test('mixes survive a restart and keep resolving to disk', () async {
    await provider.setMixOffline(mixOf(1, [beat(1)]), true);

    final second = LikedProvider(store, files, downloader);
    await second.init();

    expect(second.likedMixes.single.title, 'Mix 1');
    expect(second.likedMixes.single.complete, isTrue);
    expect(second.isOfflineMix('https://a.example.com:1'), isTrue);
    expect(second.localAudioFor('https://a.example.com:1'), isNotNull);
    expect(second.mixArtFor(second.likedMixes.single), isNotNull);
  });

  test('maintenance re-downloads an offline mix beat whose file vanished',
      () async {
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), true);
    final gone = provider.likedMixes.single.beats.first;
    File('${temp.path}/${gone.audioPath}').deleteSync();

    final second = LikedProvider(store, files, downloader);
    await second.init();

    expect(second.likedMixes.single.complete, isTrue);
    expect(onDisk(gone.audioPath), isTrue);
  });

  test('maintenance does not download for a library-only mix', () async {
    await provider.toggleLikeMix(mixOf(1, [beat(1)]));

    final second = LikedProvider(store, files, downloader);
    await second.init();

    expect(downloader.fetchCount, 0);
    expect(second.likedMixes.single.downloadedCount, 0);
  });

  test('disliking a track hides it from visibleBeats', () async {
    final beats = [beat(1), beat(2)];
    expect(provider.visibleBeats(beats), hasLength(2));

    await provider.dislike(beat(2));

    expect([for (final b in provider.visibleBeats(beats)) b.id], [1]);
    expect(provider.isDisliked('https://a.example.com:2'), isTrue);
    expect(provider.dislikeCount, 1);
    expect(provider.dislikes.single.title, 'Beat 2');
  });

  test('mixFor leaves disliked tracks out', () async {
    await provider.dislike(beat(2));
    await provider.toggleLikeMix(mixOf(1, [beat(1), beat(2)]));

    final shown = provider.mixFor(provider.likedMixes.single);
    expect(shown.trackCount, 1);
    expect([for (final b in shown.beats!) b.id], [1]);
  });

  test('dislike unlikes the song and deletes its unowned file', () async {
    await provider.downloadSong(beat(1));
    final record = provider.liked.single;

    await provider.dislike(beat(1));

    expect(provider.liked, isEmpty);
    expect(provider.isDisliked(record.key), isTrue);
    expect(onDisk(record.audioPath), isFalse);
    expect(onDisk(record.artPath), isFalse);
    expect(provider.localAudioFor(record.key), isNull);
  });

  test('dislike only deletes the disliked track, neighbours stay', () async {
    await provider.downloadSong(beat(1));
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), true);
    final shared = provider.liked.single;

    await provider.dislike(beat(2));

    // beat 2 belonged only to the mix
    final mixBeat2 =
        provider.likedMixes.single.beats.firstWhere((b) => b.id == 2);
    expect(onDisk(mixBeat2.audioPath), isFalse);
    // beat 1 is still liked and in the mix
    expect(onDisk(shared.audioPath), isTrue);
    expect(provider.isLiked(shared.key), isTrue);
  });

  test('disliking an offline mix track removes its file', () async {
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), true);
    final mixBeat =
        provider.likedMixes.single.beats.firstWhere((b) => b.id == 2);
    expect(onDisk(mixBeat.audioPath), isTrue);

    await provider.dislike(beat(2));

    expect(onDisk(mixBeat.audioPath), isFalse);
    expect(provider.likedMixes.single.beats.firstWhere((b) => b.id == 2).state,
        'none');
    expect(onDisk(provider.likedMixes.single.beats.first.audioPath), isTrue);
  });

  test('restore re-downloads a track an offline mix holds', () async {
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), true);
    await provider.dislike(beat(2));
    final mixBeat =
        provider.likedMixes.single.beats.firstWhere((b) => b.id == 2);
    expect(onDisk(mixBeat.audioPath), isFalse);

    await provider.restore('https://a.example.com:2');

    expect(provider.isDisliked('https://a.example.com:2'), isFalse);
    expect(onDisk(mixBeat.audioPath), isTrue);
    expect(provider.likedMixes.single.complete, isTrue);
  });

  test('restore of a track no offline mix holds downloads nothing', () async {
    await provider.dislike(beat(2));
    downloader.fetchCount = 0;

    await provider.restore('https://a.example.com:2');

    expect(provider.isDisliked('https://a.example.com:2'), isFalse);
    expect(downloader.fetchCount, 0);
  });

  test('liking a disliked song clears the dislike', () async {
    await provider.dislike(beat(1));

    await provider.toggleLike(beat(1));

    expect(provider.isDisliked('https://a.example.com:1'), isFalse);
    expect(provider.isLiked('https://a.example.com:1'), isTrue);
    expect(provider.dislikeCount, 0);
  });

  test('clearDislikes restores every disliked track', () async {
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), true);
    await provider.dislike(beat(1));
    await provider.dislike(beat(2));
    expect(provider.dislikeCount, 2);

    await provider.clearDislikes();

    expect(provider.dislikeCount, 0);
    expect(await store.allDislikes(), isEmpty);
    expect(provider.likedMixes.single.complete, isTrue);
  });

  test('dislikes survive a restart', () async {
    await provider.dislike(beat(1));

    final second = LikedProvider(store, files, downloader);
    await second.init();

    expect(second.isDisliked('https://a.example.com:1'), isTrue);
    expect(second.dislikeCount, 1);
  });

  test('clearAll keeps dislikes', () async {
    await provider.dislike(beat(1));
    await provider.clearAll();

    expect(provider.isDisliked('https://a.example.com:1'), isTrue);
  });

  test('shuffleAllMix merges the offline mixes deduped, liked songs stay out',
      () async {
    await provider.downloadSong(beat(9));
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), true);
    // beat 2 sits in both mixes, it should show up once
    await provider.setMixOffline(mixOf(2, [beat(2), beat(3)]), true);

    final merged = provider.shuffleAllMix()!;
    expect(merged.sourceId, shuffleAllSourceId);
    expect(merged.id, 0);
    expect(merged.trackCount, 3);
    expect({
      for (final b in merged.beats!) b.key
    }, {
      'https://a.example.com:1',
      'https://a.example.com:2',
      'https://a.example.com:3',
    });
  });

  test('shuffleAllMix takes streaming library playlists next to offline ones',
      () async {
    await provider.toggleLikeMix(mixOf(1, [beat(1), beat(2)]));
    await provider.setMixOffline(mixOf(2, [beat(2), beat(3)]), true);

    final merged = provider.shuffleAllMix()!;
    expect(merged.sourceId, shuffleAllSourceId);
    expect({
      for (final b in merged.beats!) b.key
    }, {
      'https://a.example.com:1',
      'https://a.example.com:2',
      'https://a.example.com:3',
    });
  });

  test('shuffleAllMix leaves disliked tracks out', () async {
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), true);
    await provider.toggleLikeMix(mixOf(2, [beat(3)]));
    await provider.dislike(beat(2));
    await provider.dislike(beat(3));

    final merged = provider.shuffleAllMix()!;
    expect({for (final b in merged.beats!) b.id}, {1});
  });

  test('shuffleAllMix keeps a streaming track when its download failed',
      () async {
    await provider.setMixOffline(mixOf(1, [beat(1)]), true);
    downloader.failing = true;
    await provider.setMixOffline(mixOf(2, [beat(2)]), true);

    final merged = provider.shuffleAllMix()!;
    expect({
      for (final b in merged.beats!) b.key
    }, {
      'https://a.example.com:1',
      'https://a.example.com:2',
    });
  });

  test('shuffleAllMix skips tracks with neither a file nor a stream url',
      () async {
    final silent = Beat(
      id: 7,
      sourceId: 'https://a.example.com',
      title: 'Beat 7',
      artist: 'artist',
      thumbnailUrl: 'https://a.example.com/art/7.jpg',
      duration: const Duration(seconds: 90),
      color: beat(7).color,
    );
    await provider.toggleLikeMix(mixOf(1, [silent]));
    expect(provider.shuffleAllMix(), isNull);

    await provider.toggleLikeMix(mixOf(2, [beat(1)]));
    expect({for (final b in provider.shuffleAllMix()!.beats!) b.id}, {1});
  });

  test('shuffleAllMix is null for an empty library, liked songs stay out',
      () async {
    expect(provider.shuffleAllMix(), isNull);

    await provider.downloadSong(beat(9));
    expect(provider.shuffleAllMix(), isNull);
  });

  test('shuffleAllMix keeps playlist order, newest liked first', () async {
    await provider.setMixOffline(mixOf(1, [beat(1), beat(2)]), true);
    await provider.setMixOffline(mixOf(2, [beat(2), beat(3)]), true);

    // mix 2 was added last so its beats lead, beat 2 keeps its first spot
    final merged = provider.shuffleAllMix()!;
    expect([for (final b in merged.beats!) b.id], [2, 3, 1]);
  });

  test('without download support the offline flag is stored, nothing fetches',
      () async {
    final noDownloads =
        LikedProvider(store, files, downloader, supportsDownloads: false);
    await noDownloads.init();

    await noDownloads.downloadSong(beat(1));
    expect(noDownloads.isLiked('https://a.example.com:1'), isFalse);

    await noDownloads.setMixOffline(mixOf(1, [beat(2)]), true);
    expect(noDownloads.isOfflineMix('https://a.example.com:1'), isTrue);
    expect(downloader.fetchCount, 0);
  });
}
