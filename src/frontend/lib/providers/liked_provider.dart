import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:liberated_beats/config/helpers.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:liberated_beats/data/offline_media_store.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/services/beat_download_service.dart';

/// Liked songs, the library of beatmixes, offline mixes and dislikes.
///
/// A like only records the song, it never downloads. A song can be
/// downloaded on its own (that also likes it). A mix is in the library once
/// added, and "available offline" is a separate per-mix switch that
/// downloads every track the user has not disliked.
///
/// Files are shared by identity: a beat that is liked, or sits in an offline
/// mix, exists once on disk. A file is deleted only when nothing needs it:
/// a downloaded liked song, an offline mix that contains the beat (unless
/// the beat is disliked), or a library mix's cover. Dislikes hide a beat
/// everywhere, unlike it and remove its files. Everything liked keeps
/// playing after its server is removed.
class LikedProvider extends ChangeNotifier {
  LikedProvider(this._store, this._files, this._downloader,
      {bool? supportsDownloads})
      : _supportsDownloads = supportsDownloads ?? offlineSupported;

  final LikedStore _store;
  final OfflineMediaStore _files;
  final MediaDownloader _downloader;

  /// Downloads are Android-only (see [offlineSupported]). Elsewhere likes
  /// and library mixes still work, they just stream.
  bool get supportsDownloads => _supportsDownloads;
  final bool _supportsDownloads;

  List<LikedBeat> _liked = [];
  List<LikedMix> _likedMixes = [];
  List<DislikedBeat> _dislikes = [];
  final Set<String> _dislikedKeys = {};
  String _root = '';
  bool _loaded = false;
  int _offlineBytes = 0;

  List<LikedBeat> get liked => _liked;

  List<LikedMix> get likedMixes => _likedMixes;

  List<DislikedBeat> get dislikes => List.unmodifiable(_dislikes);

  int get dislikeCount => _dislikes.length;

  int get count => _liked.length;

  int get mixCount => _likedMixes.length;

  int get downloadedCount => _liked.where((b) => b.downloaded).length;

  /// Total playtime of the liked songs that are not disliked, the liked
  /// screen shows it.
  Duration get likedDuration => [
        for (final b in _liked)
          if (!isDisliked(b.key)) b
      ].fold(Duration.zero, (sum, b) => sum + b.duration);

  /// Tracks of the offline mixes that are not disliked, deduped by nothing:
  /// the same beat in two offline mixes counts twice, as before.
  Iterable<LikedBeat> get _offlineTracks => [
        for (final mix in _likedMixes)
          if (mix.offline)
            for (final b in mix.beats)
              if (!isDisliked(b.key)) b
      ];

  // liked songs and offline mix tracks together, what the storage card shows
  int get totalTrackCount => count + _offlineTracks.length;

  int get totalDownloadedCount =>
      downloadedCount + _offlineTracks.where((b) => b.downloaded).length;

  int get pendingTrackCount => _stateCount('pending');

  int get failedTrackCount => _stateCount('failed');

  int _stateCount(String state) =>
      _liked.where((b) => b.state == state).length +
      _offlineTracks.where((b) => b.state == state).length;

  /// What the downloads (audio + thumbnails) take up on disk.
  int get offlineBytes => _offlineBytes;

  bool get isLoaded => _loaded;

  bool get hasAnything => count > 0 || mixCount > 0;

  bool isLiked(String key) => _likedRecord(key) != null;

  /// Whether the mix is in the library (offline or not).
  bool isMixLiked(String key) => _mixRecord(key) != null;

  bool isOfflineMix(String key) => _mixRecord(key)?.offline ?? false;

  bool isDisliked(String key) => _dislikedKeys.contains(key);

  /// [beats] without the disliked ones. Use it everywhere a list is shown.
  List<Beat> visibleBeats(List<Beat> beats) => [
        for (final b in beats)
          if (!isDisliked(b.key)) b
      ];

  final _ready = Completer<void>();

  /// Completes once the records are in memory, even when loading failed, so
  /// playback never waits on it for good.
  Future<void> get ready => _ready.future;

