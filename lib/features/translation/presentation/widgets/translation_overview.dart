import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/book_budget_strings.dart';
import '../../../../shared/platform/platform_utils.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../domain/models/model_pricing.dart';
import '../../domain/models/translation_job.dart';
import '../../domain/models/translation_run_estimate.dart';
import '../../domain/models/translation_token_usage.dart';
import '../pages/translation_review_page.dart';
import '../workbench_strings.dart';
import 'translation_run_details.dart';
import 'translation_runtime_progress.dart';

class TranslationOverview extends StatelessWidget {
  const TranslationOverview({
    super.key,
    required this.strings,
    required this.job,
    required this.onExportPressed,
    required this.onSaveToDownloadsPressed,
    required this.canTranslate,
    this.estimate,
    this.isPaused = false,
    this.pricing,
    this.maxBookTokens = 0,
    this.onResumeBudgetPaused,
    this.onPreviewWarnings,
    this.onCancelPressed,
    this.canCancel = false,
    // H2: while a save/share is in flight the controller sets these so the
    // buttons render disabled (greyed out, onPressed null), preventing
    // double-tap duplicate files. Defaults keep existing callers working.
    this.isSaving = false,
    this.isSharing = false,
    this.savedDownload,
    this.onOpenDownload,
    this.actionableErrorTitle,
    this.actionableErrorBody,
    this.actionableErrorActionLabel,
    this.onActionableErrorPressed,
    this.onDismissActionableError,
  });

  final AppStrings strings;
  final TranslationJob? job;
  final VoidCallback onExportPressed;
  final VoidCallback onSaveToDownloadsPressed;
  final bool canTranslate;
  final bool isSaving;
  final bool isSharing;
  final String? savedDownload;
  final VoidCallback? onOpenDownload;
  final TranslationRunEstimate? estimate;
  final bool isPaused;
  final ModelPricing? pricing;
  final int maxBookTokens;
  final VoidCallback? onResumeBudgetPaused;
  final VoidCallback? onPreviewWarnings;
  final VoidCallback? onCancelPressed;
  final bool canCancel;
  final String? actionableErrorTitle;
  final String? actionableErrorBody;
  final String? actionableErrorActionLabel;
  final VoidCallback? onActionableErrorPressed;
  final VoidCallback? onDismissActionableError;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TranslationJobStatus status =
        job?.status ?? TranslationJobStatus.idle;
    final bool canExport = job?.hasExportableEpub ?? false;
    final bool liveRun =
        job != null &&
        job!.phase != TranslationJobPhase.inspection &&
        (status == TranslationJobStatus.running ||
            status == TranslationJobStatus.queued);
    final bool manuallyPaused = liveRun && isPaused;
    final usage = TranslationTokenUsage(job?.apiUsage ?? const {});
    final bool hasWarnings =
        status == TranslationJobStatus.completedWithWarnings;
    final String? reportPath = job?.qualityReportPath;
    final bool inspected = status == TranslationJobStatus.inspected;
    final bool inspecting = job?.phase == TranslationJobPhase.inspection;
    final String statusText = manuallyPaused
        ? strings.pausedRun
        : strings.jobStatusLabel(status);
    final double progress = (job?.progress ?? 0).clamp(0.0, 1.0);
    final int percent = (progress * 100).round();
    final bool restoringCache =
        job?.phase == TranslationJobPhase.cacheRestoration;
    final stopped =
        status == TranslationJobStatus.cancelled &&
        !inspecting &&
        canTranslate &&
        (job?.totalBlocks ?? 0) > 0;
    final String? progressTitle;
    if (inspected) {
      progressTitle = strings.inspectedContents(
        job!.totalFiles,
        job!.totalBlocks,
      );
    } else if (stopped) {
      progressTitle = strings.isChinese
          ? '可先检查本地缓存，再继续翻译。'
          : 'Check local cache before continuing to see what can be reused.';
    } else if (canExport) {
      progressTitle = strings.processedBlocks(
        job!.completedBlocks,
        job!.blocksToReview,
      );
    } else {
      progressTitle = restoringCache
          ? strings.cacheRestorationTitle
          : job?.currentChapter;
    }

