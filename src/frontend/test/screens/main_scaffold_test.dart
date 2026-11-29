import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/beat_repository.dart';
import 'package:liberated_beats/data/beatmix_repository.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:liberated_beats/data/listening_history_store.dart';
import 'package:liberated_beats/data/offline_media_store.dart';
import 'package:liberated_beats/data/play_state_store.dart';
import 'package:liberated_beats/data/play_stats_store.dart';
import 'package:liberated_beats/data/server_registry.dart';
import 'package:liberated_beats/providers/background_audio_provider.dart';
import 'package:liberated_beats/providers/catalog_provider.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:liberated_beats/providers/listening_summary_provider.dart';
import 'package:liberated_beats/providers/open_beatmix_provider.dart';
import 'package:liberated_beats/providers/play_stats_provider.dart';
import 'package:liberated_beats/screens/disliked_screen.dart';
import 'package:liberated_beats/screens/main_scaffold.dart';
import 'package:liberated_beats/services/audio_playback_service.dart';
import 'package:liberated_beats/providers/theme_provider.dart';
import 'package:liberated_beats/theme/app_theme.dart';
import 'package:liberated_beats/widgets/beatmix_view.dart';
import 'package:liberated_beats/widgets/mini_player.dart';
import 'package:provider/provider.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import '../fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const source = 'https://a.example.com';

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  // liked library with one playlist, the store writes need real async
  Future<LikedProvider> likedWithMix(WidgetTester tester) async {
    final liked = LikedProvider(
      LikedStore(
          database: await newDatabaseFactoryMemory().openDatabase('liked.db')),
      OfflineMediaStore(rootProvider: () async => 'unused'),
      FakeDownloader('unused'),
    );
    await tester.runAsync(() async {
      await liked.init();
      await liked.toggleLikeMix(mix(source, 1, 'Chill Mix', [
        beat(source, 1, 'Track A'),
        beat(source, 2, 'Track B'),
      ]));
    });
    return liked;
  }

  Future<void> pumpShell(WidgetTester tester, LikedProvider liked) async {
    // tall surface so the home tab lays out like it does on a phone
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final playstoreState = await PlayStateStore.instance();
    final stats = (await tester.runAsync(() async => PlayStatsProvider(
        PlayStatsStore(
            database:
                await newDatabaseFactoryMemory().openDatabase('stats.db')))))!;
    final registry =
        ServerRegistry(connector: (s) async => s.status = ServerStatus.healthy);
    final listening = (await tester.runAsync(() async {
      final summary = ListeningSummaryProvider(ListeningHistoryStore(
          database:
              await newDatabaseFactoryMemory().openDatabase('history.db')));
      await summary.init();
      return summary;
    }))!;
    // the real service stays idle in tests, see home_screen_test
    final player =
        BackgroundAudioProvider(AudioPlaybackService(), playstoreState);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<BackgroundAudioProvider>.value(value: player),
          ChangeNotifierProvider<PlayStatsProvider>.value(value: stats),
          ChangeNotifierProvider<ServerRegistry>.value(value: registry),
          ChangeNotifierProvider<LikedProvider>.value(value: liked),
          ChangeNotifierProvider<ListeningSummaryProvider>.value(
              value: listening),
          ChangeNotifierProvider<LibreProvider>(
            create: (_) => LibreProvider(registry, BeatMixRepository(registry),
                BeatRepository(registry)),
          ),
          ChangeNotifierProvider(create: (_) => OpenBeatMixProvider()),
          ChangeNotifierProvider<ThemeController>(
              create: (_) => ThemeController()),
        ],
        child: MaterialApp(theme: AppTheme.dark, home: const MainScaffold()),
      ),
    );
    await tester.pump();
  }

  testWidgets(
      'a playlist opened from the library keeps the mini player and '
      'bottom navigation docked', (tester) async {
    final liked = await likedWithMix(tester);
    await pumpShell(tester, liked);

    await tester.tap(find.text('Library'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Chill Mix'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(BeatMixView), findsOneWidget);
    expect(find.text('Your Library'), findsNothing);
    expect(find.byType(MiniPlayer), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(BeatMixView), findsNothing);
    expect(find.text('Your Library'), findsOneWidget);
    expect(find.byType(MiniPlayer), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets('system back closes the playlist before leaving the tab',
      (tester) async {
    final liked = await likedWithMix(tester);
    await pumpShell(tester, liked);

    await tester.tap(find.text('Library'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Chill Mix'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(BeatMixView), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(BeatMixView), findsNothing);
    expect(find.text('Your Library'), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets(
      'system back closes one layer at a time when settings is on the '
      'disliked page under an open playlist', (tester) async {
    final liked = await likedWithMix(tester);
    await pumpShell(tester, liked);

    await tester.tap(find.text('Settings'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Disliked songs'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(DislikedScreen), findsOneWidget);

    await tester.tap(find.text('Library'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Chill Mix'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(BeatMixView), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(BeatMixView), findsNothing);
    expect(find.text('Your Library'), findsOneWidget);
    expect(find.byType(DislikedScreen, skipOffstage: false), findsOneWidget);
    expect(find.byType(DislikedScreen), findsNothing);

    await tester.tap(find.text('Settings'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(DislikedScreen), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(DislikedScreen), findsNothing);
    expect(find.text('Appearance'), findsOneWidget);
  });
}
