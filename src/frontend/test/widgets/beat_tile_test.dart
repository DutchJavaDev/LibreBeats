import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/theme/app_theme.dart';
import 'package:liberated_beats/theme/lb_tokens.dart';
import 'package:liberated_beats/widgets/beat_tile.dart';
import 'package:liberated_beats/widgets/lb_brand.dart';
import 'package:liberated_beats/widgets/widget_builder.dart';

void main() {
  final beat = Beat(
    id: 1,
    sourceId: 'test',
    title: 'Test Song',
    artist: 'Test Artist',
    thumbnailUrl: 'not-a-url',
    duration: const Duration(seconds: 218),
    color: sampleTracks.first.color,
  );

  Widget host(
      {Beat? tileBeat,
      bool isActive = false,
      bool isPlaying = false,
      VoidCallback? onTap,
      bool? liked,
      VoidCallback? onLike,
      bool downloaded = false}) {
    return MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: BeatTile(
          beat: tileBeat ?? beat,
          isActive: isActive,
          isPlaying: isPlaying,
          onTap: onTap ?? () {},
          liked: liked,
          onLike: onLike,
          downloaded: downloaded,
        ),
      ),
    );
  }

  Finder inRow(Finder finder) =>
      find.descendant(of: find.byType(ListTile), matching: finder);

  testWidgets('shows title and artist, no duration in the row', (tester) async {
    await tester.pumpWidget(host());

    expect(find.text('Test Song'), findsOneWidget);
    expect(find.text('Test Artist'), findsOneWidget);
    expect(find.text('3:38'), findsNothing);
    // thumbnailUrl holds 'not-a-url' here, should not blow up trying to load it
    expect(tester.takeException(), isNull);
  });

  testWidgets('subtitle prefers the owning playlist over the artist',
      (tester) async {
    await tester
        .pumpWidget(host(tileBeat: beat.copyWith(mixTitle: 'Deep Focus')));

    expect(find.text('Deep Focus'), findsOneWidget);
    expect(find.text('Test Artist'), findsNothing);
  });

  testWidgets('inactive tile has a mint title and no equalizer',
      (tester) async {
    await tester.pumpWidget(host());

    final style = tester.widget<Text>(find.text('Test Song')).style;
    expect(style?.color, AppTheme.darkScheme.onSurface);
    expect(style?.fontWeight, FontWeight.w600);
    expect(find.byType(PlayingBarsIndicator), findsNothing);
  });

  testWidgets('active tile has a green heavier title and bars over the artwork',
      (tester) async {
    await tester.pumpWidget(host(isActive: true, isPlaying: true));

    final style = tester.widget<Text>(find.text('Test Song')).style;
    expect(style?.color, LbTokens.dark.nowPlaying);
    expect(style?.fontWeight, FontWeight.w700);

    final bars = inRow(find.byType(PlayingBarsIndicator));
    expect(bars, findsOneWidget);
    final tileLeft = tester.getTopLeft(find.byType(ListTile)).dx;
    expect(tester.getTopLeft(bars).dx, lessThan(tileLeft + 64));

    await tester.pumpWidget(host(isActive: true, isPlaying: false));
    expect(find.byType(PlayingBarsIndicator), findsOneWidget);
  });

  testWidgets('tap hits onTap', (tester) async {
    var tapped = false;
    await tester.pumpWidget(host(onTap: () => tapped = true));

    await tester.tap(find.byType(BeatTile));
    expect(tapped, isTrue);
  });

  testWidgets('heart is a tappable toggle in the row', (tester) async {
    var likes = 0;
    await tester.pumpWidget(host(liked: false, onLike: () => likes++));

    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    expect(find.byTooltip('Like'), findsOneWidget);
    await tester.tap(find.byTooltip('Like'));
    expect(likes, 1);

    await tester.pumpWidget(host(liked: true, onLike: () => likes++));
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    expect(find.byTooltip('Unlike'), findsOneWidget);
    expect(
      find.ancestor(
          of: find.byIcon(Icons.favorite), matching: find.byType(IconButton)),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Unlike'));
    expect(likes, 2);
  });

  testWidgets('no heart without liked state and onLike', (tester) async {
    await tester.pumpWidget(host());
    expect(find.byTooltip('Like'), findsNothing);
    expect(find.byTooltip('Unlike'), findsNothing);

    await tester.pumpWidget(host(liked: true));
    expect(find.byTooltip('Unlike'), findsNothing);
  });

  testWidgets('liked row shows a heart in the trailing area, not the subtitle',
      (tester) async {
    await tester.pumpWidget(host(liked: true, onLike: () {}));

    expect(
      find.descendant(
          of: find.byType(ListTile), matching: find.byIcon(Icons.favorite)),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp('Liked')), findsNothing);
  });

  testWidgets('duration is not in the row but is in the actions sheet',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: BeatTile(
          beat: beat,
          isActive: false,
          isPlaying: false,
          onTap: () {},
          onLike: () {},
        ),
      ),
    ));

    expect(find.text('3:38'), findsNothing);

    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
          of: find.byType(BottomSheet), matching: find.text('3:38')),
      findsOneWidget,
    );
  });

  testWidgets('no subtitle leaves the subtitle line empty', (tester) async {
    await tester.pumpWidget(host(
        tileBeat: Beat(
      id: 2,
      sourceId: 'test',
      title: 'Bare',
      artist: '',
      thumbnailUrl: 'not-a-url',
      duration: const Duration(seconds: 61),
      color: sampleTracks.first.color,
    )));

    expect(find.text('Bare'), findsOneWidget);
    expect(find.text('1:01'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360dp at 200% text: long title wraps to two lines, no overflow',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final longBeat = Beat(
      id: 3,
      sourceId: 'test',
      title: 'A very long song title that keeps going and going',
      artist: 'Test Artist',
      mixTitle: 'A playlist name that is also quite long',
      thumbnailUrl: 'not-a-url',
      duration: const Duration(seconds: 218),
      color: sampleTracks.first.color,
    );
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(
        body: BeatTile(
          beat: longBeat,
          isActive: false,
          isPlaying: false,
          onTap: () {},
          liked: true,
          onLike: () {},
          onDownload: () {},
          downloaded: true,
        ),
      ),
    ));

    expect(tester.takeException(), isNull);
    final title = tester.widget<Text>(find.text(longBeat.title));
    expect(title.maxLines, 2);
    expect(title.overflow, TextOverflow.ellipsis);
    final titleRight = tester.getTopRight(find.text(longBeat.title)).dx;
    final heartLeft = tester.getTopLeft(find.byTooltip('Unlike')).dx;
    expect(titleRight, lessThanOrEqualTo(heartLeft));
    final tileWidth = tester.getSize(find.byType(ListTile)).width;
    final moreLeft = tester.getTopLeft(find.byTooltip('More actions')).dx;
    final tileLeft = tester.getTopLeft(find.byType(ListTile)).dx;
    expect(moreLeft - tileLeft, greaterThan(tileWidth * 0.5));
  });

  testWidgets('downloaded glyph sits in the subtitle line', (tester) async {
    await tester.pumpWidget(host(downloaded: true));
    expect(inRow(find.byIcon(Icons.download_done)), findsOneWidget);
    expect(
      inRow(find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Downloaded')),
      findsOneWidget,
    );
    expect(find.byTooltip('Download'), findsNothing);
  });

  testWidgets('no download button in the row, download lives in the sheet',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: BeatTile(
          beat: beat,
          isActive: false,
          isPlaying: false,
          onTap: () {},
          onDownload: () {},
        ),
      ),
    ));

    expect(find.byTooltip('Download'), findsNothing);
    expect(find.byIcon(Icons.download_outlined), findsNothing);
  });

  testWidgets('pending download shows a spinner in the subtitle line',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: BeatTile(
          beat: beat,
          isActive: false,
          isPlaying: false,
          onTap: () {},
          downloadState: 'pending',
          onDownload: () {},
        ),
      ),
    ));

    expect(inRow(find.byType(CircularProgressIndicator)), findsOneWidget);
  });

  testWidgets('long press lists download, like and dislike in that order',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: BeatTile(
          beat: beat,
          isActive: false,
          isPlaying: false,
          onTap: () {},
          liked: false,
          onLike: () {},
          onDownload: () {},
          onDislike: () {},
        ),
      ),
    ));

    await tester.longPress(find.byType(BeatTile));
    await tester.pumpAndSettle();

    final labels = tester
        .widgetList<ListTile>(find.descendant(
            of: find.byType(BottomSheet), matching: find.byType(ListTile)))
        .map((t) => (t.title! as Text).data)
        .toList();
    expect(labels, ['Download', 'Like', 'Hide song']);
  });

  testWidgets('failed download shows a warning, retry is in the sheet',
      (tester) async {
    var retries = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: BeatTile(
          beat: beat,
          isActive: false,
          isPlaying: false,
          onTap: () {},
          downloadState: 'failed',
          onDownload: () => retries++,
        ),
      ),
    ));

    expect(inRow(find.byIcon(Icons.warning_amber_rounded)), findsOneWidget);
    expect(find.byTooltip('More actions'), findsOneWidget);

    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry download'));
    await tester.pumpAndSettle();
    expect(retries, 1);
  });

  test('formatTotalDuration switches to hours past 60 minutes', () {
    expect(formatTotalDuration(Duration.zero), '0m');
    expect(formatTotalDuration(const Duration(minutes: 48)), '48m');
    expect(formatTotalDuration(const Duration(minutes: 60)), '1h 0m');
    expect(formatTotalDuration(const Duration(minutes: 108)), '1h 48m');
  });
}
