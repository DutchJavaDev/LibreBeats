import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:flutter/foundation.dart';
import 'package:liberated_beats/config/helpers.dart';
import 'package:liberated_beats/data/history_store.dart';
import 'package:liberated_beats/data/play_state_store.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/models/store_models.dart';
import 'package:liberated_beats/services/play_threshold_counter.dart';
import 'package:liberated_beats/services/queue_removal.dart';

/// http(s) stays a network url, anything else is a file on disk. Uri.parse
/// on a plain path would mangle it (a windows drive letter becomes a scheme).
Uri mediaUri(String url) =>
    url.startsWith('http') ? Uri.parse(url) : Uri.file(url);

/// A shuffle order that restores the saved walk, rotated to the current track.
class _SavedShuffleOrder extends DefaultShuffleOrder {
  _SavedShuffleOrder(this._savedOrder);

  final List<int> _savedOrder;

  @override
  void insert(int index, int count) {
    super.insert(index, count);
    if (indices.length != _savedOrder.length) return;
    indices
      ..clear()
      ..addAll(_savedOrder);
  }

  @override
  void shuffle({int? initialIndex}) {
    if (_savedOrder.length != indices.length) {
      super.shuffle(initialIndex: initialIndex);
      return;
    }
    final current =
        initialIndex == null ? -1 : _savedOrder.indexOf(initialIndex);
    final start = current < 0 ? 0 : current;
    indices
      ..clear()
      ..addAll([..._savedOrder.skip(start), ..._savedOrder.take(start)]);
  }
}

class AudioPlaybackService extends BaseAudioHandler with SeekHandler {
  final audioPlayer = AudioPlayer();

  final HistoryStore _historyStore;
  final PlayStateStore? _injectedStore;

  /// Completes once the saved state and the history are read. Nothing here
  /// waits for the player or the servers.
  late Future<void> launched;
  bool _launchStateStarted = false;

  /// Completed after the platform audio handler has been registered. Startup
  /// UI can render before this; source loading waits here when necessary.
  Future<void>? audioServiceReady;

  /// Set by main: resolves when the servers have connected, to whether any
  /// can stream. Only the first play of a restored queue waits on it.
  Future<bool>? streamingReady;

  /// Set by main: the keys of the beats with a finished download. Read once
  /// per load of a restored queue, never per track.
  Future<Set<String>> Function()? downloadedKeys;

  /// When set, may return a file on disk to play instead of the beat's url
  /// (a finished liked download). Resolved per play, so a beat that got
  /// un-liked in the meantime just streams again instead of crashing on a
  /// deleted file.
  String? Function(Beat beat)? localSourceResolver;

  VoidCallbackUpdateProgress? _updateProgress;
  void Function()? _recentsChanged;

  // A play counts after 30s or half the track (see PlayThresholdCounter).
  // The callback carries the mix the beat was playing in, for attribution.
  final _playCounter = PlayThresholdCounter();
  void Function(Beat beat, BeatMix? mix)? _onPlayCounted;

  AudioPlaybackService(
      {HistoryStore? historyStore,
      PlayStateStore? playStateStore,
      bool deferLaunchState = false})
      : _historyStore = historyStore ?? HistoryStore(),
        _injectedStore = playStateStore {
    _setupAudioSession();
    launched = Future.value();
    if (!deferLaunchState) startLaunchState();

    // So that our clients (the Flutter UI and the system notification) know
    // what state to display, here we set up our audio handler to broadcast all
    // playback state changes as they happen via playbackState...
    audioPlayer.playbackEventStream.map(_transformEvent).pipe(playbackState);

    audioPlayer.positionStream.listen((position) {
      updateProgress(position);
    });

    audioPlayer.playbackEventStream.listen((e) {
      _setCurrentBeat();
      _setMediaItemForBeat();
    }, onError: (Object e, StackTrace st) {
      PrintLog('Playback error: $e');
    });

    // The player is the source of truth for playing/paused. External changes
    // (media notification, headset, audio focus loss) land here too, so the
    // flag can not drift from what is actually audible.
    audioPlayer.playingStream.listen((playing) {
      if (_isPlaying == playing) return;
      _isPlaying = playing;
      final beat = _currentBeat;
      if (beat != null) _updateProgress?.call(_progress, beat);
      _savePosition();
    });

    // Playback has ended. Advancing through the queue and repeat one/all are
    // just_audio's job, completed only fires when the whole queue ran out:
    // rewind and stay paused.
    audioPlayer.processingStateStream.listen((state) async {
      if (state == ProcessingState.completed) {
        _playCounter.reset();
        if (_sleepEndOfTrack) _clearSleep();
        await audioPlayer.pause();
        await audioPlayer.seek(Duration.zero);
        _savePosition();
      }
    });

    // End-of-track sleep: the queue advancing on its own is the track
    // ending, so pause there instead of playing the next one.
    audioPlayer.positionDiscontinuityStream.listen((discontinuity) async {
      if (discontinuity.reason == PositionDiscontinuityReason.autoAdvance) {
        // also fires when repeat-one loops, each loop is a new play
        _playCounter.reset();
        if (_sleepEndOfTrack) {
          _clearSleep();
          await pause();
        }
      }
    });
  }

  /// Starts local restoration after the app's shared-preferences migration.
  /// Idempotent so bootstrap and tests may both safely request it.
  Future<void> startLaunchState() {
    if (_launchStateStarted) return launched;
    _launchStateStarted = true;
    launched = _loadLaunchState();
    return launched;
  }

