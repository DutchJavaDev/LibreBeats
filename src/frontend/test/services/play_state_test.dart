import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:liberated_beats/config/helpers.dart';
import 'package:liberated_beats/data/play_state_store.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/models/store_models.dart';
import 'package:liberated_beats/providers/background_audio_provider.dart';
import 'package:liberated_beats/services/audio_playback_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import '../fakes.dart';

Beat _playable(int id) => Beat(
      id: id,
      sourceId: 'srv',
      title: 'Beat $id',
      artist: 'artist',
      duration: const Duration(seconds: 90),
      color: sampleTracks.first.color,
      audioUrl: 'https://srv/audio/$id.opus',
    );

PlayStateRecord _record({
  required Beat beat,
  List<Beat>? queue,
  List<String>? order,
  int index = 0,
  bool shuffle = false,
  LoopMode repeat = LoopMode.off,
}) {
  final q = queue ?? [beat];
  return PlayStateRecord(
    beat: beat,
    position: const Duration(seconds: 42),
    kind: QueueKind.mix,
    queueSourceId: 'srv',
    queueId: 7,
    queueTitle: 'Mix 7',
    queue: q,
    order: order ?? [for (final b in q) b.key],
    index: index,
    shuffle: shuffle,
    repeat: repeat,
    volume: 0.5,
  );
}

