import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:liberated_beats/data/beat_repository.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:liberated_beats/data/listening_history_store.dart';
import 'package:liberated_beats/data/offline_media_store.dart';
import 'package:liberated_beats/data/play_stats_store.dart';
import 'package:liberated_beats/data/server_registry.dart';
import 'package:liberated_beats/providers/background_audio_provider.dart';
import 'package:liberated_beats/providers/app_startup_provider.dart';
import 'package:liberated_beats/config/helpers.dart';
import 'package:shared_preferences/util/legacy_to_async_migration_util.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:liberated_beats/providers/listening_summary_provider.dart';
import 'package:liberated_beats/providers/open_beatmix_provider.dart';
import 'package:liberated_beats/providers/play_stats_provider.dart';
import 'package:liberated_beats/providers/theme_provider.dart';
import 'package:liberated_beats/services/audio_playback_service.dart';
import 'package:liberated_beats/services/beat_download_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/beatmix_repository.dart';
import 'providers/catalog_provider.dart';

void main() {
  final startupClock = Stopwatch()..start();
  if (kDebugMode) {
    CachedNetworkImage.logLevel = CacheManagerLogLevel.debug;
  } else {
    // Log to file?
    CachedNetworkImage.logLevel = CacheManagerLogLevel.none;
  }

  WidgetsFlutterBinding.ensureInitialized();

  // fonts are bundled in assets/google_fonts, no runtime download
  GoogleFonts.config.allowRuntimeFetching = false;

  unawaited(
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]));

  final themeController = ThemeController();
  final serverRegistry = ServerRegistry();
  final audioPlaybackService = AudioPlaybackService(deferLaunchState: true);

  final beatMixRepository = BeatMixRepository(serverRegistry);
  final beatRepository = BeatRepository(serverRegistry);

  final likedProvider = LikedProvider(
      LikedStore(), OfflineMediaStore(), BackgroundMediaDownloader());

  // downloaded liked beats play from disk wherever they get tapped, the
  // liked screen, home history, search. Resolved per play, so un-liking
  // just makes the beat stream again.
  audioPlaybackService.localSourceResolver =
      (beat) => likedProvider.localAudioFor(beat.key);

  // The compact saved track appears on launch. Queue loading waits for resume
  // or the queue sheet, and needs the download keys and server connections.
  audioPlaybackService.downloadedKeys = () async {
    await likedProvider.ready;
    return likedProvider.downloadedKeys();
  };

  // play counts for the home screen's On repeat / Heavy rotation, counted
  // by the service (30s or half the track) and persisted on device
  final listeningHistory = ListeningHistoryStore();
  final playStatsProvider =
      PlayStatsProvider(PlayStatsStore(), history: listeningHistory);
  audioPlaybackService.setPlayCountedCallback(playStatsProvider.recordPlay);

  // streak and daily goal on the home header, refreshed after every counted play
  final listeningSummary = ListeningSummaryProvider(listeningHistory);
  playStatsProvider.addListener(() => listeningSummary.refresh());

  // the service reads the saved play state in the background, the provider
  // picks it up whenever it lands
  final backgroundPlayer = BackgroundAudioProvider(audioPlaybackService);
  final appStartup = AppStartupProvider();

  WidgetsBinding.instance.addPostFrameCallback(
      (_) => _logStartupTiming(startupClock, 'first frame'));
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AppStartupProvider>.value(value: appStartup),
        ChangeNotifierProvider<ThemeController>.value(value: themeController),
        ChangeNotifierProvider<ServerRegistry>.value(value: serverRegistry),
        Provider<BeatMixRepository>.value(value: beatMixRepository),
        Provider<BeatRepository>.value(value: beatRepository),
        Provider<AudioPlaybackService>.value(value: audioPlaybackService),
        ChangeNotifierProvider<BackgroundAudioProvider>.value(
            value: backgroundPlayer),
        ChangeNotifierProvider(
            create: (_) => LibreProvider(
                serverRegistry, beatMixRepository, beatRepository)),
        ChangeNotifierProvider<LikedProvider>.value(value: likedProvider),
        ChangeNotifierProvider<PlayStatsProvider>.value(
            value: playStatsProvider),
        ChangeNotifierProvider<ListeningSummaryProvider>.value(
            value: listeningSummary),
        ChangeNotifierProvider(create: (_) => OpenBeatMixProvider()),
      ],
      child: const LiberatedBeatsApp(),
    ),
  );

  unawaited(_finishStartup(
    appStartup: appStartup,
    startupClock: startupClock,
    themeController: themeController,
    serverRegistry: serverRegistry,
    audioPlaybackService: audioPlaybackService,
    likedProvider: likedProvider,
    playStatsProvider: playStatsProvider,
    listeningSummary: listeningSummary,
  ));
}

