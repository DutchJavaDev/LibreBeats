import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/services/queue_removal.dart';

QueueRemoval _plan(
  List<String> keys, {
  List<int>? order,
  required int? current,
  required String hide,
  bool repeatAll = false,
}) =>
    QueueRemoval.plan(
      keys: keys,
      order: order ?? [for (var i = 0; i < keys.length; i++) i],
      current: current,
      repeatAll: repeatAll,
      hiddenKey: hide,
    )!;

void main() {
  test('hiding the playing track moves to the next one', () {
    final plan = _plan(['a', 'b', 'c'], current: 0, hide: 'a');

    expect(plan.moveTo, 1);
    expect(plan.pause, isFalse);
    expect(plan.removeAt, [0]);
    expect(plan.current, 0);
    expect(plan.order, [0, 1]);
    expect(plan.emptied, isFalse);
  });

  test('hiding a queued track that is not playing keeps the playing track', () {
    final plan = _plan(['a', 'b', 'c'], current: 2, hide: 'b');

    expect(plan.moveTo, isNull);
    expect(plan.removeAt, [1]);
    // 'c' was at 2 and is now at 1
    expect(plan.current, 1);
    expect(plan.order, [0, 1]);
  });

  test('a track before the playing one shifts the index back', () {
    final plan = _plan(['a', 'b', 'c', 'd'], current: 3, hide: 'a');

    expect(plan.removeAt, [0]);
    expect(plan.current, 2);
    expect(plan.order, [0, 1, 2]);
  });

  test('hiding the last track stops and empties the queue', () {
    final plan = _plan(['a'], current: 0, hide: 'a');

    expect(plan.emptied, isTrue);
    expect(plan.removeAt, [0]);
    expect(plan.current, isNull);
    expect(plan.order, isEmpty);
    expect(plan.moveTo, isNull);
  });

  test('a playing track with nothing after it pauses on the first remaining',
      () {
    final plan = _plan(['a', 'b'], current: 1, hide: 'b');

    expect(plan.moveTo, 0);
    expect(plan.pause, isTrue);
    expect(plan.current, 0);
    expect(plan.emptied, isFalse);
  });

  test('repeat all wraps to the first remaining track and keeps playing', () {
    final plan = _plan(['a', 'b'], current: 1, hide: 'b', repeatAll: true);

    expect(plan.moveTo, 0);
    expect(plan.pause, isFalse);
    expect(plan.current, 0);
  });

  test('shuffle: the next track follows the shuffle order', () {
    // play order is c, a, d, b; hiding the playing 'a' goes on to 'd'
    final plan = _plan(
      ['a', 'b', 'c', 'd'],
      order: [2, 0, 3, 1],
      current: 0,
      hide: 'a',
    );

    expect(plan.moveTo, 3);
    expect(plan.current, 2);
    // the remaining walk is c, d, b in the new numbering
    expect(plan.order, [1, 2, 0]);
  });

  test('shuffle: a non-playing track leaves the walk without it', () {
    final plan = _plan(
      ['a', 'b', 'c'],
      order: [1, 2, 0],
      current: 2,
      hide: 'b',
    );

    expect(plan.moveTo, isNull);
    expect(plan.removeAt, [1]);
    expect(plan.order, [1, 0]);
    expect(plan.current, 1);
  });

  test('shuffle: the only track in the walk empties the queue', () {
    final plan = _plan(['a'], order: [0], current: 0, hide: 'a');

    expect(plan.emptied, isTrue);
  });

  test('duplicate keys: every copy goes, the next playable one plays', () {
    // the playing copy is at 2, the one at 0 is behind it
    final plan = _plan(['a', 'x', 'a', 'y'], current: 2, hide: 'a');

    expect(plan.removeAt, [0, 2]);
    expect(plan.moveTo, 3);
    expect(plan.current, 1);
    expect(plan.order, [0, 1]);
  });

  test('duplicate keys: a playing copy with only copies after it wraps', () {
    final plan = _plan(['x', 'a', 'a'], current: 2, hide: 'a');

    expect(plan.removeAt, [1, 2]);
    expect(plan.moveTo, 0);
    expect(plan.pause, isTrue);
    expect(plan.current, 0);
    expect(plan.order, [0]);
  });

  test('a key that is not in the queue is a no-op', () {
    expect(
      QueueRemoval.plan(
        keys: ['a', 'b'],
        order: [0, 1],
        current: 0,
        repeatAll: false,
        hiddenKey: 'z',
      ),
      isNull,
    );
  });
}
