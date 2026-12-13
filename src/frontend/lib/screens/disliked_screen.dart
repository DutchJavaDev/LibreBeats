import 'package:flutter/material.dart';
import 'package:liberated_beats/providers/liked_provider.dart';
import 'package:liberated_beats/theme/lb_tokens.dart';
import 'package:liberated_beats/widgets/lb_brand.dart';
import 'package:provider/provider.dart';

/// Lists the songs hidden everywhere in the app. Shown in place of the
/// settings list (not pushed as a route), so the mini player stays docked.
class DislikedScreen extends StatelessWidget {
  const DislikedScreen({super.key, required this.onBack});

  /// Returns to the settings list.
  final VoidCallback onBack;

  // "just now", "5 min ago", "3 h ago", "2 days ago", then a date
  static String formatAgo(DateTime when, DateTime now) {
    final diff = now.difference(when);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} h ago';
    if (diff.inDays < 14) {
      return diff.inDays == 1 ? '1 day ago' : '${diff.inDays} days ago';
    }
    final local = when.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  Future<void> _confirmRestoreAll(
      BuildContext context, LikedProvider likedProvider) async {
    final messenger = ScaffoldMessenger.of(context);
    final count = likedProvider.dislikeCount;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restore all?'),
        content: Text('$count disliked ${count == 1 ? 'song' : 'songs'} '
            'will show up again everywhere in the app.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restore all'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await likedProvider.clearDislikes();
    messenger.showSnackBar(const SnackBar(
      content: Text('Restored all disliked songs'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final likedProvider = context.watch<LikedProvider>();
    final theme = Theme.of(context);
    final tokens = theme.extension<LbTokens>()!;
    final topInset = MediaQuery.of(context).padding.top;
    final dislikes = likedProvider.dislikes;
    final now = DateTime.now();

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(4, topInset + 12, 8, 8),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Back',
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Disliked songs',
                        style: theme.textTheme.headlineMedium),
                    const SizedBox(height: 6),
                    const BrandRule(),
                  ],
                ),
              ),
              if (dislikes.isNotEmpty)
                TextButton(
                  onPressed: () => _confirmRestoreAll(context, likedProvider),
                  child: const Text('Restore all'),
                ),
            ],
          ),
        ),
        const Divider(indent: 16, endIndent: 16),
        Expanded(
          child: dislikes.isEmpty
              // nothing to list, still a box so the layout stays put
              ? Center(
                  child: Text('No disliked songs',
                      style: theme.textTheme.bodyMedium),
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(top: 4, bottom: 16),
                  itemCount: dislikes.length,
                  itemBuilder: (context, i) {
                    final d = dislikes[i];
                    return ListTile(
                      leading: Container(
                        width: 38,
                        height: 38,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: tokens.dangerContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(Icons.thumb_down_outlined,
                            size: 18, color: theme.colorScheme.error),
                      ),
                      title: Text(
                        d.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${d.artist} · ${formatAgo(d.dislikedAt, now)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: TextButton(
                        onPressed: () => likedProvider.restore(d.key),
                        child: const Text('Restore'),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
