import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:liberated_beats/data/offline_media_store.dart';
import 'package:liberated_beats/data/play_state_store.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/providers/background_audio_provider.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:liberated_beats/screens/liked_screen.dart';
import 'package:liberated_beats/services/audio_playback_service.dart';
import 'package:liberated_beats/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import '../fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  PlayStateStore? playstoreState;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    playstoreState = await PlayStateStore.instance();
  });

  Beat beat(int id) => Beat(
        id: id,
        sourceId: 'https://a.example.com',
        title: 'Beat $id',
        artist: 'artist',
        thumbnailUrl: 'https://a.example.com/art/$id.jpg',
        duration: const Duration(seconds: 90),
        color: sampleTracks.first.color,
        audioUrl: 'https://a.example.com/audio/$id.opus',
      );

  Future<LikedProvider> makeLikedProvider(Directory temp) async {
    final provider = LikedProvider(
      LikedStore(
          database: await newDatabaseFactoryMemory().openDatabase('liked.db')),
      OfflineMediaStore(rootProvider: () async => temp.path),
      FakeDownloader(temp.path),
      supportsDownloads: true,
    );
    await provider.init();
    return provider;
  }

  Future<void> pumpLiked(WidgetTester tester, LikedProvider liked) async {
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<LikedProvider>.value(value: liked),
        ChangeNotifierProvider<BackgroundAudioProvider>(
          create: (_) =>
              BackgroundAudioProvider(AudioPlaybackService(), playstoreState!),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.dark,
        home: const Scaffold(body: LikedScreen()),
      ),
    ));
  }

  testWidgets('a liked row actions sheet offers Hide song', (tester) async {
    final (temp, liked) = (await tester.runAsync(() async {
      final temp = await Directory.systemTemp.createTemp('liked_screen');
      final liked = await makeLikedProvider(temp);
      await liked.toggleLike(beat(1));
      return (temp, liked);
    }))!;
    addTearDown(() => temp.delete(recursive: true));

    await pumpLiked(tester, liked);
    expect(find.text('Beat 1'), findsOneWidget);

    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();

    expect(find.text('Hide song'), findsOneWidget);
    expect(find.text('Unlike'), findsOneWidget);
  });
}
