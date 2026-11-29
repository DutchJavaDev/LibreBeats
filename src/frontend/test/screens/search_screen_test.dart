import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/beat_repository.dart';
import 'package:liberated_beats/data/beatmix_repository.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:liberated_beats/data/offline_media_store.dart';
import 'package:liberated_beats/data/play_state_store.dart';
import 'package:liberated_beats/data/server_registry.dart';
import 'package:liberated_beats/providers/background_audio_provider.dart';
import 'package:liberated_beats/providers/catalog_provider.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:liberated_beats/providers/open_beatmix_provider.dart';
import 'package:liberated_beats/screens/search_screen.dart';
import 'package:liberated_beats/services/audio_playback_service.dart';
import 'package:liberated_beats/theme/app_theme.dart';
import 'package:liberated_beats/widgets/browse_mix_card.dart';
import 'package:liberated_beats/widgets/search_result_tile.dart';
import 'package:provider/provider.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import '../fakes.dart';

void main() {
  setUp(() async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  testWidgets('cache mode toggle switches disk/memory', (tester) async {
    final registry =
        ServerRegistry(connector: (s) async => s.status = ServerStatus.healthy);
    await registry.load();
    final provider = LibreProvider(
        registry, BeatMixRepository(registry), BeatRepository(registry));

    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: provider,
      child: MaterialApp(
          theme: AppTheme.dark, home: const Scaffold(body: SearchScreen())),
    ));

    expect(find.text('Cache: disk'), findsOneWidget);

    await tester.tap(find.text('Cache: disk'));
    await tester.pumpAndSettle();

    expect(provider.persistentCache, isFalse);
    expect(find.text('Cache: memory'), findsOneWidget);

    // the choice itself is persisted too
    final prefs = SharedPreferencesAsync();
    expect(await prefs.getBool('librebeats_cache_persistent'), isFalse);
  });

  testWidgets('update banner shows after an auto refresh, X dismisses it',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final registry =
        ServerRegistry(connector: (s) async => s.status = ServerStatus.healthy);
    await registry.load(seed: const [('https://a.example.com', 'k1')]);

    final repo = FakeBeatMixRepository(registry);
    repo.responses['https://a.example.com'] = [mix('https://a.example.com', 1)];

    final provider = LibreProvider(
      registry,
      repo,
      BeatRepository(registry),
      cacheTtl: const Duration(milliseconds: 30),
      dripInterval: const Duration(milliseconds: 1),
      watchInterval: const Duration(milliseconds: 10),
    );

    // pump while the catalog is still empty, then drive the watcher with
    // real time. the query keeps the grid empty afterwards, rendering the
    // beatmix tiles here would need the whole audio stack.
    final liked = LikedProvider(
      LikedStore(
          database: await newDatabaseFactoryMemory().openDatabase('liked.db')),
      OfflineMediaStore(rootProvider: () async => 'unused'),
      FakeDownloader('unused'),
    );
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<LibreProvider>.value(value: provider),
        ChangeNotifierProvider<LikedProvider>.value(value: liked),
        ChangeNotifierProvider(create: (_) => OpenBeatMixProvider()),
      ],
      child: MaterialApp(
          theme: AppTheme.dark, home: const Scaffold(body: SearchScreen())),
    ));

    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      await provider.ensureCatalog();
      provider.setSearchVisible(true);
      await Future.delayed(const Duration(milliseconds: 80));
      provider.setSearchVisible(false);
    });
    expect(provider.updateNotice, isTrue);
    await tester.pumpAndSettle();

    expect(find.text('Playlists were updated'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(find.text('Playlists were updated'), findsNothing);
  });

  testWidgets('browse grid shows playlist cards with a counted header',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final registry =
        ServerRegistry(connector: (s) async => s.status = ServerStatus.healthy);
    await registry.load(seed: const [('https://a.example.com', 'k1')]);

    final repo = FakeBeatMixRepository(registry);
    repo.responses['https://a.example.com'] = [
      mix('https://a.example.com', 1, 'Chill'),
      mix('https://a.example.com', 2, 'Focus'),
    ];
    final provider = LibreProvider(
      registry,
      repo,
      BeatRepository(registry),
      dripInterval: const Duration(milliseconds: 1),
    );
    final liked = LikedProvider(
      LikedStore(
          database: await newDatabaseFactoryMemory().openDatabase('liked.db')),
      OfflineMediaStore(rootProvider: () async => 'unused'),
      FakeDownloader('unused'),
    );

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<LibreProvider>.value(value: provider),
        ChangeNotifierProvider<LikedProvider>.value(value: liked),
        ChangeNotifierProvider(create: (_) => OpenBeatMixProvider()),
      ],
      child: MaterialApp(
          theme: AppTheme.dark, home: const Scaffold(body: SearchScreen())),
    ));

    // drip timers are real, run the load outside the fake async zone
    await tester.runAsync(() => provider.ensureCatalog());
    await tester.pumpAndSettle();

    // header title and its count are separate texts now
    expect(find.text('Browse playlists'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.byType(BrowseMixCard), findsNWidgets(2));
    expect(find.text('Chill'), findsOneWidget);
    expect(find.text('Focus'), findsOneWidget);
  });

  testWidgets('typing shows results after the debounce, without submit',
      (tester) async {
    final provider = await _pumpSearchScreen(tester);

    await tester.enterText(find.byType(TextField), 'night');
    await tester.pump();
    expect(find.byType(SearchTile), findsNothing);

    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(provider.beatMixes, isNotEmpty);
    expect(find.text('Songs'), findsOneWidget);
    expect(find.byType(SearchTile), findsOneWidget);
  });

  testWidgets('a catalog notify keeps results on screen, no spinner',
      (tester) async {
    final provider = await _pumpSearchScreen(tester);

    await tester.enterText(find.byType(TextField), 'night');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byType(SearchTile), findsOneWidget);

    // starting a refresh notifies listeners synchronously, the rest of it
    // needs real async
    final refresh = tester.runAsync(() => provider.ensureCatalog(force: true));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(SearchTile), findsOneWidget);

    await refresh;
    await tester.pumpAndSettle();
    expect(find.byType(SearchTile), findsOneWidget);
  });

  testWidgets('a song result has the like heart and the ⋮ actions',
      (tester) async {
    await _pumpSearchScreen(tester);

    await tester.enterText(find.byType(TextField), 'night');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Like'), findsOneWidget);
    expect(find.byTooltip('More actions'), findsOneWidget);
  });

  testWidgets('a song result shows its duration after the playlist line',
      (tester) async {
    await _pumpSearchScreen(tester);

    await tester.enterText(find.byType(TextField), 'night');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.text('in Chill · 0:01'), findsOneWidget);
    expect(find.byTooltip('Like'), findsOneWidget);
    expect(find.byTooltip('More actions'), findsOneWidget);
  });

  testWidgets('a playlist result has no song actions', (tester) async {
    await _pumpSearchScreen(tester);

    await tester.enterText(find.byType(TextField), 'chill');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.byType(SearchTile), findsOneWidget);
    expect(find.byTooltip('Like'), findsNothing);
    expect(find.byTooltip('More actions'), findsNothing);
  });

  testWidgets('a playlist change during a live search keeps results on screen',
      (tester) async {
    final setup = await _pumpLiveSearchScreen(tester);
    final provider = setup.provider;
    final repo = setup.repo;
    repo.searchResults.add(mix('https://a.example.com', 7, 'Ghost Mix'));

    await tester.enterText(find.byType(TextField), 'ghost');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byType(SearchTile), findsOneWidget);

    // a new playlist arrives, the refresh swaps the list and the live search
    // runs again, held open by the gate
    repo.responses['https://a.example.com'] = [
      mix('https://a.example.com', 1, 'Chill', [
        beat('https://a.example.com', 1, 'Night Drive'),
      ]),
      mix('https://a.example.com', 2, 'Late'),
    ];
    repo.searchGate = Completer<void>();
    await tester.runAsync(() => provider.ensureCatalog(force: true));
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byType(SearchTile), findsOneWidget);

    repo.searchGate!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(SearchTile), findsOneWidget);
  });

  testWidgets('a first search with no results yet shows the full spinner',
      (tester) async {
    final setup = await _pumpLiveSearchScreen(tester);
    final repo = setup.repo;
    repo.searchGate = Completer<void>();

    await tester.enterText(find.byType(TextField), 'ghost');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    // the live search finishes with nothing, the empty state takes over
    repo.searchGate!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining("Nothing matched 'ghost'"), findsOneWidget);
  });
}

