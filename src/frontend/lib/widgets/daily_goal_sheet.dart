import 'package:flutter/material.dart';
import 'package:liberated_beats/providers/listening_summary_provider.dart';
import 'package:provider/provider.dart';

/// Bottom sheet with the daily listening goal choices, opened from settings.
void showDailyGoalSheet(
    BuildContext context, ListeningSummaryProvider summary) {
  showModalBottomSheet(
    context: context,
    builder: (_) => ChangeNotifierProvider.value(
      value: summary,
      child: const _DailyGoalSheet(),
    ),
  );
}

class _DailyGoalSheet extends StatelessWidget {
  const _DailyGoalSheet();

  static const _options = [0, 15, 30, 60];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final summary = context.watch<ListeningSummaryProvider>();

    Widget check(bool selected) => selected
        ? Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              color: theme.colorScheme.primary,
              shape: BoxShape.circle,
            ),
            child:
                Icon(Icons.check, size: 13, color: theme.colorScheme.onPrimary),
          )
        : Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: theme.colorScheme.outline),
            ),
          );

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Row(
              children: [
                Icon(Icons.flag_outlined,
                    size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text('Daily goal', style: theme.textTheme.titleMedium),
              ],
            ),
          ),
          for (final minutes in _options)
            ListTile(
              onTap: () {
                summary.setGoalMinutes(minutes);
                Navigator.pop(context);
              },
              title: Text(minutes == 0 ? 'Off' : '$minutes minutes'),
              trailing: check(summary.goalMinutes == minutes),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