  /// Keys of every beat with a finished download, through a liked song or
  /// a library mix. Memory only, no file checks: [localAudioFor] still
  /// verifies the file at play time.
  Set<String> downloadedKeys() => {
        for (final b in _liked)
          if (b.downloaded && !isDisliked(b.key)) b.key,
        for (final m in _likedMixes)
          for (final b in m.beats)
            if (b.downloaded && !isDisliked(b.key)) b.key,
      };

  /// Called once on startup: dirs, hydrate, then cleanup + retries.
  Future<void> init() async {
    try {
      await _files.ensureDirs();
      _root = await _files.root();
      _liked = await _store.all();
      _likedMixes = await _store.allMixes();
      _dislikes = await _store.allDislikes();
      _dislikedKeys
        ..clear()
        ..addAll([for (final d in _dislikes) d.key]);
      _loaded = true;
    } finally {
      if (!_ready.isCompleted) _ready.complete();
    }
    await _refreshBytes();
    await _maintenance();
  }

  LikedBeat? _likedRecord(String key) {
    for (final b in _liked) {
      if (b.key == key) return b;
    }
    return null;
  }

  LikedMix? _mixRecord(String key) {
    for (final m in _likedMixes) {
      if (m.key == key) return m;
    }
    return null;
  }

  LikedBeat? _beatIn(LikedMix mix, String key) {
    for (final b in mix.beats) {
      if (b.key == key) return b;
    }
    return null;
  }

  // a new like is 'none' (liked, nothing downloaded), callers settle it to
  // 'done' when the file is already on disk
  LikedBeat _beatRecord(Beat beat, DateTime likedAt) {
    return LikedBeat(
      id: beat.id,
      sourceId: beat.sourceId,
      title: beat.title,
      artist: beat.artist,
      thumbnailUrl: beat.thumbnailUrl,
      streamingUrl: beat.audioUrl ?? '',
      duration: beat.duration,
      likedAt: likedAt,
      state: 'none',
      audioPath: _files.audioRelPath(beat),
      artPath: _files.artRelPath(beat),
      mixTitle: beat.mixTitle,
    );
  }

  Future<void> _saveLiked(LikedBeat record) async {
    await _store.put(record);
    final i = _liked.indexWhere((b) => b.key == record.key);
    if (i >= 0) {
      _liked[i] = record;
    } else {
      _liked.insert(0, record);
    }
  }

  Future<void> _saveMix(LikedMix mix) async {
    await _store.putMix(mix);
    final i = _likedMixes.indexWhere((m) => m.key == mix.key);
    if (i >= 0) {
      _likedMixes[i] = mix;
    } else {
      _likedMixes.insert(0, mix);
    }
  }

  Future<void> _addDislike(DislikedBeat beat) async {
    await _store.putDislike(beat);
    _dislikes.removeWhere((d) => d.key == beat.key);
    _dislikes.insert(0, beat);
    _dislikedKeys.add(beat.key);
  }

  Future<void> _dropDislike(String key) async {
    await _store.removeDislike(key);
    _dislikes.removeWhere((d) => d.key == key);
    _dislikedKeys.remove(key);
  }

  /// Likes a song. Nothing downloads, the song streams until
  /// [downloadSong] is called. A disliked song gets its dislike cleared.
  Future<void> toggleLike(Beat beat) async {
    if (isLiked(beat.key)) return _unlike(beat.key);

    final wasDisliked = isDisliked(beat.key);
    if (wasDisliked) await _dropDislike(beat.key);
    final record = _beatRecord(beat, DateTime.now());
    await _saveLiked(record);
    notifyListeners();

    // already on disk through an offline mix, so it shows as downloaded
    if (await _files.exists(record.audioPath)) {
      await _markPresent(record.audioPath);
      notifyListeners();
    }
    // an offline mix still holds it, so it comes back to disk
    if (wasDisliked) {
      await _redownload(beat.key);
      await _refreshBytes();
    }
  }

