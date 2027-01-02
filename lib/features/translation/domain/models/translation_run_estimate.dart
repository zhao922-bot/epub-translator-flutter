import 'dart:math';

import '../../../../shared/localization/app_messages.dart';
import '../planning/footnote_batch_planner.dart';
import '../planning/translation_batch_planner.dart';
import 'inspected_chapter.dart';
import 'translation_job.dart';
import 'translation_token_usage.dart';

class TranslationRunEstimate {
  const TranslationRunEstimate({
    required this.selectedChapters,
    required this.totalBlocks,
    required this.estimatedApiBatches,
    this.completedBlocks = 0,
    this.blocksPerMinute,
    this.estimatedRemaining,
    this.estimatedSourceChars = 0,
    this.estimatedInputTokens = 0,
    this.bookTokensLow = 0,
    this.bookTokensHigh = 0,
    this.hasObservedBookUsage = false,
  });

  final int selectedChapters;
  final int totalBlocks;
  final int estimatedApiBatches;
  final int completedBlocks;
  final double? blocksPerMinute;
  final Duration? estimatedRemaining;

  /// Rough source character volume for cost/load hints.
  final int estimatedSourceChars;

  /// Rough input-token estimate: ~4 chars/token for Latin-ish text, ~1.75
  /// chars/token for CJK (Chinese/Japanese/Korean) text. Still a rough
  /// estimate, but no longer systematically ~2x low for Chinese books.
  final int estimatedInputTokens;
  final int bookTokensLow;
  final int bookTokensHigh;
  final bool hasObservedBookUsage;

  /// CJK Unified Ideographs (+ extensions), Hangul syllables, Hiragana,
  /// Katakana, Bopomofo, CJK symbols/punctuation and fullwidth forms.
  /// Keep the same UTF-16 ranges as the token model. Counting code units
  /// avoids allocating a regular expression match for every CJK character.
  static int _countCjk(String text) {
    int count = 0;
    for (int i = 0; i < text.length; i++) {
      final int c = text.codeUnitAt(i);
      if (c < 0x2e00) continue;
      if (c <= 0x312f ||
          (c >= 0x3400 && c <= 0x4dbf) ||
          (c >= 0x4e00 && c <= 0x9fff) ||
          (c >= 0xac00 && c <= 0xd7af) ||
          (c >= 0xf900 && c <= 0xfaff) ||
          (c >= 0xff00 && c <= 0xffef)) {
        count++;
      }
    }
    return count;
  }

  /// Rough token estimate for [text]: CJK characters count ~1.75
  /// chars/token, everything else ~4 chars/token.
  static int estimateInputTokens(String text) {
    if (text.isEmpty) {
      return 1;
    }
    final int cjkChars = _countCjk(text);
    final int otherChars = text.length - cjkChars;
    return max(1, (cjkChars / 1.75 + otherChars / 4).ceil());
  }

  bool get hasSelection => selectedChapters > 0 && totalBlocks > 0;

  bool get hasRuntimeData => blocksPerMinute != null;

  String get speedLabel {
    final double? speed = blocksPerMinute;
    if (speed == null) {
      return 'Not enough data';
    }
    return '${speed.toStringAsFixed(1)} blocks/min';
  }

  String remainingLabel(AppStrings strings) {
    final Duration? remaining = estimatedRemaining;
    if (remaining == null) {
      return strings.etaCalculating;
    }
    if (remaining.inSeconds <= 0) {
      return strings.etaLessThanOneMinute;
    }
    final int minutes = remaining.inMinutes;
    final int seconds = remaining.inSeconds.remainder(60);
    if (minutes <= 0) {
      return strings.etaSeconds(max(1, seconds));
    }
    return seconds == 0
        ? strings.etaMinutes(minutes)
        : strings.etaMinutesSeconds(minutes, seconds);
  }

  static TranslationRunEstimate fromChapters(
    List<InspectedChapter> chapters, {
    required int chunkSize,
    TranslationJob? job,
    Duration? elapsed,
  }) {
    final TranslationRunEstimate base = staticPart(
      chapters,
      chunkSize: chunkSize,
    );
    return base.withProgress(
      completedBlocks: job?.completedBlocks ?? 0,
      totalBlocks: job?.totalBlocks ?? base.totalBlocks,
      elapsed: elapsed,
      apiTranslatedBlocks: job == null
          ? null
          : apiTranslatedBlocksForThroughput(job),
      budgetJob: job,
    );
  }