    return SectionCard(
      title: inspected ? strings.jobStatusLabel(status) : strings.runOverview,
      icon: inspected ? Icons.menu_book_outlined : Icons.timeline_rounded,
      variant: SectionCardVariant.standard,
      trailing: canCancel
          ? FilledButton.tonalIcon(
              onPressed: onCancelPressed,
              icon: const Icon(Icons.stop_circle_outlined, size: 18),
              label: Text(strings.cancelRun),
            )
          : canExport
          ? FilledButton.tonalIcon(
              // H2: null onPressed renders the button disabled while a
              // share is in flight.
              onPressed: isSharing ? null : onExportPressed,
              icon: Icon(
                PlatformUtils.isAndroid
                    ? Icons.ios_share_rounded
                    : Icons.open_in_new_rounded,
                size: 18,
              ),
              label: Text(
                PlatformUtils.isAndroid ? strings.shareEpub : strings.openEpub,
              ),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (actionableErrorTitle != null &&
              actionableErrorBody != null) ...<Widget>[
            _ActionableErrorBanner(
              title: actionableErrorTitle!,
              body: actionableErrorBody!,
              actionLabel: actionableErrorActionLabel,
              onAction: onActionableErrorPressed,
              onDismiss: onDismissActionableError,
              okLabel: strings.dialogOk,
            ),
            const SizedBox(height: 12),
          ],
          if (!inspected)
            Row(
              children: <Widget>[
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: _StatusPill(status: status, label: statusText),
                  ),
                ),
                if (!canExport) const SizedBox(width: 12),
                if (!canExport)
                  Text(
                    '$percent%',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
          if (progressTitle?.isNotEmpty == true) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              progressTitle!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              maxLines: canExport || inspected || stopped ? null : 1,
              overflow: canExport || inspected || stopped
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
            ),
          ],
          if (!inspected && !canExport) ...[
            const SizedBox(height: 12),
            Semantics(
              label: inspecting
                  ? strings.inspectionProgressSemantics(percent)
                  : strings.translationProgressSemantics(percent),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(value: progress, minHeight: 8),
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (canExport) ...<Widget>[
            Semantics(
              liveRegion: savedDownload != null,
              child: Row(
                children: <Widget>[
                  Icon(
                    hasWarnings
                        ? Icons.warning_amber_rounded
                        : Icons.check_circle_rounded,
                    size: 18,
                    color: hasWarnings ? scheme.tertiary : scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      savedDownload == null
                          ? path.basename(job!.outputPath)
                          : savedDownload!.startsWith('content://')
                          ? strings.savedInDownloads
                          : '${strings.savedInDownloads} · ${path.basename(savedDownload!)}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: savedDownload == null ? 2 : null,
                      overflow: savedDownload == null
                          ? TextOverflow.ellipsis
                          : TextOverflow.visible,
                    ),
                  ),
                ],
              ),
            ),
            if (PlatformUtils.isAndroid || savedDownload != null)
              Wrap(
                spacing: 8,
                children: [
                  if (savedDownload != null)
                    TextButton.icon(
                      key: const ValueKey('open-downloaded-epub'),
                      onPressed: isSaving || isSharing ? null : onOpenDownload,
                      icon: const Icon(Icons.open_in_new, size: 17),
                      label: Text(strings.openOutput),
                    ),
                  TextButton(
                    // H2: null onPressed renders the button disabled while
                    // a save is in flight.
                    onPressed: isSaving ? null : onSaveToDownloadsPressed,
                    child: Text(
                      savedDownload == null
                          ? strings.saveToDownloads
                          : strings.saveAnotherCopy,
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 12),
          ],
          if (job?.isBudgetPaused == true) ...<Widget>[
            Semantics(
              liveRegion: true,
              child: Text(
                job?.apiUsage['batchBudgetPaused'] == true
                    ? (strings.isChinese
                          ? '队列剩余额度不足，请在批量翻译中调整队列上限。'
                          : 'Insufficient queue budget. Adjust the limit under Batch translation.')
                    : strings.budgetPausedBody,
              ),
            ),
            if (onResumeBudgetPaused != null)
              FilledButton.tonalIcon(
                onPressed: onResumeBudgetPaused,
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(strings.adjustBudgetAndResume),
              ),
            const SizedBox(height: 8),
          ],
          if (hasWarnings) ...<Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.warning_amber_rounded,
                  size: 18,
                  color: scheme.tertiary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    job!.degradedBlockCount > 0
                        ? strings.degradedBlocksWarning(job!.degradedBlockCount)
                        : strings.warningReviewSummary,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onTertiaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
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
                      onPressed: canExport && !canCancel
                          ? () => TranslationReviewPage.open(
                              context,
                              jobId: job!.id,
                              reportPath: reportPath!,
                              outputPath: job!.outputPath,
                              isChinese: strings.isChinese,
                            )
                          : null,
                      icon: const Icon(Icons.fact_check_outlined, size: 17),
                      label: Text(strings.reviewTranslationWarnings),
                    ),
                ],
              ),
            const SizedBox(height: 12),
          ],
          if (restoringCache) ...<Widget>[
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: <Widget>[
                _MetaText(
                  strings.resumeCheckpointSummary(
                    job!.resumeCheckpointBlocks,
                    job!.totalBlocks,
                  ),
                ),
                _MetaText(
                  strings.cacheScanSummary(
                    job!.cacheScanScannedBlocks,
                    job!.cacheScanTotalBlocks,
                  ),
                ),
                _MetaText(strings.verifiedCacheSummary(job!.cachedBlocks)),
              ],
            ),
            const SizedBox(height: 12),
          ],
          if (liveRun)
            TranslationRuntimeProgress(
              key: ValueKey((job!.id, job!.runStartedAt)),
              job: job!,
              strings: strings,
              estimate: estimate,
              isPaused: manuallyPaused,
              pricing: pricing,
              maxBookTokens: maxBookTokens,
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: <Widget>[
                if (!canExport &&
                    !inspecting &&
                    !restoringCache &&
                    (job?.totalBlocks ?? 0) > 0)
                  _MetaText(
                    '${strings.blocksLabel}: ${job!.completedBlocks}/${job!.totalBlocks}',
                  ),
                if (job?.phase == TranslationJobPhase.translation &&
                    (job?.cachedBlocks ?? 0) > 0)
                  _MetaText(strings.verifiedCacheSummary(job!.cachedBlocks)),
                if (estimate case final TranslationRunEstimate e
                    when e.hasSelection && !canExport)
                  _MetaText(
                    strings.approximateEstimateSummary(
                      e.estimatedApiBatches,
                      e.estimatedInputTokens,
                    ),
                  ),
                if (estimate case final TranslationRunEstimate e
                    when e.hasSelection && e.bookTokensHigh > 0 && !canExport)
                  _MetaText(
                    strings.estimatedBookTokenRange(
                      e.bookTokensLow,
                      e.bookTokensHigh,
                      usesObservedUsage: e.hasObservedBookUsage,
                    ),
                  ),
                if (maxBookTokens > 0 && !canExport && usage.maxBookTokens == 0)
                  _MetaText(strings.bookBudgetThreshold(maxBookTokens)),
              ],
            ),
          if (job?.currentBlock?.isNotEmpty == true) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              strings.overviewBody(currentBlock: job!.currentBlock),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (!liveRun &&
              job != null &&
              (job!.apiUsage.isNotEmpty || job!.qualityReportPath != null))
            TranslationRunDetails(
              jobId: job!.id,
              apiUsage: job!.apiUsage,
              outputPath: job!.outputPath,
              reportPath: job!.qualityReportPath,
              showReviewLink: !hasWarnings,
              elapsedMilliseconds: job!.elapsedMilliseconds,
              isChinese: strings.isChinese,
              enabled: canExport && !canCancel,
            ),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status, required this.label});

  final TranslationJobStatus status;
  final String label;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final (Color bg, Color fg) = switch (status) {
      TranslationJobStatus.completed => (
        scheme.secondary.withValues(alpha: 0.12),
        scheme.secondary,
      ),
      TranslationJobStatus.completedWithWarnings ||
      TranslationJobStatus.budgetPaused => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
      TranslationJobStatus.failed => (
        scheme.error.withValues(alpha: 0.12),
        scheme.error,
      ),
      TranslationJobStatus.running || TranslationJobStatus.queued => (
        scheme.primary.withValues(alpha: 0.10),
        scheme.primary,
      ),
      _ => (scheme.surfaceContainer, scheme.onSurfaceVariant),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: fg,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _MetaText extends StatelessWidget {
  const _MetaText(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Text(
      label,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: scheme.onSurfaceVariant,
        fontWeight: FontWeight.w500,
      ),
    );
  }
}

class _ActionableErrorBanner extends StatelessWidget {
  const _ActionableErrorBanner({
    required this.title,
    required this.body,
    this.actionLabel,
    this.onAction,
    this.onDismiss,
    required this.okLabel,
  });

  final String title;
  final String body;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback? onDismiss;
  final String okLabel;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              title,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: scheme.onErrorContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              body,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: <Widget>[
                if (actionLabel != null && onAction != null)
                  FilledButton.tonal(
                    onPressed: onAction,
                    child: Text(actionLabel!),
                  ),
                if (onDismiss != null)
                  TextButton(onPressed: onDismiss, child: Text(okLabel)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
