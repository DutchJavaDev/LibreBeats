import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:liberated_beats/data/offline_media_store.dart';
import 'package:liberated_beats/data/play_state_store.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/providers/background_audio_provider.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:liberated_beats/services/audio_playback_service.dart';
import 'package:liberated_beats/theme/app_theme.dart';
import 'package:liberated_beats/widgets/full_player.dart';
import 'package:provider/provider.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import '../fakes.dart';

class _SilentPlayback extends AudioPlaybackService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();

  final beat = Beat(
    id: 1,
    sourceId: 'https://a.example.com',
    title: 'Test Song',
    artist: 'Test Artist',
    thumbnailUrl: 'not-a-url',
    duration: const Duration(seconds: 218),
    color: sampleTracks.first.color,
    audioUrl: 'https://a.example.com/audio/1.opus',
  );

  Future<LikedProvider> makeLikedProvider(Directory temp) async {
    final provider = LikedProvider(
      LikedStore(
          database: await newDatabaseFactoryMemory().openDatabase('liked.db')),
      OfflineMediaStore(rootProvider: () async => temp.path),
      FakeDownloader(temp.path),
    );
    await provider.init();
    return provider;
  }

  Future<void> pumpPlayer(WidgetTester tester, LikedProvider liked, Size size,
      {double textScale = 1.0}) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);

    final playback = _SilentPlayback();
    final playstoreState = await PlayStateStore.instance();
    final player = BackgroundAudioProvider(playback, playstoreState);
    // the provider only learns the current beat through a progress tick
    playback.debugSetNowPlaying(beat, queue: [beat]);
    playback.updateProgress(Duration.zero);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LikedProvider>.value(value: liked),
          ChangeNotifierProvider<BackgroundAudioProvider>.value(value: player),
        ],
        child: MaterialApp(
          theme: AppTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const Scaffold(body: FullPlayer()),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('artwork is a square on a 360x640 phone', (tester) async {
    final (temp, liked) = (await tester.runAsync(() async {
      final temp = await Directory.systemTemp.createTemp('full_player_art');
      return (temp, await makeLikedProvider(temp));
    }))!;
    addTearDown(() => temp.deleteSync(recursive: true));

    await pumpPlayer(tester, liked, const Size(360, 640));

    final size =
        tester.getSize(find.byKey(const ValueKey('full-player-artwork')));
    expect(size.width, size.height);
    expect(size.width, lessThanOrEqualTo(360 - 48));
    expect(tester.takeException(), isNull);
  });

  testWidgets('artwork stays square and nothing overflows at 200% text',
      (tester) async {
    final (temp, liked) = (await tester.runAsync(() async {
      final temp = await Directory.systemTemp.createTemp('full_player_text');
      return (temp, await makeLikedProvider(temp));
    }))!;
    addTearDown(() => temp.deleteSync(recursive: true));

    await pumpPlayer(tester, liked, const Size(360, 640), textScale: 2.0);

    final size =
        tester.getSize(find.byKey(const ValueKey('full-player-artwork')));
    expect(size.width, size.height);
    expect(tester.takeException(), isNull);
  });

  testWidgets('More opens the actions sheet with Like and Hide song',
      (tester) async {
    final (temp, liked) = (await tester.runAsync(() async {
      final temp = await Directory.systemTemp.createTemp('full_player_more');
      return (temp, await makeLikedProvider(temp));
    }))!;
    addTearDown(() => temp.deleteSync(recursive: true));

    await pumpPlayer(tester, liked, const Size(360, 640));

    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();

    final labels = tester
        .widgetList<ListTile>(find.descendant(
            of: find.byType(BottomSheet), matching: find.byType(ListTile)))
        .map((t) => (t.title! as Text).data)
        .toList();
    expect(labels, containsAll(['Like', 'Hide song']));
    expect(labels, isNot(contains('Dislike')));
    expect(tester.takeException(), isNull);
  });
}
