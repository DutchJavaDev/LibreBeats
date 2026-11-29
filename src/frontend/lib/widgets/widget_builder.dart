import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liberated_beats/models/beat_models.dart';
import 'package:liberated_beats/providers/background_audio_provider.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:liberated_beats/providers/open_beatmix_provider.dart';
import 'package:liberated_beats/theme/lb_tokens.dart';
import 'package:provider/provider.dart';

/// Thumbnail loader. Placeholder is a flat surface (no spinner animating
/// inside every list tile); pass [showSpinner] for hero-sized slots where
/// a loading indicator earns its keep. [memCacheWidth] is the slot width
/// in logical pixels, scaled to device pixels to cap decode cost.
Widget createCachedNetworkImage({
  required String imageUrl,
  BoxFit? fit,
  double? width,
  double? height,
  bool showSpinner = false,
  int? memCacheWidth,
}) {
  // downloaded thumbnails are plain file paths, not urls
  if (imageUrl.isNotEmpty && !imageUrl.startsWith('http')) {
    final file = File(imageUrl);
    if (file.existsSync()) {
      return Image.file(file,
          fit: fit,
          width: width,
          height: height,
          // a file deleted between exists check and decode should show the
          // gradient fallback behind it, not crash the tile
          errorBuilder: (_, __, ___) => const SizedBox.shrink());
    }
  }

  // sample data has album titles in here instead of urls, dont try to load those
  final uri = Uri.tryParse(imageUrl);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return const SizedBox.shrink();
  }

  final pixelRatio = WidgetsBinding
          .instance.platformDispatcher.implicitView?.devicePixelRatio ??
      2.0;

  return CachedNetworkImage(
    imageUrl: imageUrl,
    fit: fit,
    width: width,
    height: height,
    memCacheWidth:
        memCacheWidth == null ? null : (memCacheWidth * pixelRatio).round(),
    placeholder: (context, url) {
      final placeholder =
          Theme.of(context).extension<LbTokens>()!.artworkPlaceholder;
      if (!showSpinner) return ColoredBox(color: placeholder);
      return ColoredBox(
        color: placeholder,
        child: const Center(
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    },
    errorWidget: (context, error, stackTrace) => Icon(Icons.music_note,
        size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
  );
}

/// Opens a playlist over the tabs in the app shell (see MainScaffold), the
/// mini player and bottom navigation stay docked.
void openBeatMix(BuildContext context, BeatMix beatMix) {
  FocusScope.of(context).unfocus();
  SystemChannels.textInput.invokeMethod('TextInput.hide');
  context.read<OpenBeatMixProvider>().open(beatMix);
}

/// "1h 48m" under an hour just "48m", used by the mix view and liked screen.
String formatTotalDuration(Duration d) => d.inHours > 0
    ? '${d.inHours}h ${d.inMinutes.remainder(60)}m'
    : '${d.inMinutes}m';

/// Row heart handler: liking is silent (the heart fills) and never downloads,
/// un-liking offers an undo which likes the song again.
void toggleBeatLike(
    BuildContext context, LikedProvider likedProvider, Beat beat) {
  final wasLiked = likedProvider.isLiked(beat.key);
  unawaited(likedProvider.toggleLike(beat));
  if (!wasLiked) return;

  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text('${beat.title} removed from Liked Songs'),
    action: SnackBarAction(
      label: 'Undo',
      onPressed: () => likedProvider.toggleLike(beat),
    ),
  ));
}

/// Hides a track everywhere and offers an undo that brings it back. A queue
/// already playing drops the track now, and the undo does not put it back
/// into that queue.
void dislikeBeat(BuildContext context, LikedProvider likedProvider, Beat beat) {
  unawaited(likedProvider.dislike(beat));
  unawaited(context.read<BackgroundAudioProvider>().removeFromQueue(beat.key));

  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text('${beat.title} hidden'),
    action: SnackBarAction(
      label: 'Undo',
      onPressed: () => likedProvider.restore(beat.key),
    ),
  ));
}

/// Actions sheet for a song that has no [BeatTile] (home cards). Reads the
/// liked and download state now, so the entries match the library at tap.
void showSongActions(
    BuildContext context, LikedProvider likedProvider, Beat beat) {
  final state = downloadStateFor(likedProvider, beat.key);
  final canDownload = likedProvider.supportsDownloads &&
      !likedProvider.isDownloaded(beat.key) &&
      state != 'pending' &&
      state != 'done';
  showBeatActionsSheet(
    context,
    beat: beat,
    canDownload: canDownload,
    downloadLabel: state == 'failed' ? 'Retry download' : 'Download',
    onDownload: likedProvider.supportsDownloads
        ? () => likedProvider.downloadSong(beat)
        : null,
    liked: likedProvider.isLiked(beat.key),
    onLike: () => toggleBeatLike(context, likedProvider, beat),
    onDislike: () => dislikeBeat(context, likedProvider, beat),
  );
}

/// "3:42", the track length shown in the actions sheet header.
String formatTrackDuration(Duration d) {
  final m = d.inMinutes;
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// Track actions sheet, shared by the row long press and the full player's
/// More button. Null callbacks leave their row out. The caller decides
/// [canDownload] so a downloaded or pending track can drop the download row.
/// [downloadLabel] is 'Retry download' after a failure.
void showBeatActionsSheet(
  BuildContext context, {
  required Beat beat,
  bool canDownload = false,
  String downloadLabel = 'Download',
  VoidCallback? onDownload,
  bool? liked,
  VoidCallback? onLike,
  VoidCallback? onDislike,
}) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;

  showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) {
      void run(VoidCallback action) {
        Navigator.pop(sheetContext);
        action();
      }

      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    beat.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    formatTrackDuration(beat.duration),
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (canDownload && onDownload != null)
              ListTile(
                leading: const Icon(Icons.download_outlined),
                title: Text(downloadLabel),
                onTap: () => run(onDownload),
              ),
            if (onLike != null)
              ListTile(
                leading: Icon(
                    liked == true ? Icons.favorite : Icons.favorite_border),
                title: Text(liked == true ? 'Unlike' : 'Like'),
                onTap: () => run(onLike),
              ),
            if (onDislike != null)
              ListTile(
                leading: const Icon(Icons.visibility_off_outlined),
                title: const Text('Hide song'),
                textColor: scheme.error,
                iconColor: scheme.error,
                onTap: () => run(onDislike),
              ),
          ],
        ),
      );
    },
  );
}

/// Download state for a row: 'done', 'pending' or 'failed' from the liked
/// records, null when the track is not liked or the platform has no
/// downloads (so no progress or retry shows on iOS).
String? downloadStateFor(LikedProvider likedProvider, String key) {
  if (!likedProvider.supportsDownloads) return null;
  for (final b in likedProvider.liked) {
    if (b.key == key) return b.downloaded ? 'done' : b.state;
  }
  for (final m in likedProvider.likedMixes) {
    for (final b in m.beats) {
      if (b.key == key) return b.downloaded ? 'done' : b.state;
    }
  }
  return null;
}