  /// Downloads a song and likes it, the song lands in Liked Songs. A failed
  /// download keeps the like with state 'failed', startup retries it.
  Future<void> downloadSong(Beat beat) async {
    if (!_supportsDownloads) return;

    if (isDisliked(beat.key)) await _dropDislike(beat.key);
    final base = _likedRecord(beat.key) ?? _beatRecord(beat, DateTime.now());
    await _saveLiked(base.withState('pending'));
    notifyListeners();

    await _downloadLiked(beat.key);
  }

  /// Adds the mix to the library, or removes it. Adding does not download.
  /// Removing an offline mix deletes the files nothing else needs.
  Future<void> toggleLikeMix(BeatMix mix) async {
    if (isMixLiked(mix.key)) return _unlikeMix(mix.key);

    await _addMix(mix);
    notifyListeners();
  }

  /// Turns the offline switch on or off. The mix is added to the library
  /// first when it is not there yet. Turning it on downloads every track
  /// that is not disliked. Turning it off deletes what nothing else needs.
  /// Without download support the flag is still stored, so it applies on a
  /// platform that can download.
  Future<void> setMixOffline(BeatMix mix, bool offline) async {
    var record = _mixRecord(mix.key);
    if (record == null) {
      if (!offline) return;
      record = await _addMix(mix);
      if (record == null) return; // nothing to keep offline
    }
    if (record.offline == offline) return;

    await _saveMix(record.withOffline(offline));
    notifyListeners();

    if (!offline) {
      for (final b in record.beats) {
        await _deleteIfUnowned(b.audioPath);
        await _deleteIfUnowned(b.artPath);
      }
      await _refreshBytes();
      return;
    }

    if (!_supportsDownloads) return;
    await _downloadMix(mix.key);
  }

  /// Adds the mix to the library without downloading. Null when the mix has
  /// no tracks.
  Future<LikedMix?> _addMix(BeatMix mix) async {
    final beats = mix.beats ?? const <Beat>[];
    if (beats.isEmpty) return null;

    final likedAt = DateTime.now();
    final records = <LikedBeat>[];
    for (final b in beats) {
      // stamp the owning mix on beats that do not carry one yet
      final beat = b.mixTitle == null ? b.copyWith(mixTitle: mix.title) : b;
      records.add(_beatRecord(beat, likedAt));
    }
    final record = LikedMix(
      id: mix.id,
      sourceId: mix.sourceId,
      title: mix.title,
      thumbnailUrl: mix.thumbnailUrl,
      artPath: _files.mixArtRelPath(mix),
      likedAt: likedAt,
      beats: records,
    );
    await _saveMix(record);
    notifyListeners();
    for (final b in records) {
      if (await _files.exists(b.audioPath)) await _markPresent(b.audioPath);
    }
    return _mixRecord(record.key);
  }

  /// Downloads the song and sorts out the record. Deletes what turned out
  /// unneeded (the song was unliked or disliked while downloading).
  Future<void> _downloadLiked(String key) async {
    final record = _likedRecord(key);
    if (record == null) return;

    final state = await _fetchFiles(record);
    if (state == 'done') {
      await _markPresent(record.audioPath);
    } else {
      final latest = _likedRecord(key);
      if (latest != null) await _saveLiked(latest.withState(state));
    }
    await _deleteIfUnowned(record.audioPath);
    await _deleteIfUnowned(record.artPath);
    notifyListeners();
    await _refreshBytes();
  }

  /// Downloads the mix cover and every track that is not disliked and not
  /// on disk yet. Stops when the mix is removed or turned off meanwhile.
  Future<void> _downloadMix(String key) async {
    final mix = _mixRecord(key);
    if (mix == null || !mix.offline) return;

    if (mix.thumbnailUrl.startsWith('http') &&
        !await _files.exists(mix.artPath)) {
      await _downloader.fetch(mix.thumbnailUrl, OfflineMediaStore.artDir,
          mix.artPath.split('/').last);
      await _deleteIfUnowned(mix.artPath);
    }

    for (final beatKey in [for (final b in mix.beats) b.key]) {
      final latest = _mixRecord(key);
      if (latest == null || !latest.offline) break;

      final beat = _beatIn(latest, beatKey);
      if (beat == null || isDisliked(beatKey)) continue;
      if (beat.downloaded && await _files.exists(beat.audioPath)) continue;

      final state = await _fetchFiles(beat);
      if (state == 'done') {
        await _markPresent(beat.audioPath);
      } else {
        final now = _mixRecord(key);
        if (now != null) {
          await _saveMix(now.withBeats([
            for (final b in now.beats) b.key == beatKey ? b.withState(state) : b
          ]));
        }
      }
      await _deleteIfUnowned(beat.audioPath);
      await _deleteIfUnowned(beat.artPath);
      notifyListeners();
      await _refreshBytes(); // live progress in library and settings
    }
  }