/// Saves [record] the way playback does, then loads the store the way launch
/// does.
Future<PlayStateStore> _storeWith(PlayStateRecord record) async {
  await (await PlayStateStore.load()).saveQueue(record);
  return PlayStateStore.load();
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

/// Counts the writes per key. The data itself stays in memory.
base class _CountingPrefs extends InMemorySharedPreferencesAsync {
  _CountingPrefs() : super.empty();

  final writes = <String, int>{};

  @override
  Future<bool> setString(
      String key, String value, SharedPreferencesOptions options) {
    writes[key] = (writes[key] ?? 0) + 1;
    return super.setString(key, value, options);
  }
}

/// Records what would have gone to the player, never touches it. Every
/// load, seek and play is logged in [events], in order.
class _RestorePlayback extends AudioPlaybackService {
  _RestorePlayback(PlayStateStore store) : super(playStateStore: store);

  List<String>? loadedKeys;
  int? loadedIndex;
  Duration? loadedPosition;
  List<int>? loadedOrder;
  bool? loadedShuffle;
  LoopMode? loadedRepeat;
  bool? loadedPreload;
  int loads = 0;
  final seeks = <Duration>[];
  final events = <String>[];
  bool failStreams = false;

  @override
  Future<void> loadPlayerQueue(
      List<UriAudioSource> sources, int initialIndex, ShuffleOrder shuffleOrder,
      {bool? shuffle,
      LoopMode? repeat,
      Duration? initialPosition,
      bool preload = true}) async {
    if (failStreams && sources.any((s) => s.uri.scheme.startsWith('http'))) {
      throw Exception('server down');
    }
    loads++;
    events.add('load');
    loadedKeys = [for (final s in sources) s.tag.toString()];
    loadedIndex = initialIndex;
    loadedPosition = initialPosition;
    shuffleOrder
      ..clear()
      ..insert(0, sources.length);
    if (shuffle == true) shuffleOrder.shuffle(initialIndex: initialIndex);
    loadedOrder = shuffleOrder.indices.toList();
    loadedShuffle = shuffle;
    loadedRepeat = repeat;
    loadedPreload = preload;
  }

  @override
  Future<void> setSeek(Duration position) async {
    events.add('seek');
    seeks.add(position);
  }

  @override
  Future<void> startPlayer() async {
    events.add('play');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // the first load in a process boots just_audio lazily, see queue_test
    await runZonedGuarded(() async {
      await AudioPlaybackService().setBeatSource(_playable(0));
      await Future<void>.delayed(Duration.zero);
    }, (_, __) {});
  });

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('the saved record survives a JSON round trip', () {
    final original = _record(
      beat: _playable(2),
      queue: [_playable(1), _playable(2), _playable(3)],
      order: ['srv:3', 'srv:1', 'srv:2'],
      index: 2,
      shuffle: true,
      repeat: LoopMode.all,
    );

    final decoded = playStateRecordFromJson(
        jsonDecode(jsonEncode(playStateRecordToJson(original)))
            as Map<String, dynamic>);

    expect(decoded.beat.key, 'srv:2');
    expect(decoded.beat.audioUrl, 'https://srv/audio/2.opus');
    expect(decoded.position, const Duration(seconds: 42));
    expect(decoded.kind, QueueKind.mix);
    expect(decoded.queueSourceId, 'srv');
    expect(decoded.queueId, 7);
    expect(decoded.queueTitle, 'Mix 7');
    expect([for (final b in decoded.queue) b.key], ['srv:1', 'srv:2', 'srv:3']);
    expect(decoded.order, ['srv:3', 'srv:1', 'srv:2']);
    expect(decoded.index, 2);
    expect(decoded.shuffle, isTrue);
    expect(decoded.repeat, LoopMode.all);
    expect(decoded.volume, 0.5);
  });

  test('a corrupt saved record is ignored and cleared', () async {
    await SharedPreferencesAsync()
        .setString(PlayStateStore.legacyKey, '{not json');

    final store = await PlayStateStore.load();

    expect(store.saved, isNull);
    expect(store.volume, PlayStateStore.defaultVolume);
    expect(await SharedPreferencesAsync().containsKey(PlayStateStore.legacyKey),
        isFalse);
  });

  test('a record from another version is ignored and cleared', () async {
    await SharedPreferencesAsync()
        .setString(PlayStateStore.legacyKey, '{"version":1,"beat":{}}');

    final store = await PlayStateStore.load();

    expect(store.saved, isNull);
    expect(await SharedPreferencesAsync().containsKey(PlayStateStore.legacyKey),
        isFalse);
  });

  test('a saved record with a wrong field type is ignored', () async {
    final json = playStateRecordToJson(_record(beat: _playable(1)));
    json['position_ms'] = 'soon';
    await SharedPreferencesAsync()
        .setString(PlayStateStore.legacyKey, jsonEncode(json));

    final store = await PlayStateStore.load();

    expect(store.saved, isNull);
  });

  test('an old single-key record is migrated to the two keys and removed',
      () async {
    await SharedPreferencesAsync().setString(
        PlayStateStore.legacyKey,
        jsonEncode(playStateRecordToJson(_record(
          beat: _playable(2),
          queue: [_playable(1), _playable(2), _playable(3)],
          index: 1,
        ))));

    final store = await PlayStateStore.load();

    expect(store.saved?.beat.key, 'srv:2');
    expect(store.saved?.position, const Duration(seconds: 42));
    expect(store.saved?.queue, hasLength(3));
    expect(store.volume, PlayStateStore.defaultVolume);
    final prefs = SharedPreferencesAsync();
    expect(await prefs.containsKey(PlayStateStore.legacyKey), isFalse);
    expect(await prefs.containsKey(PlayStateStore.queueKey), isTrue);
    expect(await prefs.containsKey(PlayStateStore.positionKey), isTrue);

    final again = await PlayStateStore.load();
    expect(again.saved?.beat.key, 'srv:2');
    expect(again.saved?.queue, hasLength(3));
  });

  test('a corrupt position key is ignored and the queue record is still used',
      () async {
    await _storeWith(_record(
      beat: _playable(2),
      queue: [_playable(1), _playable(2), _playable(3)],
      index: 1,
    ));
    await SharedPreferencesAsync()
        .setString(PlayStateStore.positionKey, '{not json');

    final store = await PlayStateStore.load();

    expect(store.saved?.queue, hasLength(3));
    expect(store.saved?.beat.key, 'srv:2');
    expect(store.saved?.position, const Duration(seconds: 42));
    expect(
        await SharedPreferencesAsync().containsKey(PlayStateStore.positionKey),
        isFalse);
  });

  test('a position naming a track outside the queue falls back to the queue',
      () async {
    await _storeWith(_record(
      beat: _playable(2),
      queue: [_playable(1), _playable(2), _playable(3)],
      index: 1,
    ));
    await SharedPreferencesAsync().setString(
        PlayStateStore.positionKey,
        jsonEncode(playPositionRecordToJson(const PlayPositionRecord(
          beatKey: 'srv:9',
          position: Duration(seconds: 5),
          index: 0,
          volume: 0.9,
        ))));

    final store = await PlayStateStore.load();

    expect(store.saved?.beat.key, 'srv:2');
    expect(store.saved?.position, const Duration(seconds: 42));
    expect(store.volume, PlayStateStore.defaultVolume);
  });

  test('a stale position from an older queue revision is ignored', () async {
    await _storeWith(_record(
      beat: _playable(2),
      queue: [_playable(1), _playable(2), _playable(3)],
      index: 1,
    ));
    await SharedPreferencesAsync().setString(
        PlayStateStore.positionKey,
        jsonEncode(playPositionRecordToJson(const PlayPositionRecord(
          beatKey: 'srv:1',
          position: Duration(seconds: 5),
          index: 0,
          volume: 0.25,
          queueRevision: 'older-queue',
        ))));

    final store = await PlayStateStore.load();

    expect(store.saved?.beat.key, 'srv:2');
    expect(store.saved?.position, const Duration(seconds: 42));
  });

  test('launch shows the saved track at its position, paused, without a load',
      () async {
    final store = await _storeWith(_record(
      beat: _playable(2),
      queue: [_playable(1), _playable(2), _playable(3)],
      order: ['srv:3', 'srv:1', 'srv:2'],
      index: 2,
      shuffle: true,
      repeat: LoopMode.one,
    ));
    final playback = _RestorePlayback(store);
    final provider = BackgroundAudioProvider(playback);
    await playback.launched;

    expect(playback.restoredNotLoaded, isTrue);
    expect(playback.loads, 0);
    expect(playback.events, isEmpty);
    expect(playback.isPlaying, isFalse);
    expect(provider.currentBeat?.key, 'srv:2');
    expect(provider.progress, closeTo(42 / 90, 1e-9));
    expect(provider.shuffle, isTrue);
    expect(provider.repeatMode, LoopMode.one);
    expect(provider.isPlaying, isFalse);
  });

  test('the first play loads the queue once, seeks to the saved position',
      () async {
    final store = await _storeWith(_record(
      beat: _playable(2),
      queue: [_playable(1), _playable(2), _playable(3)],
      order: ['srv:3', 'srv:1', 'srv:2'],
      index: 2,
      shuffle: true,
      repeat: LoopMode.one,
    ));
    final playback = _RestorePlayback(store)
      ..streamingReady = Future.value(true);
    await playback.launched;

    await playback.togglePlay();

    expect(playback.loads, 1);
    expect(playback.loadedKeys, ['srv:1', 'srv:2', 'srv:3']);
    expect(playback.loadedIndex, 1);
    expect(playback.loadedPosition, const Duration(seconds: 42));
    expect(playback.loadedOrder, [1, 2, 0]);
    expect(playback.loadedShuffle, isTrue);
    expect(playback.loadedRepeat, LoopMode.one);
    expect(playback.loadedPreload, isFalse);
    expect(playback.seeks, isEmpty);
    expect(playback.events, ['load', 'play']);
    expect(playback.restoredNotLoaded, isFalse);

    final persisted = await PlayStateStore.load();
    expect(persisted.saved?.queue, hasLength(3));
    expect(persisted.saved?.beat.key, 'srv:2');

    await playback.togglePlay();

    expect(playback.loads, 1);
  });

  test('the position tick does not rewrite the queue key', () async {
    final prefs = _CountingPrefs();
    SharedPreferencesAsyncPlatform.instance = prefs;
    final store = await PlayStateStore.load();
    final playback = _RestorePlayback(store);

    await playback.setBeatMix(
        mix('srv', 7, 'Mix 7', [_playable(1), _playable(2), _playable(3)]),
        _playable(2));
    await _settle();

    expect(prefs.writes[PlayStateStore.queueKey], 1);
    final positionWrites = prefs.writes[PlayStateStore.positionKey]!;

    for (var i = 0; i < 3; i++) {
      playback.debugSavePosition();
      await _settle();
    }

    expect(prefs.writes[PlayStateStore.queueKey], 1);
    expect(prefs.writes[PlayStateStore.positionKey], positionWrites + 3);
  });

  test('an unplayable current track is skipped for the next playable one',
      () async {
    final store = await _storeWith(_record(
      beat: beat('srv', 2), // no stream url, can not play
      queue: [_playable(1), beat('srv', 2), _playable(3)],
      order: ['srv:1', 'srv:2', 'srv:3'],
      index: 1,
    ));
    final playback = _RestorePlayback(store)
      ..streamingReady = Future.value(true);
    await playback.launched;
    expect(playback.loads, 0);

    await playback.togglePlay();

    expect(playback.loadedKeys, ['srv:1', 'srv:3']);
    expect(playback.loadedIndex, 1);
    // the saved position was for the skipped track, the next one starts over
    expect(playback.seeks, isEmpty);
    expect(playback.events, ['load', 'play']);
    expect(playback.currentBeat?.key, 'srv:3');
  });

  test('nothing playable keeps the record and reports nothing played',
      () async {
    final store = await _storeWith(_record(beat: beat('srv', 2)));
    final playback = _RestorePlayback(store)
      ..streamingReady = Future.value(true);
    final provider = BackgroundAudioProvider(playback);
    await playback.launched;

    expect(provider.currentBeat?.key, 'srv:2');
    expect(await playback.togglePlay(), isFalse);
    expect(playback.loads, 0);
    expect(playback.events, isEmpty);
    expect(await SharedPreferencesAsync().containsKey(PlayStateStore.queueKey),
        isTrue);
  });

  test('without a healthy server only the downloads come back', () async {
    final store = await _storeWith(_record(
      beat: _playable(1),
      queue: [_playable(1), _playable(2)],
      order: ['srv:1', 'srv:2'],
    ));
    final playback = _RestorePlayback(store)
      ..streamingReady = Future.value(false)
      ..downloadedKeys = (() => Future.value({'srv:1'}))
      ..localSourceResolver = (b) => b.id == 1 ? '/downloads/srv_1.opus' : null;
    await playback.launched;

    await playback.togglePlay();

    expect(playback.loadedKeys, ['srv:1']);
    expect(playback.loadedPosition, const Duration(seconds: 42));
    expect(playback.seeks, isEmpty);
    expect(playback.currentBeat?.key, 'srv:1');
    expect(playback.events, ['load', 'play']);
    expect((await PlayStateStore.load()).saved?.queue, hasLength(2));
  });

  test('a failed stream load falls back to the downloads', () async {
    final store = await _storeWith(_record(
      beat: _playable(2),
      queue: [_playable(1), _playable(2)],
      order: ['srv:2', 'srv:1'],
    ));
    final playback = _RestorePlayback(store)
      ..streamingReady = Future.value(true)
      ..failStreams = true
      ..downloadedKeys = (() => Future.value({'srv:1'}))
      ..localSourceResolver = (b) => b.id == 1 ? '/downloads/srv_1.opus' : null;
    await playback.launched;

    await playback.togglePlay();

    expect(playback.loadedKeys, ['srv:1']);
    expect(playback.currentBeat?.key, 'srv:1');
    expect(playback.events, ['load', 'play']);
  });
}
