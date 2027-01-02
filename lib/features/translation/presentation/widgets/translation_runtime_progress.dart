import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/book_budget_strings.dart';
import '../../../../shared/localization/review_strings.dart';
import '../../domain/models/model_pricing.dart';
import '../../domain/models/translation_job.dart';
import '../../domain/models/translation_run_estimate.dart';
import '../../../../shared/localization/translation_progress_strings.dart';

/// Live translation metrics. The parent keys this by job and run start so a
/// retry of the same book starts a fresh observation window.
class TranslationRuntimeProgress extends StatefulWidget {
  const TranslationRuntimeProgress({
    super.key,
    required this.job,
    required this.strings,
    required this.estimate,
    required this.isPaused,
    required this.pricing,
    required this.maxBookTokens,
  });

  final TranslationJob job;
  final AppStrings strings;
  final TranslationRunEstimate? estimate;
  final bool isPaused;
  final ModelPricing? pricing;
  final int maxBookTokens;

  @override
  State<TranslationRuntimeProgress> createState() =>
      _TranslationRuntimeProgressState();
}

class _TranslationRuntimeProgressState
    extends State<TranslationRuntimeProgress> {
  Timer? _timer;
  int _lastUpdate = 0;
  int _sampleTick = 0;
  int _elapsedAtSample = 0;

  int get _tick => _timer?.tick ?? 0;
  int get _elapsed => _elapsedAtSample + _tick - _sampleTick;

  @override
  void initState() {
    super.initState();
    _elapsedAtSample = widget.job.elapsedMilliseconds ~/ 1000;
    if (!widget.isPaused) _startTimer();
  }

  void _startTimer() {
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void didUpdateWidget(TranslationRuntimeProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.job;
    final job = widget.job;
    if (oldWidget.isPaused != widget.isPaused) {
      _elapsedAtSample = _elapsed;
      _timer?.cancel();
      _timer = null;
      _lastUpdate = _sampleTick = 0;
      if (!widget.isPaused) _startTimer();
    }
    // The translator reports stopwatch samples on progress callbacks. A
    // settings rebuild or an identical snapshot must not clear the wait hint.
    if (old.elapsedMilliseconds != job.elapsedMilliseconds) {
      _elapsedAtSample = job.elapsedMilliseconds ~/ 1000;
      _sampleTick = _tick;
    }
    if (old.recordRevision != job.recordRevision ||
        old.elapsedMilliseconds != job.elapsedMilliseconds ||
        old.status != job.status ||
        old.phase != job.phase ||
        old.progress != job.progress ||
        old.completedFiles != job.completedFiles ||
        old.completedBlocks != job.completedBlocks ||
        old.currentChapter != job.currentChapter ||
        old.currentBlock != job.currentBlock ||
        old.cacheScanScannedBlocks != job.cacheScanScannedBlocks ||
        old.cachedBlocks != job.cachedBlocks ||
        old.apiUsage.tokens.requests != job.apiUsage.tokens.requests) {
      _lastUpdate = _tick;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = widget.strings;
    final zh = strings.isChinese;
    final job = widget.job;
    final estimate = widget.estimate;
    final translating = job.phase == TranslationJobPhase.translation;
    final active =
        !widget.isPaused && job.status == TranslationJobStatus.running;
    final quietSeconds = _tick - _lastUpdate;
    final waiting = !widget.isPaused && quietSeconds >= 30;
    final pending = job.totalBlocks > 0
        ? job.completedBlocks < job.totalBlocks
        : job.progress < 1;
    final showRate = translating && active && pending && !waiting;
    final speed = estimate?.blocksPerMinute;
    final usage = job.apiUsage.tokens;
    final limit = usage.maxBookTokens > 0
        ? usage.maxBookTokens
        : widget.maxBookTokens;
    final price = widget.pricing;
    // Preflight prices the cumulative ledger. Here only price this run's
    // provider-reported counters, never estimates for unreported requests.
    final cost = price != null && usage.reportedTokens > 0
        ? price.amount(price.reportedCost(usage))
        : null;

    return DefaultTextStyle.merge(
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w500,
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 6,
        children: [
          if (translating && job.totalFiles > 0)
            Text(
              '${TranslationProgressStrings(zh).completedChapters}: ${job.completedFiles}/${job.totalFiles}',
            ),
          if (translating && job.totalBlocks > 0)
            Text(
              '${strings.blocksLabel}: ${job.completedBlocks}/${job.totalBlocks}',
            ),
          if (translating && job.cachedBlocks > 0)
            Text(strings.verifiedCacheSummary(job.cachedBlocks)),
          if (job.elapsedMilliseconds > 0)
            Text(
              '${TranslationProgressStrings(zh).elapsed}: ${_duration(strings, _elapsed)}',
            ),
          if (showRate && speed != null && speed.isFinite && speed > 0)
            Text(
              '${speed.toStringAsFixed(1)} ${TranslationProgressStrings(zh).blocksPerMinute}',
            ),
          if (showRate && estimate?.estimatedRemaining != null)
            Text('${strings.etaLabel}: ${estimate!.remainingLabel(strings)}'),
          if (usage.requests > 0)
            Text(
              usage.reportedRequests == 0 && usage.reportedTokens == 0
                  ? (TranslationProgressStrings(
                      zh,
                    ).requestsWithoutUsage(usage.requests))
                  : strings.runApiUsage(
                      usage.requests,
                      usage.promptTokens,
                      usage.completionTokens,
                    ),
            ),
          if (cost != null)
            Text(
              [
                TranslationProgressStrings(zh).reportedEstimate,
                cost,
                if (usage.incompleteUsageRequests > 0)
                  TranslationProgressStrings(zh).partialUsage,
              ].join(' · '),
            ),
          if (limit > 0 && usage.accountedTokens > 0)
            Text(strings.bookAccountedTokens(usage.accountedTokens)),
          if (limit > 0) Text(strings.bookBudgetThreshold(limit)),
          if (showRate &&
              estimate != null &&
              estimate.hasObservedBookUsage &&
              estimate.bookTokensHigh > 0)
            Text(
              strings.estimatedBookTokenRange(
                estimate.bookTokensLow,
                estimate.bookTokensHigh,
                usesObservedUsage: true,
              ),
            ),
          if (waiting)
            Text(
              TranslationProgressStrings(
                zh,
              ).progressStalled(_duration(strings, quietSeconds)),
              style: TextStyle(color: theme.colorScheme.tertiary),
            )
          else if (showRate &&
              estimate?.estimatedRemaining == null &&
              job.totalBlocks > 0 &&
              job.completedBlocks == job.cachedBlocks)
            Text(TranslationProgressStrings(zh).firstProgress),
        ],
      ),
    );
  }

  String _duration(AppStrings strings, int seconds) {
    if (seconds < 60) return strings.etaSeconds(seconds);
    final minutes = seconds ~/ 60;
    return seconds % 60 == 0
        ? strings.etaMinutes(minutes)
        : strings.etaMinutesSeconds(minutes, seconds % 60);
  }
}
