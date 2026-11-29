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
  final double volume;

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
  });
}