// Like _pumpSearchScreen, but the live search goes to fakes, so a query the
// cache cannot answer never reaches the network.
Future<({LibreProvider provider, FakeBeatMixRepository repo})>
    _pumpLiveSearchScreen(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final registry =
      ServerRegistry(connector: (s) async => s.status = ServerStatus.healthy);
  await registry.load(seed: const [('https://a.example.com', 'k1')]);

  final repo = FakeBeatMixRepository(registry);
  repo.responses['https://a.example.com'] = [
    mix('https://a.example.com', 1, 'Chill', [
      beat('https://a.example.com', 1, 'Night Drive'),
    ]),
  ];
  final provider = LibreProvider(
    registry,
    repo,
    FakeBeatRepository(registry),
    dripInterval: const Duration(milliseconds: 1),
  );
  final liked = LikedProvider(
    LikedStore(
        database: await newDatabaseFactoryMemory().openDatabase('liked.db')),
    OfflineMediaStore(rootProvider: () async => 'unused'),
    FakeDownloader('unused'),
  );

  final playstoreState = (await tester.runAsync(PlayStateStore.instance))!;
  final player =
      BackgroundAudioProvider(AudioPlaybackService(), playstoreState);

  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<LibreProvider>.value(value: provider),
      ChangeNotifierProvider<LikedProvider>.value(value: liked),
      ChangeNotifierProvider<BackgroundAudioProvider>.value(value: player),
    ],
    child: MaterialApp(
        theme: AppTheme.dark, home: const Scaffold(body: SearchScreen())),
  ));

  await tester.runAsync(() => provider.ensureCatalog());
  await tester.pumpAndSettle();
  return (provider: provider, repo: repo);
}

