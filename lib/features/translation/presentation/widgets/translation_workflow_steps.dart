import 'package:flutter/material.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../domain/models/translation_job.dart';
import '../../../../shared/localization/translation_progress_strings.dart';

/// Minimal step strip: connected dots + one short status label.
///
/// Active run phases take priority over chapter selection status.
class TranslationWorkflowSteps extends StatelessWidget {
  const TranslationWorkflowSteps({
    super.key,
    required this.strings,
    required this.hasInput,
    required this.hasInspectedChapters,
    required this.canTranslate,
    required this.job,
    this.needsStyleReview = false,
    this.generatingStyle = false,
    this.needsApiSetup = false,
    this.paused = false,
    this.resuming = false,
  });

  final AppStrings strings;
  final bool hasInput;
  final bool hasInspectedChapters;
  final bool canTranslate;
  final TranslationJob? job;
  final bool needsStyleReview;
  final bool generatingStyle;
  final bool needsApiSetup;
  final bool paused;
  final bool resuming;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool translationComplete = job?.hasExportableEpub ?? false;
    final TranslationJobStatus? status = job?.status;
    final TranslationJobPhase phase =
        job?.phase ?? TranslationJobPhase.inspection;
    final bool runActive =
        status == TranslationJobStatus.running ||
        status == TranslationJobStatus.queued;

    final int step;
    final String label;
    if (paused && runActive && phase != TranslationJobPhase.inspection) {
      step = 3;
      label = strings.pausedRun;
    } else if (generatingStyle) {
      step = 2;
      label = TranslationProgressStrings(strings.isChinese).analyzingStyle;
    } else if (translationComplete) {
      step = 4;
      label = status == TranslationJobStatus.completedWithWarnings
          ? (TranslationProgressStrings(strings.isChinese).reviewExport)
          : strings.stepExportDone;
    } else if (runActive && phase == TranslationJobPhase.inspection) {
      step = 2;
      label = strings.stepInspecting;
    } else if (runActive && phase == TranslationJobPhase.cacheRestoration) {
      step = 3;
      label = strings.stepRestoringCache;
    } else if (runActive && phase == TranslationJobPhase.translation) {
      step = 3;
      label = strings.stepTranslating;
    } else if (job?.isBudgetPaused == true) {
      step = phase == TranslationJobPhase.inspection ? 2 : 3;
      label = strings.jobStatusLabel(TranslationJobStatus.budgetPaused);
    } else if (hasInspectedChapters && needsStyleReview) {
      step = 2;
      label = TranslationProgressStrings(strings.isChinese).reviewStyle;
    } else if (hasInspectedChapters && canTranslate) {
      step = 3;
      label = needsApiSetup
          ? (TranslationProgressStrings(strings.isChinese).configureApi)
          : resuming || job?.canResumeTranslation == true
          ? (TranslationProgressStrings(strings.isChinese).readyToResume)
          : strings.stepReadyToTranslate;
    } else if (hasInspectedChapters) {
      step = 2;
      label = strings.stepReviewChapters;
    } else if (hasInput) {
      step = 1;
      label = strings.stepReadyToInspect;
    } else {
      step = 1;
      label = strings.stepChooseEpub;
    }

    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
        child: Row(
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (int index = 1; index <= 4; index++)
                  Container(
                    width: 18,
                    height: 3,
                    margin: const EdgeInsets.only(right: 5),
                    color: index <= step
                        ? scheme.primary
                        : scheme.outlineVariant,
                  ),
              ],
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