  /// Fetches a beat that an offline mix (or a restored dislike) needs, once
  /// for every record that shares its file.
  Future<void> _redownload(String key) async {
    if (!_supportsDownloads) return;

    LikedBeat? source;
    for (final mix in _likedMixes) {
      if (mix.offline) source ??= _beatIn(mix, key);
    }
    if (source == null) return;

    final state = await _fetchFiles(source);
    if (state == 'done') await _markPresent(source.audioPath);
    await _deleteIfUnowned(source.audioPath);
    await _deleteIfUnowned(source.artPath);
  }

  // downloads audio (skipped when the file is already on disk) and art,
  // returns the resulting state
  Future<String> _fetchFiles(LikedBeat record) async {
    var state = 'failed';
    if (await _files.exists(record.audioPath)) {
      state = 'done';
    } else if (record.streamingUrl.startsWith('http')) {
      final ok = await _downloader.fetch(record.streamingUrl,
          OfflineMediaStore.tracksDir, record.audioPath.split('/').last);
      state = ok ? 'done' : 'failed';
    }
    // art is best effort, a missing thumbnail never fails the beat
    if (record.thumbnailUrl.startsWith('http') &&
        !await _files.exists(record.artPath)) {
      await _downloader.fetch(record.thumbnailUrl, OfflineMediaStore.artDir,
          record.artPath.split('/').last);
    }
    return state;
  }

  Future<void> _unlike(String key) async {
    final record = _likedRecord(key)!;
    await _store.remove(key);
    _liked.removeWhere((b) => b.key == key);
    notifyListeners();
    await _deleteIfUnowned(record.audioPath);
    await _deleteIfUnowned(record.artPath);
    await _refreshBytes();
  }

  Future<void> _unlikeMix(String key) async {
    final record = _mixRecord(key)!;
    await _store.removeMix(key);
    _likedMixes.removeWhere((m) => m.key == key);
    notifyListeners();
    await _deleteIfUnowned(record.artPath);
    for (final b in record.beats) {
      await _deleteIfUnowned(b.audioPath);
      await _deleteIfUnowned(b.artPath);
    }
    await _refreshBytes();
  }

  /// Every relative path something still needs: liked songs that asked for
  /// their file, every library mix's cover, and the tracks and covers of
  /// offline mixes (disliked tracks excluded).
  Set<String> _ownedPaths() {
    final owned = <String>{};
    for (final r in _liked) {
      if (r.state != 'none') owned.add(r.audioPath);
      owned.add(r.artPath);
    }
    for (final m in _likedMixes) {
      owned.add(m.artPath);
      if (!m.offline) continue;
      for (final b in m.beats) {
        if (isDisliked(b.key)) continue;
        owned.add(b.audioPath);
        owned.add(b.artPath);
      }
    }
    return owned;
  }

  bool _ownedElsewhere(String relPath) => _ownedPaths().contains(relPath);

  Future<void> _deleteIfUnowned(String relPath) async {
    if (_ownedElsewhere(relPath)) return;
    await _files.delete(relPath);
    await _markGone(relPath);
  }

