import 'package:flutter/material.dart';
import 'package:liberated_beats/theme/lb_tokens.dart';
import 'package:liberated_beats/widgets/lb_brand.dart';
import 'package:liberated_beats/widgets/search_result_tile.dart';
import 'package:liberated_beats/widgets/widget_builder.dart';

import '../models/beat_models.dart';

/// Reusable list row for a beat, modelled on a streaming app's track row.
/// Leading artwork (48dp, gradient fallback) with the sound-bar mark on the
/// playing track; title up to two lines; subtitle line with download status
/// and the owning playlist (artist when unknown). Trailing: a tappable like
/// heart and the ⋮ button. The duration and download actions live in the
/// actions sheet, which opens from ⋮ or a long press.
class BeatTile extends StatelessWidget {
  final Beat beat;
  final bool isActive;
  final bool isPlaying;
  final VoidCallback onTap;

  /// Shows the downloaded glyph in the subtitle line.
  final bool downloaded;

  /// 'pending' shows a spinner in the subtitle line, 'failed' shows a warning
  /// and offers a retry in the sheet, null or 'done' leaves the status to
  /// [downloaded].
  final String? downloadState;

  /// Liked state. true and false show the heart in the trailing area, null
  /// leaves it out.
  final bool? liked;

  /// Like or unlike, from the heart in the row and the actions sheet. Null
  /// leaves both out.
  final VoidCallback? onLike;

  /// Download, or retry after a failure, from the actions sheet. Null hides
  /// the entry, which is what platforms without offline playback should pass.
  final VoidCallback? onDownload;

  /// Picked from the long press sheet. Null leaves dislike out of it.
  final VoidCallback? onDislike;

  /// Replaces the artist or playlist line, search uses it for "in <playlist>".
  final String? subtitle;

  /// Highlights the first match of this text in the title.
  final String query;

  const BeatTile({
    super.key,
    required this.beat,
    required this.isActive,
    required this.isPlaying,
    required this.onTap,
    this.downloaded = false,
    this.downloadState,
    this.liked,
    this.onLike,
    this.onDownload,
    this.onDislike,
    this.subtitle,
    this.query = '',
  });

  bool get _hasActions =>
      onDownload != null || onLike != null || onDislike != null;

  Widget _subtitle(ThemeData theme, LbTokens tokens) {
    final style = theme.textTheme.bodySmall;
    final muted = theme.colorScheme.onSurfaceVariant;
    final isDownloaded = downloaded || downloadState == 'done';
    final line = subtitle ?? beat.subtitle;
    return Row(
      children: [
        if (isDownloaded) ...[
          Semantics(
            label: 'Downloaded',
            child: Icon(Icons.download_done, size: 14, color: muted),
          ),
          const SizedBox(width: 4),
        ],
        if (downloadState == 'pending') ...[
          Semantics(
            label: 'Downloading',
            child: const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
          const SizedBox(width: 4),
        ],
        if (downloadState == 'failed') ...[
          Semantics(
            label: 'Download failed',
            child: Icon(Icons.warning_amber_rounded,
                size: 14, color: tokens.warning),
          ),
          const SizedBox(width: 4),
        ],
        if (line.isNotEmpty)
          Flexible(
            child: Text(
              line,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
      ],
    );
  }

  Widget _artwork(ThemeData theme) {
    final tokens = theme.extension<LbTokens>()!;
    return SizedBox(
      width: 48,
      height: 48,
      child: Stack(
        children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              gradient: beat.color,
              borderRadius: BorderRadius.circular(LbRadius.art),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(LbRadius.art),
              child: createCachedNetworkImage(
                imageUrl: beat.localArtPath ?? beat.thumbnailUrl,
                fit: BoxFit.cover,
                width: double.infinity,
                height: double.infinity,
                memCacheWidth: 48,
              ),
            ),
          ),
          if (isActive)
            Positioned(
              right: 2,
              bottom: 2,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: theme.colorScheme.scrim.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: PlayingBarsIndicator(
                  playing: isPlaying,
                  size: 12,
                  color: tokens.nowPlaying,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _likeButton(ThemeData theme, LbTokens tokens) {
    final isLiked = liked == true;
    return IconButton(
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 40, minHeight: 48),
      iconSize: 20,
      tooltip: isLiked ? 'Unlike' : 'Like',
      onPressed: onLike,
      icon: Icon(
        isLiked ? Icons.favorite : Icons.favorite_border,
        color: isLiked ? tokens.nowPlaying : theme.colorScheme.onSurfaceVariant,
      ),
    );
  }

  void _showActions(BuildContext context) {
    showBeatActionsSheet(
      context,
      beat: beat,
      canDownload: onDownload != null &&
          !downloaded &&
          downloadState != 'pending' &&
          downloadState != 'done',
      downloadLabel: downloadState == 'failed' ? 'Retry download' : 'Download',
      onDownload: onDownload,
      liked: liked,
      onLike: onLike,
      onDislike: onDislike,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = theme.extension<LbTokens>()!;

    final tile = ListTile(
      onTap: onTap,
      onLongPress: _hasActions ? () => _showActions(context) : null,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: _artwork(theme),
      title: Text.rich(
        TextSpan(
            children:
                matchSpans(beat.title, query, highlight: tokens.nowPlaying)),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: isActive
            ? theme.textTheme.titleSmall!
                .copyWith(fontWeight: FontWeight.w700, color: tokens.nowPlaying)
            : theme.textTheme.titleSmall,
      ),
      subtitle: _subtitle(theme, tokens),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (liked != null && onLike != null) _likeButton(theme, tokens),
          if (_hasActions)
            IconButton(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 40, minHeight: 48),
              iconSize: 20,
              tooltip: 'More actions',
              onPressed: () => _showActions(context),
              icon: Icon(Icons.more_vert,
                  color: theme.colorScheme.onSurfaceVariant),
            ),
        ],
      ),
    );

    if (!isActive) return tile;
    // the playing row's left edge bar
    return Stack(
      children: [
        tile,
        Positioned(
          left: 0,
          top: 12,
          bottom: 12,
          child: Container(
            width: 3,
            decoration: BoxDecoration(
              color: tokens.nowPlaying,
              borderRadius:
                  const BorderRadius.horizontal(right: Radius.circular(2)),
            ),
          ),
        ),
      ],
    );
  }
}
