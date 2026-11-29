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

/// Writes [record] where the app keeps it, then loads the store the way
/// launch does.
Future<PlayStateStore> _storeWith(PlayStateRecord record) async {
  await SharedPreferencesAsync().setString(
      PlayStateStore.playStateKey, jsonEncode(playStateRecordToJson(record)));
  return PlayStateStore.load();
}

/// Records what would have gone to the player, never touches it. Restoring
/// must end paused: any play request is counted.
class _RestorePlayback extends AudioPlaybackService {
  List<String>? loadedKeys;
  int? loadedIndex;
  List<int>? loadedOrder;
  bool? loadedShuffle;
  LoopMode? loadedRepeat;
  final seeks = <Duration>[];
  int playCalls = 0;
  bool failStreams = false;

  @override
  Future<void> loadPlayerQueue(
      List<UriAudioSource> sources, int initialIndex, ShuffleOrder shuffleOrder,
      {bool? shuffle, LoopMode? repeat}) async {
    if (failStreams && sources.any((s) => s.uri.scheme.startsWith('http'))) {
      throw Exception('server down');
    }
    loadedKeys = [for (final s in sources) s.tag.toString()];
    loadedIndex = initialIndex;
    loadedOrder = shuffleOrder.indices.toList();
    loadedShuffle = shuffle;
    loadedRepeat = repeat;
  }

  @override
  Future<void> setSeek(Duration position) async {
    seeks.add(position);
  }

  @override
  Future<bool> togglePlay() async {
    playCalls++;
    return false;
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
        .setString(PlayStateStore.playStateKey, '{not json');

    final store = await PlayStateStore.load();

    expect(store.saved, isNull);
    expect(store.volume, PlayStateStore.defaultVolume);
    expect(
        await SharedPreferencesAsync().containsKey(PlayStateStore.playStateKey),
        isFalse);
  });

  test('a record from another version is ignored and cleared', () async {
    await SharedPreferencesAsync()
        .setString(PlayStateStore.playStateKey, '{"version":1,"beat":{}}');

    final store = await PlayStateStore.load();

    expect(store.saved, isNull);
    expect(
        await SharedPreferencesAsync().containsKey(PlayStateStore.playStateKey),
        isFalse);
  });

  test('a saved record with a wrong field type is ignored', () async {
    final json = playStateRecordToJson(_record(beat: _playable(1)));
    json['position_ms'] = 'soon';
    await SharedPreferencesAsync()
        .setString(PlayStateStore.playStateKey, jsonEncode(json));

    final store = await PlayStateStore.load();

    expect(store.saved, isNull);
  });

  test('restore loads the queue, seeks and stays paused', () async {
    final store = await _storeWith(_record(
      beat: _playable(2),
      queue: [_playable(1), _playable(2), _playable(3)],
      order: ['srv:3', 'srv:1', 'srv:2'],
      index: 2,
      shuffle: true,
      repeat: LoopMode.one,
    ));
    final playback = _RestorePlayback();
    final provider = BackgroundAudioProvider(playback, store);

    await provider.resumeLastPlayState(streamingAvailable: true);

    expect(playback.loadedKeys, ['srv:1', 'srv:2', 'srv:3']);
    expect(playback.loadedIndex, 1);
    expect(playback.loadedOrder, [2, 0, 1]);
    expect(playback.loadedShuffle, isTrue);
    expect(playback.loadedRepeat, LoopMode.one);
    expect(playback.seeks, [const Duration(seconds: 42)]);
    expect(playback.playCalls, 0);
    expect(playback.isPlaying, isFalse);
    expect(provider.isPlaying, isFalse);
    expect(provider.currentBeat?.key, 'srv:2');
    expect(provider.shuffle, isTrue);
    expect(provider.repeatMode, LoopMode.one);
  });

  test('an unplayable current track is skipped for the next playable one',
      () async {
    final store = await _storeWith(_record(
      beat: beat('srv', 2), // no stream url, can not play
      queue: [_playable(1), beat('srv', 2), _playable(3)],
      order: ['srv:1', 'srv:2', 'srv:3'],
      index: 1,
    ));
    final playback = _RestorePlayback();
    final provider = BackgroundAudioProvider(playback, store);

    await provider.resumeLastPlayState(streamingAvailable: true);

    expect(playback.loadedKeys, ['srv:1', 'srv:3']);
    expect(playback.loadedIndex, 1);
    // the saved position was for the skipped track, the next one starts over
    expect(playback.seeks, isEmpty);
    expect(playback.playCalls, 0);
    expect(provider.currentBeat?.key, 'srv:3');
  });

  test('nothing playable restores nothing and keeps the record', () async {
    final store = await _storeWith(_record(beat: beat('srv', 2)));
    final playback = _RestorePlayback();
    final provider = BackgroundAudioProvider(playback, store);

    await provider.resumeLastPlayState(streamingAvailable: true);

    expect(playback.loadedKeys, isNull);
    expect(provider.currentBeat, isNull);
    expect(
        await SharedPreferencesAsync().containsKey(PlayStateStore.playStateKey),
        isTrue);
  });

  test('without a healthy server only the downloads come back', () async {
    final store = await _storeWith(_record(
      beat: _playable(1),
      queue: [_playable(1), _playable(2)],
      order: ['srv:1', 'srv:2'],
    ));
    final playback = _RestorePlayback()
      ..localSourceResolver = (b) => b.id == 1 ? '/downloads/srv_1.opus' : null;
    final provider = BackgroundAudioProvider(playback, store);

    await provider.resumeLastPlayState(streamingAvailable: false);

    expect(playback.loadedKeys, ['srv:1']);
    expect(playback.seeks, [const Duration(seconds: 42)]);
    expect(provider.currentBeat?.key, 'srv:1');
    expect(playback.playCalls, 0);
  });

  test('a failed stream load falls back to the downloads', () async {
    final store = await _storeWith(_record(
      beat: _playable(2),
      queue: [_playable(1), _playable(2)],
      order: ['srv:2', 'srv:1'],
    ));
    final playback = _RestorePlayback()
      ..failStreams = true
      ..localSourceResolver = (b) => b.id == 1 ? '/downloads/srv_1.opus' : null;
    final provider = BackgroundAudioProvider(playback, store);

    await provider.resumeLastPlayState(streamingAvailable: true);

    expect(playback.loadedKeys, ['srv:1']);
    expect(provider.currentBeat?.key, 'srv:1');
    expect(playback.playCalls, 0);
  });
}