  // a file that just landed: every record that points at it is downloaded
  Future<void> _markPresent(String relPath) async {
    for (final r in List.of(_liked)) {
      if (r.audioPath == relPath && !r.downloaded) {
        await _saveLiked(r.withState('done'));
      }
    }
    for (final m in List.of(_likedMixes)) {
      if (!m.beats.any((b) => b.audioPath == relPath && !b.downloaded)) {
        continue;
      }
      await _saveMix(m.withBeats([
        for (final b in m.beats)
          b.audioPath == relPath && !b.downloaded ? b.withState('done') : b
      ]));
    }
  }

  // a file that was deleted: records that said 'done' are not downloaded
  Future<void> _markGone(String relPath) async {
    for (final r in List.of(_liked)) {
      if (r.audioPath == relPath && r.downloaded) {
        await _saveLiked(r.withState('none'));
      }
    }
    for (final m in List.of(_likedMixes)) {
      if (!m.beats.any((b) => b.audioPath == relPath && b.downloaded)) continue;
      await _saveMix(m.withBeats([
        for (final b in m.beats)
          b.audioPath == relPath && b.downloaded ? b.withState('none') : b
      ]));
    }
  }

  /// Hides a song everywhere. A liked song is unliked, its files go unless
  /// something else still needs them.
  Future<void> dislike(Beat beat) async {
    await _addDislike(DislikedBeat(
      id: beat.id,
      sourceId: beat.sourceId,
      title: beat.title,
      artist: beat.artist,
      dislikedAt: DateTime.now(),
    ));
    if (isLiked(beat.key)) {
      await _store.remove(beat.key);
      _liked.removeWhere((b) => b.key == beat.key);
    }
    notifyListeners();

    await _deleteIfUnowned(_files.audioRelPath(beat));
    await _deleteIfUnowned(_files.artRelPath(beat));
    await _refreshBytes();
  }

  /// Shows a disliked song again. An offline mix that holds it downloads it.
  Future<void> restore(String key) async {
    if (!isDisliked(key)) return;

    await _dropDislike(key);
    notifyListeners();
    await _redownload(key);
    await _refreshBytes();
  }

  /// Restores every disliked song.
  Future<void> clearDislikes() async {
    final keys = [for (final d in _dislikes) d.key];
    if (keys.isEmpty) return;

    await _store.clearDislikes();
    _dislikes = [];
    _dislikedKeys.clear();
    notifyListeners();
    for (final key in keys) {
      await _redownload(key);
    }
    await _refreshBytes();
  }

  /// The [Beat] for a liked record. Keeps the remote urls so history and
  /// caches never persist a device path, the downloaded file comes in
  /// through [localAudioFor] at play time.
  Beat beatFor(LikedBeat record) {
    return Beat(
      id: record.id,
      sourceId: record.sourceId,
      title: record.title,
      artist: record.artist,
      thumbnailUrl: record.thumbnailUrl,
      // no stat here, this runs per row per build. A dead path just falls
      // back to the remote url in the image helper.
      localArtPath: record.downloaded ? '$_root/${record.artPath}' : null,
      duration: record.duration,
      color: gradientForKey(record.key),
      audioUrl: record.streamingUrl,
      mixTitle: record.mixTitle,
    );
  }

  /// The [BeatMix] for a liked mix record, ready for the beatmix dialog.
  /// Disliked tracks are left out, [trackCount] counts what is shown.
  BeatMix mixFor(LikedMix record) {
    final beats = [
      for (final b in record.beats)
        if (!isDisliked(b.key)) beatFor(b)
    ];
    return BeatMix(
      id: record.id,
      sourceId: record.sourceId,
      title: record.title,
      thumbnailUrl: record.thumbnailUrl,
      trackCount: beats.length,
      beats: beats,
    );
  }

  /// One queue over every playlist in the library, offline or not, deduped
  /// by key (a beat can sit in several mixes). A track is in when it is on
  /// disk or has a stream url, so a failed download still streams. Disliked
  /// tracks stay out, and Liked Songs too. Lives in memory only, shuffling
  /// is the player's job. Null when no playlist has a playable track.
  BeatMix? shuffleAllMix() {
    final seen = <String>{};
    final beats = [
      for (final mix in _likedMixes)
        for (final b in mix.beats)
          if ((b.downloaded || b.streamingUrl.startsWith('http')) &&
              !isDisliked(b.key) &&
              seen.add(b.key))
            beatFor(b)
    ];
    if (beats.isEmpty) return null;
    return BeatMix(
      id: 0,
      sourceId: shuffleAllSourceId,
      title: 'All playlists',
      thumbnailUrl: '',
      trackCount: beats.length,
      beats: beats,
    );
  }

