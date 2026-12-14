import 'beat_models.dart';

/// Items whose key [isDisliked] does not report. Applied on read: the stored
/// history, play stats and catalog keep disliked beats, the lists shown to
/// the user do not.
List<T> withoutDisliked<T>(
  List<T> items,
  String Function(T item) keyOf,
  bool Function(String key) isDisliked,
) =>
    [
      for (final item in items)
        if (!isDisliked(keyOf(item))) item,
    ];

/// Search results minus the songs the user disliked, for both catalog and
/// live hits. Playlist results stay: their songs are filtered when the
/// playlist opens.
List<SearchResult> searchWithoutDisliked(
  List<SearchResult> results,
  bool Function(String key) isDisliked,
) =>
    [
      for (final result in results)
        if (result.beat == null || !isDisliked(result.beat!.key)) result,
    ];