// Pumps the search screen with one server holding a playlist that contains
// the song 'Night Drive', and loads the catalog.
Future<LibreProvider> _pumpSearchScreen(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final registry =
      ServerRegistry(connector: (s) async => s.status = ServerStatus.healthy);
  await registry.load(seed: const [('https://a.example.com', 'k1')]);

  final repo = FakeBeatMixRepository(registry);
  repo.responses['https://a.example.com'] = [
    mix('https://a.example.com', 1, 'Chill', [
      beat('https://a.example.com', 1, 'Night Drive'),
    ]),
  ];
  final provider = LibreProvider(
    registry,
    repo,
    BeatRepository(registry),
    dripInterval: const Duration(milliseconds: 1),
  );
  final liked = LikedProvider(
    LikedStore(
        database: await newDatabaseFactoryMemory().openDatabase('liked.db')),
    OfflineMediaStore(rootProvider: () async => 'unused'),
    FakeDownloader('unused'),
  );

  // the real service stays idle here, nothing is played
  final playstoreState = (await tester.runAsync(PlayStateStore.instance))!;
  final player =
      BackgroundAudioProvider(AudioPlaybackService(), playstoreState);

  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<LibreProvider>.value(value: provider),
      ChangeNotifierProvider<LikedProvider>.value(value: liked),
      ChangeNotifierProvider<BackgroundAudioProvider>.value(value: player),
    ],
    child: MaterialApp(
        theme: AppTheme.dark, home: const Scaffold(body: SearchScreen())),
  ));

  await tester.runAsync(() => provider.ensureCatalog());
  await tester.pumpAndSettle();
  return provider;
}
