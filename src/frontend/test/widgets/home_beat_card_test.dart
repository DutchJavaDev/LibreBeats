import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/data/liked_store.dart';
import 'package:liberated_beats/data/offline_media_store.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:liberated_beats/theme/app_theme.dart';
import 'package:liberated_beats/widgets/home_beat_card.dart';
import 'package:provider/provider.dart';
import 'package:sembast/sembast_memory.dart';

import '../fakes.dart';

void main() {
  testWidgets('the card ⋮ and a long press both open the song actions',
      (tester) async {
    final liked = (await tester.runAsync(() async => LikedProvider(
          LikedStore(
              database:
                  await newDatabaseFactoryMemory().openDatabase('liked.db')),
          OfflineMediaStore(rootProvider: () async => 'unused'),
          FakeDownloader('unused'),
        )))!;
    final alpha = beat('srv', 1, 'Alpha');

    await tester.pumpWidget(ChangeNotifierProvider<LikedProvider>.value(
      value: liked,
      child: MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: Center(
            child: HomeBeatCard(
              beat: alpha,
              isActive: false,
              isPlaying: false,
              onTap: () {},
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();

    expect(find.text('Hide song'), findsOneWidget);
    expect(find.text('Like'), findsOneWidget);
    await tester.tapAt(const Offset(1, 1));
    await tester.pumpAndSettle();

    await tester.longPress(find.byType(HomeBeatCard));
    await tester.pumpAndSettle();

    expect(find.text('Hide song'), findsOneWidget);
    expect(find.text('Like'), findsOneWidget);
  });
}