Future<void> _finishStartup({
  required AppStartupProvider appStartup,
  required Stopwatch startupClock,
  required ThemeController themeController,
  required ServerRegistry serverRegistry,
  required AudioPlaybackService audioPlaybackService,
  required LikedProvider likedProvider,
  required PlayStatsProvider playStatsProvider,
  required ListeningSummaryProvider listeningSummary,
}) async {
  // Bind the platform handler while preferences migrate and local settings
  // load. The first frame does not wait for this future.
  final audioReady = setupAudioService(audioPlaybackService);
  audioPlaybackService.audioServiceReady = audioReady;
  unawaited(audioReady.then<void>(
    (_) => _logStartupTiming(startupClock, 'audio service ready'),
    onError: (Object e, StackTrace st) {
      PrintLog('Audio service initialization failed: $e\n$st');
    },
  ));
  try {
    // Keep the SharedPreferences migration before all async preference reads,
    // but do it after the first frame so it cannot delay app rendering.
    const options = SharedPreferencesOptions();
    final legacyPrefs = await SharedPreferences.getInstance();
    await migrateLegacySharedPreferencesToSharedPreferencesAsyncIfNecessary(
      legacySharedPreferencesInstance: legacyPrefs,
      sharedPreferencesAsyncOptions: options,
      migrationCompletedKey: 'migrationCompleted',
    );
    _logStartupTiming(startupClock, 'preferences migrated');

    unawaited(audioPlaybackService.startLaunchState().catchError(
        (Object e, StackTrace st) =>
            PrintLog('Playback state restore failed: $e\n$st')));

    await Future.wait([
      themeController.load(SharedPreferencesAsync()),
      serverRegistry.load(seed: _seedServersFromEnvironment()),
    ]);
    _logStartupTiming(startupClock, 'local settings loaded');

    final serversConnecting = serverRegistry.connectAll();
    audioPlaybackService.streamingReady =
        serversConnecting.then((_) => serverRegistry.healthy.isNotEmpty);

    // These stores hydrate independently and are not needed to paint the app
    // shell. Playback restoration begins only after the preference migration.
    unawaited(likedProvider.init());
    unawaited(playStatsProvider.init());
    unawaited(listeningSummary.init());

    appStartup.markReady();
    _logStartupTiming(startupClock, 'app shell ready');
  } catch (e, st) {
    PrintLog('Startup initialization failed: $e\n$st');
    appStartup.markReady();
  }
}

void _logStartupTiming(Stopwatch clock, String stage) {
  if (kDebugMode) {
    PrintLog('Startup $stage: ${clock.elapsedMilliseconds} ms');
  }
}

List<(String, String)> _seedServersFromEnvironment() {
  const urls = String.fromEnvironment('LIBREBEATS_SEED_URLS');
  const keys = String.fromEnvironment('LIBREBEATS_SEED_KEYS');
  return ServerRegistry.parseSeedList(urls, keys);
}

Future<void> setupAudioService(BaseAudioHandler audioPlayback) async {
  await AudioService.init(
      builder: () => audioPlayback,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.librebeats.audio',
        androidNotificationChannelName: 'LibreBeats playback',
        androidNotificationOngoing: true,
        preloadArtwork: true,
      ));
}
