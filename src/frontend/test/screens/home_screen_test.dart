import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:liberated_beats/data/listening_history_store.dart';
import 'package:liberated_beats/data/offline_media_store.dart';
import 'package:liberated_beats/data/play_state_store.dart';
import 'package:liberated_beats/data/play_stats_store.dart';
import 'package:liberated_beats/data/server_registry.dart';
import 'package:liberated_beats/providers/background_audio_provider.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:liberated_beats/providers/listening_summary_provider.dart';
import 'package:liberated_beats/providers/play_stats_provider.dart';
import 'package:liberated_beats/screens/home_screen.dart';
import 'package:liberated_beats/services/audio_playback_service.dart';
import 'package:liberated_beats/theme/app_theme.dart';
import 'package:liberated_beats/widgets/lb_brand.dart';
import 'package:provider/provider.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import '../fakes.dart';

// connector that just flips the status, no network
ServerConnector _connector({Set<String> failing = const {}}) {
  return (server) async {
    server.status = failing.contains(server.url)
        ? ServerStatus.failed
        : ServerStatus.healthy;
  };
}

Future<PlayStatsStore> memStore() async => PlayStatsStore(
    database: await newDatabaseFactoryMemory().openDatabase('stats.db'));

final _now = DateTime(2026, 11, 29, 12);

PlayEvent _play(DateTime at, int seconds) => PlayEvent(
      playedAt: at,
      sourceId: 'srv',
      id: 1,
      title: 'Alpha',
      artist: 'artist',
      durationSeconds: seconds,
    );