  Future<void> _setupAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());

      // Headphones unplugged / bluetooth dropped: pause instead of switching
      // to the loudspeaker.
      session.becomingNoisyEventStream.listen((_) {
        audioPlayer.pause();
      });

      session.interruptionEventStream.listen((event) {
        if (event.begin) {
          switch (event.type) {
            case AudioInterruptionType.duck:
              audioPlayer.setVolume(audioPlayer.volume / 2);
            case AudioInterruptionType.pause:
            case AudioInterruptionType.unknown:
              if (audioPlayer.playing) {
                _pausedByInterruption = true;
                audioPlayer.pause();
              }
          }
        } else {
          switch (event.type) {
            case AudioInterruptionType.duck:
              audioPlayer.setVolume((audioPlayer.volume * 2).clamp(0.0, 1.0));
            case AudioInterruptionType.pause:
              if (_pausedByInterruption) audioPlayer.play();
              _pausedByInterruption = false;
            case AudioInterruptionType.unknown:
              _pausedByInterruption = false;
          }
        }
      });
    } catch (e) {
      // no audio_session backend on this platform, playback still works
      PrintLog('Audio session setup failed: $e');
    }
  }

  bool get isPlaying => _isPlaying;
  bool _isPlaying = false;

  bool _pausedByInterruption = false;

  // Sleep timer, session-only: either a wall-clock deadline or pause when
  // the current track ends. Never both at once.
  Timer? _sleepTimer;

  /// When the duration timer pauses playback, null when not armed.
  DateTime? get sleepUntil => _sleepUntil;
  DateTime? _sleepUntil;

  /// The originally picked length, so the sheet can mark the armed option.
  Duration? get sleepDuration => _sleepDuration;
  Duration? _sleepDuration;

  /// Pause when the current track finishes instead of at a fixed time.
  bool get sleepEndOfTrack => _sleepEndOfTrack;
  bool _sleepEndOfTrack = false;

  void Function()? _sleepChanged;

  void setSleepChangedCallback(void Function() sleepChanged) {
    _sleepChanged = sleepChanged;
  }

  /// Arms the timer for [duration]; null disarms. Replaces any earlier
  /// timer, including an end-of-track one.
  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndOfTrack = false;
    _sleepDuration = duration;
    _sleepUntil = duration == null ? null : DateTime.now().add(duration);
    if (duration != null) {
      _sleepTimer = Timer(duration, () async {
        _clearSleep();
        await pause();
      });
    }
    _sleepChanged?.call();
  }

  /// Pause when the current track ends. Replaces a duration timer.
  void setSleepEndOfTrack() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepUntil = null;
    _sleepDuration = null;
    _sleepEndOfTrack = true;
    _sleepChanged?.call();
  }

  void _clearSleep() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepUntil = null;
    _sleepDuration = null;
    _sleepEndOfTrack = false;
    _sleepChanged?.call();
  }

  double _progress = 0.0;

  // beat.key ('sourceId:id'), plain ids collide across servers
  String get beatKey => _beatKey;
  String _beatKey = '';

  Beat? get currentBeat => _currentBeat;
  Beat? _currentBeat;

  double get progress => _progress;

  /// True while the restored track is shown but its queue is not loaded.
  bool get restoredNotLoaded => _pending != null;

  /// Set while setBeatSource/setBeatMix waits on the player. Mid-load the
  /// platform still reports its pre-seek index (0), not the requested
  /// initialIndex, so index-driven events must be ignored until the load
  /// lands.
  bool _loadingSource = false;

  /// just_audio can emit a playback event with the previous/default index
  /// just after setAudioSources completes. Keep the requested beat stable in
  /// the UI until the player reports that source, then resume normal updates.
  String? _expectedLoadedBeatKey;

  /// Bumped by every load; a load that finds a newer id when its await lands
  /// was superseded and must not touch shared state (just_audio interrupts
  /// the older request when a new source is set).
  int _loadSeq = 0;

  BeatMix? get currentBeatMix => _currentBeatMix;
  BeatMix? _currentBeatMix;

  // read through sequenceState, the standalone getters ride a stream and
  // lag a tick behind setShuffleModeEnabled
  List<int> get shuffleIndices {
    final pending = _pending;
    if (pending != null) return _indicesOf(pending);
    return audioPlayer.sequenceState.shuffleIndices;
  }

  bool get shuffleEnabled =>
      _pending?.shuffle ?? audioPlayer.sequenceState.shuffleModeEnabled;

  List<int> _indicesOf(PlayStateRecord p) {
    final position = {
      for (var i = 0; i < p.queue.length; i++) p.queue[i].key: i
    };
    return [
      for (final key in p.order)
        if (position[key] != null) position[key]!
    ];
  }

  List<Beat> get recentBeats => _recentBeats;
  final List<Beat> _recentBeats = [];

  final List<MediaItem> beatMediaItems = [];
  final List<UriAudioSource> beatAudioSources = [];

  // set once the store has loaded, saves before that are dropped
  PlayStateStore? _playStateStore;
  DateTime _lastPlayStateSave = DateTime.fromMillisecondsSinceEpoch(0);
  static const _playStateSaveInterval = Duration(seconds: 5);

  // The restored track, shown but not loaded, until the first play loads
  // its queue. Shuffle, repeat and seeks made while it waits are kept here.
  PlayStateRecord? _pending;
  Future<bool>? _loading;
  PlayStateRecord? _canonicalQueueState;

  // queue index by beat key, rebuilt on every queue save. The position ticks
  // read it instead of searching the order.
  Map<String, int> _orderIndex = {};

  void Function()? _playStateRestored;

  // the queue in player order, playable beats only. _currentBeatMix.beats
  // keeps the unplayable ones so its indices do not line up with the player
  final List<Beat> queueBeats = [];

  Future<bool> setBeatSource(Beat beat) async {
    _pending = null;
    _canonicalQueueState = null;
    _currentBeatMix = null;

    final audioSource = _createSourceUri(beat);
    final audioSourceMediaItem = _createMediaItem(beat);

    beatMediaItems
      ..clear()
      ..add(audioSourceMediaItem);
    beatAudioSources
      ..clear()
      ..add(audioSource);
    queueBeats
      ..clear()
      ..add(beat);

    final loadId = ++_loadSeq;
    _loadingSource = true;
    _expectedLoadedBeatKey = beat.key;
    try {
      await audioPlayer.setAudioSource(audioSource);
    } catch (e) {
      PrintLog('Failed to load "${beat.title}": $e');
      if (loadId == _loadSeq) _expectedLoadedBeatKey = null;
      return false;
    } finally {
      if (loadId == _loadSeq) _loadingSource = false;
    }
    if (loadId != _loadSeq) return false;

    mediaItem.add(audioSourceMediaItem);

    _beatKey = beat.key;
    _currentBeat = beat;
    _progress = 0;
    _playCounter.reset();
    _recordRecent(beat);
    _savePlayState();
    return true;
  }

  Future<bool> setBeatMix(BeatMix? mix, Beat? initalBeat) async {
    if (mix == null) return false;

    // sample data has no stream url, skip it instead of handing the player an
    // unplayable source. Queue items carry the owning mix for subtitles.
    final beats = (mix.beats ?? const <Beat>[])
        .where((beat) => beat.isPlayable)
        .map((beat) =>
            beat.mixTitle == null ? beat.copyWith(mixTitle: mix.title) : beat)
        .toList();
    if (beats.isEmpty) {
      PrintLog('Nothing playable in "${mix.title}"');
      return false;
    }

    _pending = null;
    _canonicalQueueState = null;
    _currentBeatMix = mix;

    beatMediaItems.clear();
    beatAudioSources.clear();
    queueBeats.clear();

    var initialIndex = 0;

    for (var i = 0; i < beats.length; i++) {
      final beat = beats[i];
      beatMediaItems.add(_createMediaItem(beat));
      beatAudioSources.add(_createSourceUri(beat));
      queueBeats.add(beat);

      // match by key, plain ids collide across servers
      if (initalBeat != null && initalBeat.key == beat.key) {
        initialIndex = i;
      }
    }

    final loadId = ++_loadSeq;
    _loadingSource = true;
    _expectedLoadedBeatKey = beats[initialIndex].key;
    try {
      await loadPlayerQueue(
          beatAudioSources, initialIndex, DefaultShuffleOrder());
    } catch (e) {
      PrintLog('Failed to load mix "${mix.title}": $e');
      if (loadId == _loadSeq) {
        _currentBeatMix = null;
        _expectedLoadedBeatKey = null;
      }
      return false;
    } finally {
      if (loadId == _loadSeq) _loadingSource = false;
    }
    if (loadId != _loadSeq) return false;

    mediaItem.add(beatMediaItems[initialIndex]);

    final startBeat = beats[initialIndex];
    _beatKey = startBeat.key;
    _currentBeat = startBeat;
    _progress = 0;
    _playCounter.reset();
    _recordRecent(startBeat);
    _savePlayState();
    return true;
  }

  /// The one place a queue reaches the player. The restore passes the saved
  /// shuffle and repeat so they apply before anything can play; both stay
  /// paused. A restored queue is not preloaded, only the track that plays
  /// needs to be ready. Tests override this, the headless player can not load.
  Future<void> loadPlayerQueue(
      List<UriAudioSource> sources, int initialIndex, ShuffleOrder shuffleOrder,
      {bool? shuffle,
      LoopMode? repeat,
      Duration? initialPosition,
      bool preload = true}) async {
    await audioServiceReady;
    if (repeat != null) await audioPlayer.setLoopMode(repeat);
    if (shuffle != null) await audioPlayer.setShuffleModeEnabled(shuffle);
    await audioPlayer.setAudioSources(sources,
        preload: preload,
        initialIndex: initialIndex,
        initialPosition: initialPosition,
        shuffleOrder: shuffleOrder);
  }

  /// Shows the saved track at its saved position, paused. Nothing is loaded
  /// into the player and no file is checked here, that waits for the first
  /// play (see [_ensureLoaded]). Does nothing when a track is already shown.
  void restoreShown(PlayStateRecord? saved) {
    if (saved == null) return;
    if (_currentBeat != null || _loadingSource || _pending != null) return;

    final beat = saved.beat;
    // a record saved at the very end would seek past the track, start over
    final resumeAt =
        beat.duration > Duration.zero && saved.position >= beat.duration
            ? Duration.zero
            : saved.position;
    _pending = saved.copyWith(position: resumeAt);

    queueBeats
      ..clear()
      ..addAll(saved.queue);
    _currentBeatMix = _mixFor(saved, saved.queue);
    _currentBeat = beat;
    _beatKey = beat.key;
    _progress = beat.duration > Duration.zero
        ? (resumeAt.inMilliseconds / beat.duration.inMilliseconds)
            .clamp(0.0, 1.0)
        : 0.0;
    _playCounter.reset(positionMs: resumeAt.inMilliseconds);
    mediaItem.add(_createMediaItem(beat));
    _updateProgress?.call(_progress, beat);
    _playStateRestored?.call();
  }

  BeatMix? _mixFor(PlayStateRecord saved, List<Beat> beats) =>
      saved.kind == QueueKind.single
          ? null
          : BeatMix(
              id: saved.queueId,
              sourceId: saved.queueSourceId,
              title: saved.queueTitle,
              thumbnailUrl: '',
              trackCount: beats.length,
              beats: beats);

  /// Loads the restored queue the first time something plays it. False when
  /// nothing can play, the track stays shown and the next play tries again.
  Future<bool> _ensureLoaded() {
    if (_pending == null) return Future.value(true);
    return _loading ??= _loadPending().whenComplete(() => _loading = null);
  }

  /// Only tracks that can play now are queued: downloads always, streams only
  /// when a server can stream. If the current track can not play, the next
  /// playable one in the saved order is used.
  Future<bool> _loadPending() async {
    final pendingAtStart = _pending;
    final queueFuture = pendingAtStart == null || _playStateStore == null
        ? Future<PlayStateRecord?>.value(pendingAtStart)
        : _playStateStore!.loadFullQueue(pendingAtStart);
    var streaming = await (streamingReady ?? Future.value(false));
    final downloaded =
        await (downloadedKeys?.call() ?? Future.value(<String>{}));
    final loadedQueue = await queueFuture;
    if (loadedQueue != null && identical(_pending, pendingAtStart)) {
      _pending = loadedQueue;
      _canonicalQueueState = loadedQueue;
      _orderIndex = {
        for (var i = 0; i < loadedQueue.order.length; i++)
          loadedQueue.order[i]: i
      };
      queueBeats
        ..clear()
        ..addAll(loadedQueue.queue);
      _currentBeatMix = _mixFor(loadedQueue, loadedQueue.queue);
    }

    // a dead server fails the stream load, the second pass is downloads only
    for (var attempt = 0; attempt < 2; attempt++) {
      final saved = _pending;
      if (saved == null) return true;

      final playable = [
        for (final beat in saved.queue)
          if (_playableNow(beat, streaming, downloaded)) beat
      ];
      final start = _firstPlayableFrom(saved, playable);
      if (start == null) return false;
      if (await _loadRestored(saved, playable, start)) {
        _saveResumeState();
        return true;
      }
      streaming = false;
    }
    return false;
  }

  /// Hydrates the saved queue for the queue sheet without initializing the
  /// audio player. The media source remains lazy until playback is requested.
  Future<void> loadRestoredQueueForDisplay() async {
    final pending = _pending;
    final store = _playStateStore;
    if (pending == null || store == null || pending.queue.length > 1) return;
    final loaded = await store.loadFullQueue(pending);
    if (loaded == null || !identical(_pending, pending)) return;
    _pending = loaded;
    _canonicalQueueState = loaded;
    _orderIndex = {
      for (var i = 0; i < loaded.order.length; i++) loaded.order[i]: i
    };
    queueBeats
      ..clear()
      ..addAll(loaded.queue);
    _currentBeatMix = _mixFor(loaded, loaded.queue);
    _playStateRestored?.call();
  }

  bool _playableNow(Beat beat, bool streaming, Set<String> downloaded) =>
      downloaded.contains(beat.key) || (streaming && beat.isPlayable);

  Beat? _firstPlayableFrom(PlayStateRecord saved, List<Beat> playable) {
    final byKey = {for (final beat in playable) beat.key: beat};
    final current = byKey[saved.beat.key];
    if (current != null) return current;

    for (var i = saved.index < 0 ? 0 : saved.index + 1;
        i < saved.order.length;
        i++) {
      final beat = byKey[saved.order[i]];
      if (beat != null) return beat;
    }
    return null;
  }

  Future<bool> _loadRestored(
      PlayStateRecord saved, List<Beat> playable, Beat start) async {
    final sources = [for (final beat in playable) _createSourceUri(beat)];
    final initialIndex = playable.indexWhere((b) => b.key == start.key);
    // Keep the track index and position in the same deferred load request.
    // A separate seek resets just_audio's deferred initial seek values, which
    // can discard the saved index before the source is first loaded.
    final resumeAt = start.key != saved.beat.key ||
            (start.duration > Duration.zero && saved.position >= start.duration)
        ? Duration.zero
        : saved.position;

    beatMediaItems
      ..clear()
      ..addAll([for (final beat in playable) _createMediaItem(beat)]);
    beatAudioSources
      ..clear()
      ..addAll(sources);
    queueBeats
      ..clear()
      ..addAll(playable);

    final loadId = ++_loadSeq;
    _loadingSource = true;
    _expectedLoadedBeatKey = start.key;
    try {
      await loadPlayerQueue(sources, initialIndex, _shuffleOrderFor(saved),
          shuffle: saved.shuffle,
          repeat: saved.repeat,
          initialPosition: resumeAt,
          preload: false);
    } catch (e) {
      PrintLog('Failed to restore "${start.title}": $e');
      if (loadId == _loadSeq) _expectedLoadedBeatKey = null;
      return false;
    } finally {
      if (loadId == _loadSeq) _loadingSource = false;
    }
    if (loadId != _loadSeq) return false;

    _pending = null;
    _canonicalQueueState = saved;
    _currentBeatMix = saved.kind == QueueKind.single
        ? null
        : BeatMix(
            id: saved.queueId,
            sourceId: saved.queueSourceId,
            title: saved.queueTitle,
            thumbnailUrl: '',
            trackCount: playable.length,
            beats: playable);

    mediaItem.add(_createMediaItem(start));
    _beatKey = start.key;
    _currentBeat = start;
    _progress = start.duration > Duration.zero
        ? (resumeAt.inMilliseconds / start.duration.inMilliseconds)
            .clamp(0.0, 1.0)
        : 0.0;
    _playCounter.reset(positionMs: resumeAt.inMilliseconds);
    _updateProgress?.call(_progress, start);

    return true;
  }

  ShuffleOrder _shuffleOrderFor(PlayStateRecord saved) {
    if (!saved.shuffle) return DefaultShuffleOrder();

    final position = {
      for (var i = 0; i < queueBeats.length; i++) queueBeats[i].key: i
    };
    final seen = <int>{};
    final indices = <int>[];
    for (final key in saved.order) {
      final i = position[key];
      if (i != null && seen.add(i)) indices.add(i);
    }
    // a saved order that misses a track must not leave it out of the walk
    for (var i = 0; i < queueBeats.length; i++) {
      if (seen.add(i)) indices.add(i);
    }
    return _SavedShuffleOrder(indices);
  }

  QueueKind _queueKind(BeatMix? mix) {
    if (mix == null) return QueueKind.single;
    if (mix.sourceId == shuffleAllSourceId) return QueueKind.shuffleAll;
    if (mix.sourceId == likedSourceId) return QueueKind.liked;
    return QueueKind.mix;
  }

  PlayStateRecord _snapshot(Beat beat) {
    final canonical = _canonicalQueueState;
    final queue = canonical == null
        ? List<Beat>.of(queueBeats)
        : List<Beat>.of(canonical.queue);
    final sequence = shuffleEnabled
        ? shuffleIndices
        : [for (var i = 0; i < queueBeats.length; i++) i];
    final playableOrder = [
      for (final i in sequence)
        if (i < queueBeats.length) queueBeats[i].key
    ];
    final order = canonical == null
        ? playableOrder
        : _mergePlayableOrder(
            canonical.order, playableOrder, playableOrder.toSet());
    _orderIndex = {for (var i = 0; i < order.length; i++) order[i]: i};
    final mix = _currentBeatMix;

    return PlayStateRecord(
      beat: beat,
      position: audioPlayer.position,
      kind: _queueKind(mix),
      queueSourceId: mix?.sourceId ?? '',
      queueId: mix?.id ?? 0,
      queueTitle: mix?.title ?? '',
      queue: queue,
      order: order,
      index: _orderIndex[beat.key] ?? 0,
      shuffle: shuffleEnabled,
      repeat: audioPlayer.loopMode,
      volume: PlayStateStore.defaultVolume,
      queueRevision: _newQueueRevision(),
    );
  }

  List<String> _mergePlayableOrder(
      List<String> canonical, List<String> playable, Set<String> available) {
    final pending = playable.iterator;
    final result = <String>[];
    for (final key in canonical) {
      if (available.contains(key) && pending.moveNext()) {
        result.add(pending.current);
      } else {
        result.add(key);
      }
    }
    while (pending.moveNext()) {
      result.add(pending.current);
    }
    return result;
  }

  int _revisionCounter = 0;
  String _newQueueRevision() =>
      '${DateTime.now().microsecondsSinceEpoch}-${++_revisionCounter}';

  // Called when the queue, its order, shuffle, repeat or the current track
  // changes. Dropped while a load is in flight (the lists are half built).
  // Writes the queue key, so it is never called from the position tick.
  void _savePlayState() {
    final store = _playStateStore;
    final beat = _currentBeat;
    if (store == null || beat == null) return;
    if (_loadingSource) return;

    final pending = _pending;
    final record = pending == null
        ? _snapshot(beat)
        : pending.copyWith(
            volume: PlayStateStore.defaultVolume,
            queueRevision: _newQueueRevision());
    _canonicalQueueState = record;

    _lastPlayStateSave = DateTime.now();
    unawaited(store
        .saveQueue(record)
        .catchError((Object e) => PrintLog('Saving play state failed: $e')));
  }

  // Track transitions only update this compact record. The full queue is
  // written when the queue/order/shuffle/repeat changes.
  void _saveResumeState() {
    final store = _playStateStore;
    final beat = _currentBeat;
    if (store == null || beat == null || _loadingSource) return;
    final pending = _pending;
    final current = pending == null
        ? PlayStateRecord(
            beat: beat,
            position: audioPlayer.position,
            kind: _queueKind(_currentBeatMix),
            queueSourceId: _currentBeatMix?.sourceId ?? '',
            queueId: _currentBeatMix?.id ?? 0,
            queueTitle: _currentBeatMix?.title ?? '',
            queue: [beat],
            order: [beat.key],
            index: _orderIndex[beat.key] ?? 0,
            shuffle: shuffleEnabled,
            repeat: audioPlayer.loopMode,
            volume: PlayStateStore.defaultVolume,
            queueRevision: _canonicalQueueState?.queueRevision ?? '',
          )
        : pending.copyWith(
            beat: beat,
            position: pending.position,
            index: _orderIndex[beat.key] ?? pending.index,
            queue: [beat],
            order: [beat.key],
            volume: PlayStateStore.defaultVolume,
            queueRevision: _canonicalQueueState?.queueRevision ?? '',
          );
    _lastPlayStateSave = DateTime.now();
    unawaited(store
        .saveResume(current)
        .catchError((Object e) => PrintLog('Saving play state failed: $e')));
  }

  // Where playback is: the position, the track and its index. Runs on the
  // 5 second tick and on play, pause, seek, and never rewrites
  // the queue.
  void _savePosition() {
    final store = _playStateStore;
    final beat = _currentBeat;
    if (store == null || beat == null || _loadingSource) return;

    final pending = _pending;
    _lastPlayStateSave = DateTime.now();
    unawaited(store
        .savePosition(PlayPositionRecord(
          beatKey: beat.key,
          position: pending?.position ?? audioPlayer.position,
          index: pending?.index ?? _orderIndex[beat.key] ?? 0,
          volume: PlayStateStore.defaultVolume,
          queueRevision: _canonicalQueueState?.queueRevision ?? '',
        ))
        .catchError((Object e) => PrintLog('Saving play position failed: $e')));
  }

  @visibleForTesting
  void debugSavePosition() => _savePosition();

  Future<bool> togglePlay() async {
    if (!await _ensureLoaded()) return false;

    if (_currentBeat == null) {
      _setCurrentBeat();

      if (_currentBeat != null) {
        bool? loaded = await setBeatSource(_currentBeat!);

        if (!loaded) {
          removeRecent(_currentBeat!.key);
          return false;
        }
      }
    }

    // the player, not our flag, decides: the flag rides playingStream and is
    // written only there
    final playing = audioPlayer.playing;

    if (playing) {
      await audioPlayer.pause();
    } else {
      // play()'s future only completes when playback pauses or ends later,
      // awaiting it here would block the caller for the whole track
      unawaited(startPlayer());
    }

    return !playing;
  }

  /// The player's play call, a seam so the headless tests can see it.
  Future<void> startPlayer() => audioPlayer.play();

  PlayStateRecord _pendingWithShuffle(PlayStateRecord p, bool shuffle) {
    final order =
        shuffle ? ([...p.order]..shuffle()) : [for (final b in p.queue) b.key];
    return p.copyWith(
      shuffle: shuffle,
      order: order,
      index: order.indexOf(p.beat.key).clamp(0, order.length),
    );
  }

  void setShuffleModeEnabled(bool shuffle) async {
    final pending = _pending;
    if (pending != null) {
      await loadRestoredQueueForDisplay();
      final fullPending = _pending ?? pending;
      _pending = _pendingWithShuffle(fullPending, shuffle);
      _savePlayState();
      return;
    }

    await audioPlayer.setShuffleModeEnabled(shuffle);
    // just_audio only shuffles on load, so without this off->on->on replays
    // the identical walk, anchored at the load-time index instead of the
    // track playing now
    if (shuffle) {
      await audioPlayer.shuffle();
      // TODO this will be a seperate PR for the actual shuffled state
      // final shuffledAudios = audioPlayer.audioSources;

      // List<Beat> _temp = List<Beat>.filled(queueBeats.length, queueBeats[0], growable: false);

      // for(var i = 0; i < shuffledAudios.length; i++ ){
      //   final audio = shuffledAudios[i];
      //   final audioTag = audio.sequence[0].tag.toString().trim();
      //   final hasMatch = fetchSourceAndIdExpression.hasMatch(audioTag);

      //   if(hasMatch)
      //   {
      //     final matches = fetchSourceAndIdExpression.allMatches(audioTag);

      //     if(matches.isEmpty) continue;

      //     final match = matches.first;

      //     final source = match[1];
      //     final id = match[2];

      //     final beat = queueBeats.where((b) => b.audioUrl!.contains(source!) && b.id == int.parse(id!)).firstOrNull;

      //     if(beat == null) continue;

      //     _temp[i] = beat;
      //   }
      // }

      // queueBeats.clear();
      // queueBeats.addAll(_temp);
    }
    _savePlayState();
  }

  void setLoopMode(LoopMode mode) async {
    final pending = _pending;
    if (pending != null) {
      await loadRestoredQueueForDisplay();
      _pending = (_pending ?? pending).copyWith(repeat: mode);
      _savePlayState();
      return;
    }

    await audioPlayer.setLoopMode(mode);
    _savePlayState();
  }

  LoopMode get repeatMode => _pending?.repeat ?? audioPlayer.loopMode;

  /// Saves the current playback checkpoint when the app is backgrounded.
  void checkpointPosition() => _savePosition();

  void setUpdateProgressCallback(VoidCallbackUpdateProgress updateProgress) {
    _updateProgress = updateProgress;
  }

  void setRecentsChangedCallback(void Function() recentsChanged) {
    _recentsChanged = recentsChanged;
  }

  void setPlayStateRestoredCallback(void Function() restored) {
    _playStateRestored = restored;
  }

  void setPlayCountedCallback(void Function(Beat beat, BeatMix? mix) cb) {
    _onPlayCounted = cb;
  }

  void updateProgress(Duration position) async {
    // the restored track is shown, not loaded: the player's zero is no position
    if (_pending != null) return;

    final beat = _currentBeat;
    if (beat == null) return;

    // a kill mid-track must not lose more than a few seconds of position
    if (audioPlayer.playing &&
        DateTime.now().difference(_lastPlayStateSave) >=
            _playStateSaveInterval) {
      _savePosition();
    }

    // the player's decoded duration when known, catalog metadata while loading
    final totalMs =
        audioPlayer.duration?.inMilliseconds ?? beat.duration.inMilliseconds;

    // play counting runs before the zero-duration guard, an unknown length
    // falls back to the counter's flat 30s rule instead of never counting
    if (_playCounter.onTick(position.inMilliseconds, totalMs)) {
      _onPlayCounted?.call(beat, _currentBeatMix);
    }

    if (totalMs == 0) {
      return;
    }

    // Set progress directly from the actual position
    _progress = (position.inMilliseconds / totalMs).clamp(0.0, 1.0);

    // Callback so the UI gets updated with the correct data
    _updateProgress?.call(_progress, beat);
  }

  // The system (notification, headset, Android Auto) sends explicit play and
  // pause commands, these have to be idempotent instead of blind toggles.
  @override
  Future<void> play() async {
    if (!audioPlayer.playing) await togglePlay();
  }

  @override
  Future<void> pause() async {
    if (audioPlayer.playing) await togglePlay();
  }

  @override
  Future<void> stop() async {
    // no counter reset here: stop keeps the source and position, so tapping
    // the same track resumes the same listen-through and must not count twice
    await audioPlayer.stop();
    // let audio_service tear down the notification / foreground service
    await super.stop();

    _savePosition();
  }

  @override
  Future<void> seek(Duration position) async {
    _setCurrentBeat();
    await setSeek(position);
  }

  Future<void> setSeek(Duration position) async {
    final target = position < Duration.zero ? Duration.zero : position;
    final pending = _pending;
    if (pending != null) {
      _pending = pending.copyWith(position: target);
      _savePosition();
      return;
    }

    await audioPlayer.seek(target);
    _savePosition();
  }

  @override
  Future<void> skipToNext() async {
    // a manual skip means someone is awake, drop an end-of-track sleep
    if (_sleepEndOfTrack) _clearSleep();
    if (!await _ensureLoaded()) return;
    if (audioPlayer.hasNext) {
      await audioPlayer.seekToNext();
      _setCurrentBeat();
      _setMediaItemForBeat();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (_sleepEndOfTrack) _clearSleep();
    if (!await _ensureLoaded()) return;
    if (audioPlayer.hasPrevious) {
      await audioPlayer.seekToPrevious();
      _setCurrentBeat();
      _setMediaItemForBeat();
    }
  }

  // seeking by index leaves the shuffle order alone
  @override
  Future<void> skipToQueueItem(int index) async {
    // a manual jump means someone is awake, drop an end-of-track sleep
    if (_sleepEndOfTrack) _clearSleep();
    if (!await _ensureLoaded()) return;
    if (index < 0 || index >= queueBeats.length) return;
    await audioPlayer.seek(Duration.zero, index: index);
    _setCurrentBeat();
    _setMediaItemForBeat();
  }

  /// Drops every copy of a hidden song from the loaded queue. When it is the
  /// track playing, playback moves on to the next one in play order, or
  /// pauses on the first remaining track when nothing follows. An emptied
  /// queue stops and clears. Unhiding never adds the song back here.
  Future<void> removeFromQueue(String beatKey) async {
    if (!await _ensureLoaded()) return;

    final plan = QueueRemoval.plan(
      keys: [for (final beat in queueBeats) beat.key],
      order: shuffleEnabled
          ? shuffleIndices
          : [for (var i = 0; i < queueBeats.length; i++) i],
      current: audioPlayer.currentIndex,
      repeatAll: audioPlayer.loopMode == LoopMode.all,
      hiddenKey: beatKey,
    );
    if (plan == null) return;

    final moveTo = plan.moveTo;
    if (plan.emptied) {
      await audioPlayer.stop();
    } else if (moveTo != null) {
      if (plan.pause) await audioPlayer.pause();
      await audioPlayer.seek(Duration.zero, index: moveTo);
      _setCurrentBeat();
      _setMediaItemForBeat();
    }

    for (final i in plan.removeAt.reversed) {
      await audioPlayer.removeAudioSourceAt(i);
      beatMediaItems.removeAt(i);
      beatAudioSources.removeAt(i);
      queueBeats.removeAt(i);
    }

    if (plan.emptied) {
      _canonicalQueueState = null;
      _currentBeat = null;
      _beatKey = '';
      _currentBeatMix = null;
      _progress = 0;
      mediaItem.add(null);
      final store = _playStateStore;
      if (store != null) {
        unawaited(store.clear().catchError(
            (Object e) => PrintLog('Clearing play state failed: $e')));
      }
    } else {
      final canonical = _canonicalQueueState;
      if (canonical != null) {
        _canonicalQueueState = canonical.copyWith(
          queue: canonical.queue.where((beat) => beat.key != beatKey).toList(),
          order: canonical.order.where((key) => key != beatKey).toList(),
          queueRevision: _newQueueRevision(),
        );
      }
      _savePlayState();
    }
  }

  void _setCurrentBeat() {
    // acting on a mid-load event would flash the wrong row as playing and
    // record a history entry for a track that never played
    if (_loadingSource) return;

    var id = _getCurrentAudioSourceTagId();
    if (id == "") return;
    if (_isStaleInitialLoadEvent(id)) return;

    // single beat playback has no mix to look tracks up in
    final beats = _currentBeatMix?.beats;
    if (beats == null) return;

    final index = beats.indexWhere((i) => i.key == id);
    if (index == -1) return;
    final currentBeat = beats[index];

    if (currentBeat.key != _currentBeat?.key) {
      _currentBeat = currentBeat;
      _beatKey = currentBeat.key;
      _progress = 0;
      _playCounter.reset();
      _recordRecent(currentBeat);
      _saveResumeState();
      _updateProgress?.call(_progress, currentBeat);
    }
  }

  void _setMediaItemForBeat() {
    var id = _getCurrentAudioSourceTagId();
    if (id == "") return;
    if (_isStaleInitialLoadEvent(id)) return;

    final index = beatMediaItems.indexWhere((i) => i.id == id);
    if (index == -1) return;

    // only rebroadcast on an actual change, this runs on every player event
    if (mediaItem.valueOrNull?.id != id) {
      mediaItem.add(beatMediaItems[index]);
    }
  }

  bool _isStaleInitialLoadEvent(String beatKey) {
    final expected = _expectedLoadedBeatKey;
    if (expected == null) return false;
    if (beatKey != expected) return true;
    _expectedLoadedBeatKey = null;
    return false;
  }

  /// Sets the current beat without touching the audio platform, so tests
  /// can drive [updateProgress] headlessly (setBeatSource fails before
  /// assigning the beat when there is no platform player).
  @visibleForTesting
  void debugSetNowPlaying(Beat beat, {BeatMix? mix, List<Beat>? queue}) {
    _currentBeat = beat;
    _beatKey = beat.key;
    _currentBeatMix = mix;
    if (queue != null) {
      queueBeats
        ..clear()
        ..addAll(queue);
    }
    _playCounter.reset();
  }

  String _getCurrentAudioSourceTagId() {
    var index = audioPlayer.currentIndex;
    if (index == null || index >= audioPlayer.audioSources.length) return "";
    var currentSource = audioPlayer.audioSources[index] as UriAudioSource;
    return currentSource.tag.toString();
  }

  // Play history, newest first. A replayed beat moves back to the top instead
  // of appearing twice, the oldest entry drops off past the cap. Persisted so
  // it survives an app restart.
  static const _maxRecents = 15;
  void _recordRecent(Beat beat) {
    _recentBeats.removeWhere((b) => b.key == beat.key);
    _recentBeats.insert(0, beat);
    if (_recentBeats.length > _maxRecents) _recentBeats.removeLast();
    unawaited(_historyStore.save(_recentBeats));
    _recentsChanged?.call();
  }

  /// Drops a beat that turned out unplayable from the history so it does
  /// not linger on the home screen. No-op when it is not in there.
  void removeRecent(String key) {
    final before = _recentBeats.length;
    _recentBeats.removeWhere((b) => b.key == key);
    if (_recentBeats.length == before) return;
    unawaited(_historyStore.save(_recentBeats));
    _recentsChanged?.call();
  }

  // Reads the saved play state and the history on startup. The saved track is
  // shown at once, paused, and the player is not touched. Anything already
  // played before the load finished stays on top of the restored entries.
  Future<void> _loadLaunchState() async {
    final store = _injectedStore ?? await PlayStateStore.instance();
    _playStateStore = store;
    restoreShown(store.saved);

    final stored = await _historyStore.load();
    if (stored.isEmpty) return;

    for (final beat in stored) {
      if (_recentBeats.any((b) => b.key == beat.key)) continue;
      if (_recentBeats.length >= _maxRecents) break;
      _recentBeats.add(beat);
    }
    _recentsChanged?.call();
  }

  // Helpers functions
  UriAudioSource _createSourceUri(Beat beat) {
    final local = localSourceResolver?.call(beat);
    return AudioSource.uri(
        local != null ? Uri.file(local) : mediaUri(beat.audioUrl!),
        tag: beat.key);
  }

  MediaItem _createMediaItem(Beat beat) => MediaItem(
      id: beat.key,
      album: beat.mixTitle ?? _currentBeatMix?.title,
      title: beat.title,
      // the notification's second line follows the app: owning mix, artist
      // fallback, nothing when it would repeat the title
      artist: beat.subtitle.isEmpty ? null : beat.subtitle,
      duration: beat.duration,
      artUri: beat.thumbnailUrl.isEmpty ? null : mediaUri(beat.thumbnailUrl));

  PlaybackState _transformEvent(PlaybackEvent event) {
    return PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        if (audioPlayer.playing) MediaControl.pause else MediaControl.play,
        MediaControl.stop,
        MediaControl.skipToNext
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
      },
      androidCompactActionIndices: const [0, 1, 3],
      processingState: const {
        ProcessingState.idle: AudioProcessingState.idle,
        ProcessingState.loading: AudioProcessingState.loading,
        ProcessingState.buffering: AudioProcessingState.buffering,
        ProcessingState.ready: AudioProcessingState.ready,
        ProcessingState.completed: AudioProcessingState.completed,
      }[audioPlayer.processingState]!,
      playing: audioPlayer.playing,
      updatePosition: audioPlayer.position,
      bufferedPosition: audioPlayer.bufferedPosition,
      speed: audioPlayer.speed,
      queueIndex: event.currentIndex,
    );
  }
}
