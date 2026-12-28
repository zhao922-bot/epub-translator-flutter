import 'dart:math';

import '../domain/models/inspected_chapter.dart';
import '../domain/models/translation_config.dart';
import '../domain/models/translation_job.dart';
import '../domain/models/translation_run_estimate.dart';

/// Memoizes the static source-derived portion of [TranslationRunEstimate] so
/// progress ticks and source releases avoid re-scanning unchanged chapters.
class DashboardEstimateMemoizer {
  List<InspectedChapter>? _staticChaptersKey;
  int _staticChunkSizeKey = -1;
  TranslationRunEstimate? _staticCache;
  List<ChapterEstimate?> _chapterEstimates = const [];
  // A partial release prevents a fresh replan from the surviving sources.
  bool _hasReleasedSources = false;
  // Scale from the original plan to avoid compounding ceil() rounding when
  // the chunk size changes repeatedly after source release.
  int _anchorChunkSize = -1;
  int _anchorBatches = -1;

  TranslationRunEstimate? get staticCache => _staticCache;

  void reset() {
    _staticChaptersKey = null;
    _staticChunkSizeKey = -1;
    _staticCache = null;
    _chapterEstimates = const [];
    _hasReleasedSources = false;
    _anchorChunkSize = -1;
    _anchorBatches = -1;
  }

  void markChapterSourcesReleased({
    required List<InspectedChapter> previousChapters,
    required List<InspectedChapter> updatedChapters,
    required bool chapterWasIncluded,
  }) {
    if (identical(previousChapters, _staticChaptersKey)) {
      _staticChaptersKey = updatedChapters;
      _chapterEstimates = const [];
      if (chapterWasIncluded) {
        _hasReleasedSources = true;
      }
    }
  }

  void adoptUpdatedChapters(List<InspectedChapter> chapters) {
    _staticChaptersKey = chapters;
    _chapterEstimates = const [];
  }

  // Toggling selection copies chapter wrappers but shares immutable sources.
  // Invalidate a slot if anything used by the planners changed. Never retain
  // old block lists separately once the controller releases chapter sources.
  List<ChapterEstimate?> _summariesFor(
    List<InspectedChapter> chapters,
    int chunkSize,
    List<ChapterEstimate> initial,
  ) {
    final previous = _staticChaptersKey;
    return List.generate(chapters.length, (i) {
      final chapter = chapters[i];
      if (initial.length == chapters.length &&
          initial[i].chunkSize == chunkSize) {
        return initial[i];
      }
      if (previous != null &&
          i < previous.length &&
          i < _chapterEstimates.length) {
        final old = previous[i];
        final cached = _chapterEstimates[i];
        if (cached != null &&
            cached.chunkSize == chunkSize &&
            identical(old.blocks, chapter.blocks) &&
            old.path == chapter.path &&
            old.title == chapter.title &&
            identical(old.originalHtml, chapter.originalHtml)) {
          return cached;
        }
      }
      return chapter.includeInTranslation && chapter.blocks.isNotEmpty
          ? ChapterEstimate.measure(chapter, chunkSize)
          : null;
    }, growable: false);
  }

  TranslationRunEstimate? build({
    required List<InspectedChapter> sourceChapters,
    required List<InspectedChapter> stateChapters,
    required TranslationConfig config,
    required TranslationJob? job,
    required Duration? elapsed,
    List<ChapterEstimate> initialEstimates = const [],
  }) {
    if (sourceChapters.isEmpty) {
      return null;
    }
    final int chunkSize = config.chunkSize;
    TranslationRunEstimate? staticPart = _staticCache;
    if (!identical(sourceChapters, _staticChaptersKey) ||
        chunkSize != _staticChunkSizeKey ||
        staticPart == null) {
      final List<InspectedChapter> selectedChapters = sourceChapters
          .where((chapter) => chapter.includeInTranslation)
          .toList();
      // Unselected sources do not determine whether the selected chapters can
      // be replanned. For an empty selection, consult the last plan's sources.
      final List<InspectedChapter> releaseCheckChapters =
          selectedChapters.isNotEmpty
          ? selectedChapters
          : (_staticChaptersKey ?? sourceChapters);
      final bool sourcesReleased =
          (identical(sourceChapters, _staticChaptersKey) &&
              _hasReleasedSources) ||
          (releaseCheckChapters.isNotEmpty &&
              !releaseCheckChapters.any(
                (chapter) =>
                    chapter.blocks.any((block) => block.sourceText.isNotEmpty),
              ));
      // A selection change after source release advances only the memo keys
      // because the underlying text is no longer available to replan.
      if (sourcesReleased && staticPart != null) {
        _chapterEstimates = const [];
        if (identical(sourceChapters, _staticChaptersKey)) {
          if (_anchorBatches < 0) {
            _anchorChunkSize = _staticChunkSizeKey;
            _anchorBatches = staticPart.estimatedApiBatches;
          }
          final int batches = max(
            1,
            (_anchorBatches * _anchorChunkSize / chunkSize).ceil(),
          );
          staticPart = TranslationRunEstimate(
            selectedChapters: staticPart.selectedChapters,
            totalBlocks: staticPart.totalBlocks,
            estimatedSourceChars: staticPart.estimatedSourceChars,
            estimatedInputTokens: staticPart.estimatedInputTokens,
            estimatedApiBatches: batches,
          );
        }
      } else {
        _chapterEstimates = _summariesFor(
          sourceChapters,
          chunkSize,
          initialEstimates,
        );
        staticPart = TranslationRunEstimate.staticPart(
          sourceChapters,
          chunkSize: chunkSize,
          chapterEstimates: _chapterEstimates,
        );
        _hasReleasedSources = false;
        _anchorChunkSize = chunkSize;
        _anchorBatches = staticPart.estimatedApiBatches;
      }
      _staticChaptersKey = sourceChapters;
      _staticChunkSizeKey = chunkSize;
      _staticCache = staticPart;
    }
    // Changing the chapter list invalidates the prior job's progress and ETA.
    final bool reuseProgress = identical(sourceChapters, stateChapters);
    return staticPart.withProgress(
      completedBlocks: reuseProgress ? job?.completedBlocks ?? 0 : 0,
      totalBlocks: reuseProgress
          ? job?.totalBlocks ?? staticPart.totalBlocks
          : staticPart.totalBlocks,
      elapsed: reuseProgress ? elapsed : null,
      apiTranslatedBlocks: reuseProgress
          ? TranslationRunEstimate.apiTranslatedBlocksForThroughput(job)
          : 0,
      budgetJob: reuseProgress ? job : null,
      maxOutputTokens: config.maxOutputTokens,
      tokenSavingMode: config.tokenSavingMode,
      styleEnabled: config.styleProfileEnabled,
      reviewEnabled: config.semanticQualityCheck,
      reviewBudget: config.maxSemanticReviewTokens,
    );
  }
}
