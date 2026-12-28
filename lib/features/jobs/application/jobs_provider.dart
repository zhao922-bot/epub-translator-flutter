import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../shared/localization/app_strings.dart';
import '../../translation/application/translation_dashboard_controller.dart';
import '../../translation/domain/models/translation_job.dart';
import '../domain/models/job_summary.dart';

final jobsProvider = Provider<List<JobSummary>>((ref) {
  // Only the fields the job list actually renders are selected: a plain
  // watch of the whole dashboard state rebuilt this page on every log tick.
  final (
    :TranslationJob? job,
    :List<TranslationJob> jobHistory,
    :bool isRunActive,
    :bool isPaused,
  ) = ref.watch(
    translationDashboardProvider.select(
      (TranslationDashboardState dashboard) => (
        job: dashboard.job,
        jobHistory: dashboard.jobHistory,
        isRunActive: dashboard.isRunActive,
        isPaused: dashboard.isPaused,
      ),
    ),
  );
  final AppStrings strings = ref.watch(appStringsProvider);
  final controller = ref.watch(translationDashboardProvider.notifier);
  // A finished book can stay open on the dashboard after its history row
  // is removed. Only live runs may appear before they have a saved entry.
  final currentJob =
      job != null &&
          (job.status == TranslationJobStatus.queued ||
              job.status == TranslationJobStatus.running ||
              jobHistory.any((entry) => entry.id == job.id))
      ? job
      : null;
  final Set<String> includedIds = <String>{};
  final List<TranslationJob> jobs = <TranslationJob>[
    ?currentJob,
    ...jobHistory.where((TranslationJob job) {
      if (currentJob != null && job.id == currentJob.id) {
        return false;
      }
      return includedIds.add(job.id);
    }),
  ];

  return jobs
      .map(
        (TranslationJob job) => JobSummary(
          id: job.id,
          apiUsage: job.apiUsage,
          qualityReportPath: job.qualityReportPath,
          elapsedMilliseconds: job.elapsedMilliseconds,
          title: path.basename(job.inputPath),
          isInspection: job.phase == TranslationJobPhase.inspection,
          inputPath: job.inputPath,
          outputDirectory: job.outputDirectory,
          status: job.status,
          phaseLabel: isPaused && currentJob?.id == job.id
              ? strings.pausedRun
              : controller.interruptedOnRestart(job)
              ? job.phase == TranslationJobPhase.inspection
                    ? strings.jobStatusInspectionInterrupted
                    : strings.jobStatusTranslationInterrupted
              : '',
          progressLabel: _progressLabel(job, strings),
          outputPath: job.outputPath,
          errorMessage: controller.interruptedOnRestart(job)
              ? strings.jobInterruptedOnRestart
              : job.errorMessage,
          isActive:
              job.status == TranslationJobStatus.queued ||
              job.status == TranslationJobStatus.running,
          canOpenOutput: job.hasExportableEpub,
          canRetry:
              job.isBudgetPaused ||
              job.status == TranslationJobStatus.failed ||
              job.status == TranslationJobStatus.cancelled ||
              job.status == TranslationJobStatus.completedWithWarnings,
          // While a run is active the controller's _retryJob only appends a
          // log line the Jobs page never shows; surface it here instead.
          retryBlocked: isRunActive,
          canResume: job.canResumeTranslation,
          degradedBlockCount: job.degradedBlockCount,
        ),
      )
      .toList(growable: false);
});

String _progressLabel(TranslationJob job, AppStrings strings) {
  if (job.hasExportableEpub && job.blocksToReview > 0) {
    return strings.processedBlocks(job.completedBlocks, job.blocksToReview);
  }
  if (job.status == TranslationJobStatus.inspected) {
    return strings.inspectedContents(job.totalFiles, job.totalBlocks);
  }
  if (job.totalBlocks > 0) {
    return strings.jobProgressBlocks(job.completedBlocks, job.totalBlocks);
  }
  if (job.totalFiles > 0) {
    return strings.jobProgressChapters(job.completedFiles, job.totalFiles);
  }
  final int percent = (job.progress * 100).round().clamp(0, 100);
  return strings.jobProgressPercent(percent);
}