  /// The mix cover on disk, null when it is not there (yet).
  String? mixArtFor(LikedMix record) {
    final file = File('$_root/${record.artPath}');
    return file.existsSync() ? file.path : null;
  }

  /// Whether the audio for [key] is on disk, through any like. Memory only,
  /// state 'done' is the truth here; play time re-verifies via localAudioFor.
  bool isDownloaded(String key) =>
      !isDisliked(key) &&
      (_liked.any((b) => b.key == key && b.downloaded) ||
          _likedMixes
              .any((m) => m.beats.any((b) => b.key == key && b.downloaded)));

  /// The file the player should use for [key], null when nothing liked
  /// has it downloaded or the file is gone.
  String? localAudioFor(String key) {
    if (isDisliked(key)) return null;

    String? check(LikedBeat record) {
      if (!record.downloaded) return null;
      final path = '$_root/${record.audioPath}';
      return File(path).existsSync() ? path : null;
    }

    for (final record in _liked) {
      if (record.key == key) {
        final path = check(record);
        if (path != null) return path;
      }
    }
    for (final mix in _likedMixes) {
      for (final record in mix.beats) {
        if (record.key == key) {
          final path = check(record);
          if (path != null) return path;
        }
      }
    }
    return null;
  }

  /// Settings: deletes every downloaded file. Likes and library mixes stay,
  /// their songs fall back to 'none' (streaming) and offline mixes switch
  /// off. Dislikes are kept, see [clearDislikes].
  Future<void> clearAll() async {
    for (final r in List.of(_liked)) {
      if (r.state != 'none') await _saveLiked(r.withState('none'));
    }
    for (final m in List.of(_likedMixes)) {
      await _saveMix(m
          .withOffline(false)
          .withBeats([for (final b in m.beats) b.withState('none')]));
    }
    notifyListeners();
    // empty keep set, sweeps both offline folders clean
    await _files.sweep(const {});
    await _refreshBytes();
  }

  /// Pull-to-refresh: re-check the files and retry what is not done yet.
  Future<void> refresh() async {
    await _refreshBytes();
    await _maintenance();
  }

  Future<void> _refreshBytes() async {
    _offlineBytes = await _files.usedBytes();
    notifyListeners();
  }

  // done records whose file vanished get re-downloaded, requested songs
  // (pending/failed) get another attempt, offline mixes fill their gaps,
  // files nothing needs get deleted
  Future<void> _maintenance() async {
    for (final record in List.of(_liked)) {
      if (record.downloaded && !await _files.exists(record.audioPath)) {
        await _saveLiked(record.withState('pending'));
      }
    }
    for (final mix in List.of(_likedMixes)) {
      var changed = false;
      final beats = <LikedBeat>[];
      for (final b in mix.beats) {
        if (b.downloaded && !await _files.exists(b.audioPath)) {
          changed = true;
          final wanted = mix.offline && !isDisliked(b.key);
          beats.add(b.withState(wanted ? 'pending' : 'none'));
        } else {
          beats.add(b);
        }
      }
      if (changed) await _saveMix(mix.withBeats(beats));
    }

    final removed = await _files.sweep(_ownedPaths());
    if (removed > 0) PrintLog('offline sweep removed $removed orphan files');
    notifyListeners();

    // bookmarks-only platforms never download, retrying would just spin
    if (!_supportsDownloads) return;

    final songKeys = [
      for (final r in _liked)
        if (r.state == 'pending' || r.state == 'failed') r.key
    ];
    for (final key in songKeys) {
      await _downloadLiked(key);
    }
    final mixKeys = [
      for (final m in _likedMixes)
        if (m.offline) m.key
    ];
    for (final key in mixKeys) {
      await _downloadMix(key);
    }
  }
}
