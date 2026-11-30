/// What a loaded queue becomes once every copy of one hidden song is dropped.
/// Pure index math, the playback service applies the result to the player.
/// Indices are player indices: [keys] is the queue in player order and
/// [order] is the play sequence over it (the shuffle order, or 0..n-1).
final class QueueRemoval {
  const QueueRemoval._({
    required this.removeAt,
    required this.moveTo,
    required this.pause,
    required this.emptied,
    required this.order,
    required this.current,
  });

  /// Player indices to drop, ascending. Apply from the highest down.
  final List<int> removeAt;

  /// Index to jump to first, in the numbering before the removal. Null when
  /// the playing track stays where it is.
  final int? moveTo;

  /// Pause at [moveTo]: the hidden track was the last to play.
  final bool pause;

  /// Nothing is left, playback stops and the queue clears.
  final bool emptied;

  /// Play sequence over the remaining queue, in the new numbering.
  final List<int> order;

  /// Playing index after the removal, null when [emptied].
  final int? current;

  /// Null when [hiddenKey] is not in the queue.
  static QueueRemoval? plan({
    required List<String> keys,
    required List<int> order,
    required int? current,
    required bool repeatAll,
    required String hiddenKey,
  }) {
    final doomed = {
      for (var i = 0; i < keys.length; i++)
        if (keys[i] == hiddenKey) i
    };
    if (doomed.isEmpty) return null;

    int newIndexOf(int old) => old - doomed.where((d) => d < old).length;

    final kept = [
      for (final i in order)
        if (!doomed.contains(i)) i
    ];
    final playingHidden = current != null && doomed.contains(current);

    int? moveTo;
    var pause = false;
    if (playingHidden) {
      final after = order
          .skipWhile((i) => i != current)
          .skip(1)
          .where((i) => !doomed.contains(i));
      if (after.isNotEmpty) {
        moveTo = after.first;
      } else if (kept.isNotEmpty) {
        // nothing follows: wrap with repeat all, otherwise stop on the first
        // remaining track
        moveTo = kept.first;
        pause = !repeatAll;
      }
    }

    final playingAfter = playingHidden ? moveTo : current;

    return QueueRemoval._(
      removeAt: doomed.toList()..sort(),
      moveTo: moveTo,
      pause: pause,
      emptied: kept.isEmpty,
      order: [for (final i in kept) newIndexOf(i)],
      current: playingAfter == null ? null : newIndexOf(playingAfter),
    );
  }
}
