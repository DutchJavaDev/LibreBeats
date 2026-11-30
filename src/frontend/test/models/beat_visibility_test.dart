import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/models/beat_visibility.dart';

import '../fakes.dart';

void main() {
  final alpha = beat('srv', 1, 'Alpha');
  final beta = beat('srv', 2, 'Beta');
  final gamma = beat('other', 1, 'Gamma');

  bool disliked(String key) => key == beta.key || key == gamma.key;

  group('withoutDisliked', () {
    test('drops items whose key is disliked and keeps order', () {
      final visible =
          withoutDisliked([alpha, beta, gamma], (b) => b.key, disliked);
      expect(visible, [alpha]);
    });

    test('keeps everything when nothing is disliked', () {
      final visible =
          withoutDisliked([alpha, beta], (b) => b.key, (_) => false);
      expect(visible, [alpha, beta]);
    });

    test('empty input stays empty', () {
      expect(withoutDisliked<Beat>([], (b) => b.key, disliked), isEmpty);
    });

    test('filtering before taking 10 still fills 10 when enough remain', () {
      final ranked = [
        for (var i = 0; i < 12; i++) beat('srv', i, 'Ranked $i'),
      ];
      final hidden = {ranked[0].key, ranked[1].key};
      final top = withoutDisliked(ranked, (b) => b.key, hidden.contains)
          .take(10)
          .toList();
      expect(top, hasLength(10));
      expect(top.first, same(ranked[2]));
      expect(top.any((b) => hidden.contains(b.key)), isFalse);
    });

    test('works on wrapped items through their key', () {
      final stats = [
        (beat: alpha, plays: 3),
        (beat: beta, plays: 1),
      ];
      final visible = withoutDisliked(stats, (s) => s.beat.key, disliked);
      expect(visible.map((s) => s.beat.key), [alpha.key]);
    });
  });

  group('searchWithoutDisliked', () {
    test('removes song results whose beat is disliked', () {
      final results = [
        SearchResult(beat: alpha),
        SearchResult(beat: beta),
      ];
      final visible = searchWithoutDisliked(results, disliked);
      expect(visible.map((r) => r.beat!.key), [alpha.key]);
    });

    test('removes catalog hits (with an owning mix) for disliked beats', () {
      final owner = mix('srv', 9, 'Nine', [alpha, beta]);
      final results = [
        SearchResult(beat: alpha, inMix: owner, inMixCount: 1),
        SearchResult(beat: beta, inMix: owner, inMixCount: 1),
      ];
      final visible = searchWithoutDisliked(results, disliked);
      expect(visible.map((r) => r.beat!.key), [alpha.key]);
    });

    test('keeps playlist results whatever their songs are', () {
      final owner = mix('srv', 9, 'Nine', [beta]);
      final results = [
        SearchResult(beatMix: owner),
        SearchResult(beat: beta),
      ];
      final visible = searchWithoutDisliked(results, disliked);
      expect(visible, hasLength(1));
      expect(visible.single.beatMix, same(owner));
    });

    test('can return an empty list when every song is disliked', () {
      final visible = searchWithoutDisliked(
          [SearchResult(beat: beta), SearchResult(beat: gamma)], disliked);
      expect(visible, isEmpty);
    });
  });
}
