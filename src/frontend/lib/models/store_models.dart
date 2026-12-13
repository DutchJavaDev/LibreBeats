import 'package:just_audio/just_audio.dart';
import 'package:liberated_beats/models/beat_models.dart';

/// Where the queue came from, so a restored queue shows the same source.
enum QueueKind { single, mix, liked, shuffleAll }

/// Everything needed to bring playback back as it was left. Written by the
/// playback service, read once at launch.
class PlayStateRecord {
  /// The current track.
  final Beat beat;
  final Duration position;

  final QueueKind kind;
  final String queueSourceId;
  final int queueId;
  final String queueTitle;

  /// The playable queue in its own order (the mix or liked order).
  final List<Beat> queue;

  /// Beat keys in playback order, the shuffled order when shuffle is on.
  final List<String> order;

  /// Position of [beat] within [order].
  final int index;

  final bool shuffle;
  final LoopMode repeat;

  /// Retained for old save formats; the device controls playback loudness.
  final double volume;
  final String queueRevision;

  const PlayStateRecord({
    required this.beat,
    required this.position,
    required this.kind,
    required this.queueSourceId,
    required this.queueId,
    required this.queueTitle,
    required this.queue,
    required this.order,
    required this.index,
    required this.shuffle,
    required this.repeat,
    required this.volume,
    this.queueRevision = '',
  });

  PlayStateRecord copyWith({
    Beat? beat,
    Duration? position,
    List<Beat>? queue,
    List<String>? order,
    int? index,
    bool? shuffle,
    LoopMode? repeat,
    double? volume,
    String? queueRevision,
  }) =>
      PlayStateRecord(
        beat: beat ?? this.beat,
        position: position ?? this.position,
        kind: kind,
        queueSourceId: queueSourceId,
        queueId: queueId,
        queueTitle: queueTitle,
        queue: queue ?? this.queue,
        order: order ?? this.order,
        index: index ?? this.index,
        shuffle: shuffle ?? this.shuffle,
        repeat: repeat ?? this.repeat,
        volume: volume ?? this.volume,
        queueRevision: queueRevision ?? this.queueRevision,
      );
}

/// Where playback is, written every few seconds. Small on purpose: the
/// queue itself is only written when it changes.
class PlayPositionRecord {
  /// [Beat.key] of the current track.
  final String beatKey;
  final Duration position;

  /// Position of the track within the saved order.
  final int index;

  /// Retained for old save formats; the device controls playback loudness.
  final double volume;
  final String queueRevision;

  const PlayPositionRecord({
    required this.beatKey,
    required this.position,
    required this.index,
    required this.volume,
    this.queueRevision = '',
  });

  factory PlayPositionRecord.of(PlayStateRecord record) => PlayPositionRecord(
        beatKey: record.beat.key,
        position: record.position,
        index: record.index,
        volume: record.volume,
        queueRevision: record.queueRevision,
      );
}