  /// Reuse the summaries produced during inspection when available. Indices
  /// correspond to the full spine, including unselected and empty chapters.
  static TranslationRunEstimate staticPart(
    List<InspectedChapter> chapters, {
    required int chunkSize,
    List<ChapterEstimate?> chapterEstimates = const [],
  }) {
    final selected = <InspectedChapter>[];
    final footnotes = <int, List<ExtractedBlock>>{};
    int totalBlocks = 0;
    int sourceChars = 0;
    int inputTokens = 0;
    int batches = 0;
    for (int i = 0; i < chapters.length; i++) {
      final chapter = chapters[i];
      if (!chapter.includeInTranslation || chapter.blocks.isEmpty) continue;
      final cached = chapterEstimates.length == chapters.length
          ? chapterEstimates[i]
          : null;
      final estimate = cached != null && cached.chunkSize == chunkSize
          ? cached
          : ChapterEstimate.measure(chapter, chunkSize);
      totalBlocks += chapter.blocks.length;
      sourceChars += estimate.sourceChars;
      inputTokens += estimate.inputTokens;
      if (estimate.apiBatches == null) {
        footnotes[selected.length] = chapter.blocks;
      } else {
        batches += estimate.apiBatches!;
      }
      selected.add(chapter);
    }
    // Removing a normal chapter can join two runs of notes. Pack those in
    // selection order using the same cross-file rules as real requests.
    if (footnotes.isNotEmpty) {
      batches += const FootnoteBatchPlanner()
          .plan(
            chapters: selected,
            pendingBlocksByChapter: footnotes,
            footnoteClassificationByChapter: {
              for (final i in footnotes.keys) i: true,
            },
            chunkSize: chunkSize,
          )
          .length;
    }
    return TranslationRunEstimate(
      selectedChapters: selected.length,
      totalBlocks: totalBlocks,
      estimatedApiBatches: batches,
      estimatedSourceChars: sourceChars,
      estimatedInputTokens: max(1, inputTokens),
    );
  }

  /// Cheap per-progress-tick refresh: keeps the static fields from [staticPart]
  /// and recomputes only the speed/ETA from [completedBlocks] and [elapsed].
  /// O(1) — safe to call on every progress callback.
  /// [apiTranslatedBlocks] excludes restored cache hits from throughput. When
  /// omitted, throughput retains the legacy completed-block calculation.
  TranslationRunEstimate withProgress({
    required int completedBlocks,
    required int totalBlocks,
    Duration? elapsed,
    int? apiTranslatedBlocks,
    TranslationJob? budgetJob,
    int maxOutputTokens = 8192,
    bool tokenSavingMode = false,
    bool styleEnabled = false,
    bool reviewEnabled = false,
    int reviewBudget = 0,
    bool reserveFullAuxiliary = false,
  }) {
    final int safeCompleted = min(completedBlocks, totalBlocks);
    final double? speed = _blocksPerMinute(
      apiTranslatedBlocks == null
          ? safeCompleted
          : max(0, min(apiTranslatedBlocks, safeCompleted)),
      elapsed,
    );
    final tokenRange = _estimateBookTokens(
      totalBlocks: totalBlocks,
      completedBlocks: safeCompleted,
      usage: TranslationTokenUsage(budgetJob?.apiUsage ?? const {}),
      apiTranslatedBlocks: apiTranslatedBlocks ?? 0,
      maxOutputTokens: maxOutputTokens,
      tokenSavingMode: tokenSavingMode,
      styleEnabled: styleEnabled,
      reviewEnabled: reviewEnabled,
      reviewBudget: reviewBudget,
      reserveFullAuxiliary: reserveFullAuxiliary,
    );
    return TranslationRunEstimate(
      selectedChapters: selectedChapters,
      totalBlocks: totalBlocks,
      estimatedApiBatches: estimatedApiBatches,
      completedBlocks: safeCompleted,
      blocksPerMinute: speed,
      estimatedRemaining: _remainingDuration(
        totalBlocks: totalBlocks,
        completedBlocks: safeCompleted,
        blocksPerMinute: speed,
      ),
      estimatedSourceChars: estimatedSourceChars,
      estimatedInputTokens: estimatedInputTokens,
      bookTokensLow: tokenRange.low,
      bookTokensHigh: tokenRange.high,
      hasObservedBookUsage: tokenRange.observed,
    );
  }