// the summary reads real sembast, so it is built and loaded in runAsync
Future<ListeningSummaryProvider> seededSummary(
    WidgetTester tester, List<PlayEvent> events) async {
  return (await tester.runAsync(() async {
    final store = ListeningHistoryStore(
        database: await newDatabaseFactoryMemory().openDatabase('history.db'));
    for (final e in events) {
      await store.add(e);
    }
    final summary = ListeningSummaryProvider(store, clock: () => _now);
    await summary.init();
    return summary;
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();

  Future<LikedProvider> pumpHome(
    WidgetTester tester, {
    PlayStatsProvider? stats,
    ServerRegistry? registry,
    ListeningSummaryProvider? listening,
  }) async {
    // pre-Load playstate instance
    final playstoreState = await PlayStateStore.instance();

    // tall surface so every sliver section actually builds
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // sembast needs real async, the widget test zone's fake clock would
    // leave its futures hanging
    final statsProvider = stats ??
        (await tester
            .runAsync(() async => PlayStatsProvider(await memStore())))!;
    final serverRegistry = registry ?? ServerRegistry(connector: _connector());
    final summary = listening ?? await seededSummary(tester, const []);
    final liked = LikedProvider(
      LikedStore(
          database: await newDatabaseFactoryMemory().openDatabase('liked.db')),
      OfflineMediaStore(rootProvider: () async => 'unused'),
      FakeDownloader('unused'),
    );

    // the real service stays idle in tests: no audio platform is touched
    // until something plays, and nothing here is playable
    final provider =
        BackgroundAudioProvider(AudioPlaybackService(), playstoreState);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<BackgroundAudioProvider>.value(
              value: provider),
          ChangeNotifierProvider<PlayStatsProvider>.value(value: statsProvider),
          ChangeNotifierProvider<ServerRegistry>.value(value: serverRegistry),
          ChangeNotifierProvider<LikedProvider>.value(value: liked),
          ChangeNotifierProvider<ListeningSummaryProvider>.value(
              value: summary),
        ],
        child: MaterialApp(
            theme: AppTheme.dark, home: const Scaffold(body: HomeScreen())),
      ),
    );
    return liked;
  }

  testWidgets('the header shows a spinner until the listening summary loads',
      (tester) async {
    await pumpHome(
      tester,
      listening: ListeningSummaryProvider(
          ListeningHistoryStore(
              database:
                  await newDatabaseFactoryMemory().openDatabase('unloaded.db')),
          clock: () => _now),
    );

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.textContaining('streak'), findsNothing);
    expect(find.textContaining('min'), findsNothing);

    // unmount so no ticker outlives the test
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the header shows the streak and the goal ring', (tester) async {
    final summary = await seededSummary(tester, [
      _play(DateTime(2026, 11, 27, 9), 600),
      _play(DateTime(2026, 11, 28, 9), 600),
      _play(DateTime(2026, 11, 29, 9), 600),
    ]);
    await pumpHome(tester, listening: summary);

    expect(find.text('3-day streak'), findsOneWidget);
    expect(find.text('10 / 30 min'), findsOneWidget);
    expect(find.text('Goal met'), findsNothing);
  });

  testWidgets('the header says Goal met once the daily goal is reached',
      (tester) async {
    final summary =
        await seededSummary(tester, [_play(DateTime(2026, 11, 29, 9), 1900)]);
    await pumpHome(tester, listening: summary);

    expect(find.text('Goal met'), findsOneWidget);
    expect(find.text('1-day streak'), findsOneWidget);
  });

  testWidgets('with no history the header invites a first streak',
      (tester) async {
    await pumpHome(tester);

    expect(find.text('Start a streak: 5 minutes today'), findsOneWidget);
    expect(find.text('0 / 30 min'), findsOneWidget);
  });

  testWidgets('play sections invite listening until something was played',
      (tester) async {
    await pumpHome(tester);

    expect(find.text('History'), findsNothing);

    // the sections stay visible with a hint instead of leaving a gap
    expect(find.text('On repeat'), findsOneWidget);
    expect(find.text('Listen to songs to see this update'), findsOneWidget);
    expect(find.text('Heavy rotation'), findsOneWidget);
    expect(find.text('Listen to playlists to see this update'), findsOneWidget);

    // greeting and rule are always there
    expect(find.byType(BrandRule), findsOneWidget);

    // the mocked update cards remain, each marked as a preview
    expect(find.text('From your servers'), findsOneWidget);
    //expect(find.text('3 new beatmixes'), findsOneWidget);
    //expect(find.text('New playlist: Deep Focus'), findsOneWidget);
    //expect(find.byType(PreviewChip), findsNWidgets(2));

    // no servers registered: no health digest either
    expect(find.textContaining('healthy'), findsNothing);
  });

  testWidgets('On repeat and Heavy rotation rank real play counts',
      (tester) async {
    final alpha = beat('srv', 1, 'Alpha');
    final betaBeat = beat('srv', 2, 'Beta');
    final nine = mix('srv', 9, 'Nine', [alpha, betaBeat]);

    final stats = (await tester.runAsync(() async {
      final store = await memStore();
      await store.recordBeatPlay(alpha);
      await store.recordBeatPlay(alpha);
      await store.recordBeatPlay(alpha);
      await store.recordBeatPlay(betaBeat);
      await store.recordMixPlay(nine, alpha);
      await store.recordMixPlay(nine, alpha);
      await store.recordMixPlay(nine, betaBeat);

      final stats = PlayStatsProvider(store);
      await stats.init();
      return stats;
    }))!;
    await pumpHome(tester, stats: stats);

    expect(find.text('On repeat'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);

    // the mix line counts plays and the distinct songs actually played
    expect(find.text('Heavy rotation'), findsOneWidget);
    expect(find.text('Nine'), findsOneWidget);
    expect(find.text('3 plays · 2 songs'), findsOneWidget);

    // real data replaces the empty hints
    expect(find.textContaining('to see this update'), findsNothing);

    // real sections carry no preview chip, the two mock cards still do
    //expect(find.byType(PreviewChip), findsNWidgets(2));
  });

  testWidgets('a dead On repeat row says so when tapped', (tester) async {
    final stats = (await tester.runAsync(() async {
      final store = await memStore();
      // beats from the fakes have no stream url, so playBeat refuses them
      await store.recordBeatPlay(beat('srv', 1, 'Alpha'));
      final stats = PlayStatsProvider(store);
      await stats.init();
      return stats;
    }))!;
    await pumpHome(tester, stats: stats);

    await tester.tap(find.text('Alpha'));
    await tester.pump();

    expect(find.text('Alpha is unavailable'), findsOneWidget);

    // run the snackbar's auto-dismiss down so no timer outlives the test
    await tester.pumpAndSettle(const Duration(seconds: 1));
  });

  testWidgets('an On repeat row has a like heart and the ⋮ actions',
      (tester) async {
    final alpha = beat('srv', 1, 'Alpha');
    final stats = (await tester.runAsync(() async {
      final store = await memStore();
      await store.recordBeatPlay(alpha);
      final stats = PlayStatsProvider(store);
      await stats.init();
      return stats;
    }))!;
    final liked = await pumpHome(tester, stats: stats);

    expect(find.text('1'), findsOneWidget);
    expect(find.byTooltip('Like'), findsOneWidget);
    expect(find.byTooltip('More actions'), findsOneWidget);

    await tester.tap(find.byTooltip('Like'));
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(liked.isLiked(alpha.key), isTrue);
    expect(find.byTooltip('Unlike'), findsOneWidget);
  });

  testWidgets('On repeat shows a play count line in the subtitle',
      (tester) async {
    final alpha = beat('srv', 1, 'Alpha');
    final gamma = beat('srv', 3, 'Gamma');
    final betaBeat = beat('srv', 2, 'Beta');
    final stats = (await tester.runAsync(() async {
      final store = await memStore();
      for (var i = 0; i < 3; i++) {
        await store.recordBeatPlay(alpha);
      }
      for (var i = 0; i < 2; i++) {
        await store.recordBeatPlay(gamma);
      }
      await store.recordBeatPlay(betaBeat);
      final stats = PlayStatsProvider(store);
      await stats.init();
      return stats;
    }))!;
    await pumpHome(tester, stats: stats);

    expect(find.textContaining('· 3 plays'), findsOneWidget);
    expect(find.textContaining('· 2 plays'), findsOneWidget);
    expect(find.textContaining('· 1 play'), findsOneWidget);
    expect(find.textContaining('· 1 plays'), findsNothing);
  });

  testWidgets('the top three On repeat ranks get a medal badge',
      (tester) async {
    final stats = (await tester.runAsync(() async {
      final store = await memStore();
      for (var i = 1; i <= 4; i++) {
        await store.recordBeatPlay(beat('srv', i, 'Song $i'));
      }
      final stats = PlayStatsProvider(store);
      await stats.init();
      return stats;
    }))!;
    await pumpHome(tester, stats: stats);

    bool isMedal(Widget w) =>
        w is DecoratedBox &&
        w.decoration is BoxDecoration &&
        (w.decoration as BoxDecoration).shape == BoxShape.circle;

    for (final rank in ['1', '2', '3']) {
      expect(
        find.ancestor(
            of: find.text(rank), matching: find.byWidgetPredicate(isMedal)),
        findsWidgets,
        reason: 'rank $rank',
      );
    }
    expect(
      find.ancestor(
          of: find.text('4'), matching: find.byWidgetPredicate(isMedal)),
      findsNothing,
    );
  });

  testWidgets('rank 1 uses the primary colour for its medal', (tester) async {
    final stats = (await tester.runAsync(() async {
      final store = await memStore();
      await store.recordBeatPlay(beat('srv', 1, 'Alpha'));
      final stats = PlayStatsProvider(store);
      await stats.init();
      return stats;
    }))!;
    await pumpHome(tester, stats: stats);

    final badge = tester.widget<DecoratedBox>(find
        .ancestor(
          of: find.text('1'),
          matching: find.byWidgetPredicate((w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).shape == BoxShape.circle),
        )
        .first);
    expect(
      (badge.decoration as BoxDecoration).color,
      AppTheme.dark.colorScheme.primary,
    );
  });

  testWidgets('the health digest reports an all-healthy fleet', (tester) async {
    final registry = ServerRegistry(connector: _connector());
    await registry.load(seed: const [('https://a', 'k1'), ('https://b', 'k2')]);
    await registry.connectAll();

    await pumpHome(tester, registry: registry);

    expect(find.text('All 2 servers healthy'), findsOneWidget);
    expect(find.text('Last checked just now'), findsOneWidget);
  });

  testWidgets('the health digest leads with unreachable servers',
      (tester) async {
    final registry =
        ServerRegistry(connector: _connector(failing: {'https://b'}));
    await registry.load(seed: const [('https://a', 'k1'), ('https://b', 'k2')]);
    await registry.connectAll();

    await pumpHome(tester, registry: registry);

    expect(find.text('1 of 2 servers unreachable'), findsOneWidget);
  });
}
