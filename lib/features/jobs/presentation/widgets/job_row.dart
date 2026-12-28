import 'package:flutter/material.dart';
import '../../../translation/presentation/pages/translation_review_page.dart';
import '../../../translation/presentation/widgets/translation_run_details.dart';
import '../../../translation/presentation/workbench_strings.dart';
import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/book_budget_strings.dart';
import '../../domain/models/job_summary.dart';
import '../jobs_strings.dart';
import '../../../translation/domain/models/translation_job.dart';

/// Responsive row: status and actions never consume the title's entire width.
class JobRow extends StatelessWidget {
  const JobRow({
    super.key,
    required this.job,
    required this.strings,
    required this.onOpen,
    required this.onRetry,
    this.onPreviewWarnings,
    this.onDelete,
  });
  final JobSummary job;
  final AppStrings strings;
  final VoidCallback onOpen;
  final VoidCallback onRetry;
  final VoidCallback? onPreviewWarnings;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final String? reportPath = job.qualityReportPath;
    final paused = job.status == TranslationJobStatus.budgetPaused;
    final batchPaused = paused && job.apiUsage['batchBudgetPaused'] == true;
    final color = job.hasWarnings || paused
        ? scheme.tertiary
        : job.status == TranslationJobStatus.failed
        ? scheme.error
        : job.status == TranslationJobStatus.completed
        ? scheme.secondary
        : scheme.onSurfaceVariant;
    final label = job.phaseLabel.isNotEmpty
        ? job.phaseLabel
        : job.isActive
        ? strings.activeRun
        : job.hasWarnings || paused
        ? strings.jobStatusLabel(job.status)
        : job.canResume
        ? strings.canResumeLabel
        : strings.jobStatusLabel(job.status);
    final status = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          job.hasWarnings
              ? Icons.warning_amber_rounded
              : job.status == TranslationJobStatus.completed
              ? Icons.check_circle_outline
              : job.status == TranslationJobStatus.failed
              ? Icons.error_outline
              : Icons.schedule,
          size: 16,
          color: color,
        ),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(color: color),
          ),
        ),
      ],
    );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (job.canOpenOutput)
          IconButton(
            tooltip: strings.openOutput,
            onPressed: onOpen,
            icon: const Icon(Icons.open_in_new_rounded, size: 19),
          ),
        if (job.canRetry)
          IconButton(
            tooltip: job.retryBlocked
                ? strings.retryBlockedByActiveRun
                : batchPaused
                ? (strings.isChinese
                      ? '加入批量队列以调整上限'
                      : 'Add to batch queue to adjust limit')
                : paused
                ? strings.adjustBudgetAndResume
                : strings.retryJob,
            onPressed: job.retryBlocked
                ? () => ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(strings.retryBlockedByActiveRun)),
                  )
                : onRetry,
            icon: Icon(
              paused ? Icons.play_arrow_rounded : Icons.replay_rounded,
              size: 19,
            ),
          ),
        if (!job.isActive)
          IconButton(
            tooltip: job.retryBlocked
                ? strings.deleteJobBlocked
                : strings.deleteJobEntry,
            onPressed: job.retryBlocked ? null : onDelete,
            icon: const Icon(Icons.delete_outline_rounded, size: 19),
          ),
      ],
    );
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Tooltip(
          message: job.title,
          child: Text(
            job.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          [
            job.progressLabel,
            if (job.errorMessage?.isNotEmpty ?? false) job.errorMessage!,
          ].join('\n'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (job.apiUsage.isNotEmpty || (!job.hasWarnings && reportPath != null))
          TranslationRunDetails(
            jobId: job.id,
            apiUsage: job.apiUsage,
            outputPath: job.outputPath,
            reportPath: reportPath,
            showReviewLink: !job.hasWarnings,
            elapsedMilliseconds: job.elapsedMilliseconds,
            isChinese: strings.isChinese,
            enabled: !job.isActive && !job.retryBlocked,
          ),
        if (job.hasWarnings) ...[
          const SizedBox(height: 5),
          Text(
            job.degradedBlockCount > 0
                ? strings.degradedBlocksWarning(job.degradedBlockCount)
                : strings.warningReviewSummary,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.tertiary),
          ),
          if (onPreviewWarnings != null || reportPath?.isNotEmpty == true)
            Wrap(
              spacing: 8,
              children: [
                if (onPreviewWarnings != null)
                  TextButton.icon(
                    onPressed: onPreviewWarnings,
                    icon: const Icon(
                      Icons.chrome_reader_mode_outlined,
                      size: 17,
                    ),
                    label: Text(strings.previewTranslationWarnings),
                  ),
                if (reportPath?.isNotEmpty == true)
                  TextButton.icon(
                    onPressed: job.isActive || job.retryBlocked
                        ? null
                        : () => TranslationReviewPage.open(
                            context,
                            jobId: job.id,
                            reportPath: reportPath!,
                            outputPath: job.outputPath,
                            isChinese: strings.isChinese,
                          ),
                    icon: const Icon(Icons.fact_check_outlined, size: 17),
                    label: Text(strings.reviewTranslationWarnings),
                  ),
              ],
            ),
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 17),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth <
              680 * MediaQuery.textScalerOf(context).scale(1)) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                title,
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: status),
                    const SizedBox(width: 8),
                    actions,
                  ],
                ),
              ],
            );
          }
          return Row(
            children: [
              Icon(
                Icons.article_outlined,
                color: scheme.onSurfaceVariant,
                size: 23,
              ),
              const SizedBox(width: 16),
              Expanded(child: title),
              const SizedBox(width: 24),
              SizedBox(width: 210, child: status),
              const SizedBox(width: 12),
              actions,
            ],
          );
        },
      ),
    );
  }
}
