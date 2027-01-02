import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../../shared/localization/app_strings.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../domain/models/translation_job.dart';
import '../../../../shared/localization/translation_progress_strings.dart';

// Dismiss just this run for the session, including when switching tabs.
final dismissedInterruptionProvider = StateProvider<(String, int?)?>(
  (ref) => null,
);

class InterruptedJobCard extends ConsumerWidget {
  const InterruptedJobCard({super.key, required this.job});
  final TranslationJob job;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = ref.watch(appStringsProvider).isChinese;
    final theme = Theme.of(context);
    final controller = ref.read(translationDashboardProvider.notifier);
    final recorded = job.phase == TranslationJobPhase.cacheRestoration
        ? job.cachedBlocks
        : job.completedBlocks;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    controller.interruptedOnRestart(job)
                        ? (TranslationProgressStrings(zh).taskInterrupted)
                        : (TranslationProgressStrings(zh).translationStopped),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () =>
                      ref.read(dismissedInterruptionProvider.notifier).state = (
                        job.id,
                        job.runStartedAt,
                      ),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            Text(
              path.basename(job.inputPath),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (job.totalBlocks > 0)
              Text(
                TranslationProgressStrings(
                  zh,
                ).lastRecord(recorded, job.totalBlocks),
              ),
            Text(TranslationProgressStrings(zh).cacheHint),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const ValueKey('verify-interrupted-job'),
              onPressed: () => controller.prepareInterruptedJob(job),
              icon: const Icon(Icons.manage_search),
              label: Text(TranslationProgressStrings(zh).checkCache),
            ),
          ],
        ),
      ),
    );
  }
}