  ({int low, int high, bool observed}) _estimateBookTokens({
    required int totalBlocks,
    required int completedBlocks,
    required TranslationTokenUsage usage,
    required int apiTranslatedBlocks,
    required int maxOutputTokens,
    required bool tokenSavingMode,
    required bool styleEnabled,
    required bool reviewEnabled,
    required int reviewBudget,
    required bool reserveFullAuxiliary,
  }) {
    if (totalBlocks <= 0) return (low: 0, high: 0, observed: false);
    final pending = max(0, totalBlocks - completedBlocks);
    final spent = usage.accountedTokens;
    if (pending == 0 && !reserveFullAuxiliary) {
      return (
        low: spent,
        high: spent + usage.nextRequestTokens,
        observed: spent > 0,
      );
    }

    // Before samples, estimate from source volume, likely prompt overhead, and
    // completion sizes. Full allowance only informs the upper end.
    final batches = max(1, estimatedApiBatches);
    final promptOverhead = tokenSavingMode ? 220 : 550;
    final remainingRatio = pending / totalBlocks;
    final modeledLow =
        ((estimatedInputTokens * 1.5 + batches * promptOverhead) *
                remainingRatio)
            .ceil();
    final modeledHigh =
        ((estimatedInputTokens * 2.8 +
                    batches *
                        (promptOverhead * 2 + min(maxOutputTokens, 1400))) *
                remainingRatio)
            .ceil();

    // Use paid body samples, excluding restored/degraded blocks and spend
    // from previous attempts. Smooth the rate while the sample is small.
    final billedByKind = usage.countsByKind('chargedTokensEstimateByKind');
    final priorByKind = usage.countsByKind('priorChargedTokensEstimateByKind');
    const bodyKinds = {
      'translation',
      'bodyRepair',
      'footnoteTranslation',
      'protectedSlots',
    };
    final observedBody = bodyKinds.fold<int>(
      0,
      (total, key) =>
          total + max(0, (billedByKind[key] ?? 0) - (priorByKind[key] ?? 0)),
    );
    final observed = apiTranslatedBlocks > 0 && observedBody > 0;
    final weight = observed
        ? min(0.9, apiTranslatedBlocks / (12 + apiTranslatedBlocks))
        : 0.0;
    final projected = observed
        ? observedBody * pending / apiTranslatedBlocks
        : 0.0;
    // Cached text can still participate in review and style work.
    final auxiliaryRatio = reserveFullAuxiliary ? 1.0 : remainingRatio;
    final int auxiliaryHigh =
        (styleEnabled
            ? (selectedChapters *
                      auxiliaryRatio *
                      (tokenSavingMode ? 250 : 550))
                  .ceil()
            : 0) +
        (reviewEnabled
            ? min(
                reviewBudget,
                (estimatedInputTokens * auxiliaryRatio * 1.2).ceil(),
              )
            : 0);
    final low =
        spent + (modeledLow * (1 - weight) + projected * 0.85 * weight).ceil();
    final high =
        spent +
        (modeledHigh * (1 - weight) + projected * 1.35 * weight).ceil() +
        auxiliaryHigh;
    return (low: low, high: max(low, high), observed: observed);
  }

  /// API-translated block count eligible for throughput (speed/ETA) on a
  /// progress tick.
  ///
  /// While the cache-restoration scan is incomplete, `completedBlocks` still
  /// holds the unverified checkpoint value while `cachedBlocks` grows from
  /// zero; counting the difference as API work would fabricate throughput
  /// before a single API call (C-11). Blocks that degraded to their source
  /// text never produced a translation and are excluded as well (C-12).
  static int apiTranslatedBlocksForThroughput(TranslationJob? job) {
    if (job == null) return 0;
    if (job.phase == TranslationJobPhase.cacheRestoration &&
        job.cacheScanTotalBlocks > 0 &&
        job.cacheScanScannedBlocks < job.cacheScanTotalBlocks) {
      return 0;
    }
    return max(
      0,
      job.completedBlocks - job.cachedBlocks - job.apiDegradedBlocks,
    );
  }

  static double? _blocksPerMinute(int completedBlocks, Duration? elapsed) {
    if (completedBlocks <= 0 ||
        elapsed == null ||
        elapsed.inMilliseconds <= 0) {
      return null;
    }
    return completedBlocks /
        (elapsed.inMilliseconds / Duration.millisecondsPerMinute);
  }

  static Duration? _remainingDuration({
    required int totalBlocks,
    required int completedBlocks,
    required double? blocksPerMinute,
  }) {
    if (blocksPerMinute == null || blocksPerMinute <= 0) {
      return null;
    }
    final int remainingBlocks = max(0, totalBlocks - completedBlocks);
    final double remainingMinutes = remainingBlocks / blocksPerMinute;
    return Duration(
      milliseconds: (remainingMinutes * Duration.millisecondsPerMinute).round(),
    );
  }
}

/// A source-only summary that can cross the worker boundary without keeping
/// a second reference to the chapter, its markup or its extracted paragraphs.
class ChapterEstimate {
  const ChapterEstimate._({
    required this.chunkSize,
    required this.sourceChars,
    required this.inputTokens,
    required this.apiBatches,
  });

  final int chunkSize;
  final int sourceChars;
  final int inputTokens;

  /// Null for notes, which may share a batch with the next selected chapter.
  final int? apiBatches;

  factory ChapterEstimate.measure(InspectedChapter chapter, int chunkSize) {
    int chars = 0;
    int tokens = 0;
    for (final block in chapter.blocks) {
      chars += block.sourceText.length;
      tokens += TranslationRunEstimate.estimateInputTokens(block.sourceText);
    }
    int? batches;
    if (chapter.blocks.isEmpty) {
      batches = 0;
    } else if (!FootnoteBatchPlanner.isStandaloneFootnoteChapter(chapter)) {
      batches = const TranslationBatchPlanner()
          .plan(
            pendingBlocks: chapter.blocks,
            chunkSize: chunkSize,
            chapterBlocks: chapter.blocks,
            chapterTitle: chapter.title,
          )
          .length;
    }
    return ChapterEstimate._(
      chunkSize: chunkSize,
      sourceChars: chars,
      inputTokens: tokens,
      apiBatches: batches,
    );
  }
}
