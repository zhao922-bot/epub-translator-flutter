import '../../../shared/localization/app_messages.dart';
import '../domain/models/inspected_chapter.dart';
import '../domain/models/translation_config.dart';
import '../domain/models/translation_job.dart';
import '../domain/models/translation_style_profile.dart';
import '../domain/models/translation_token_usage.dart';

/// A checkpoint is a hint until its individual cached translations have
/// passed the source, settings, markup and quality checks for this run.
extension VerifiedTranslationProgress on TranslationJob {
  bool get isTranslationRun =>
      phase == TranslationJobPhase.translation ||
      phase == TranslationJobPhase.cacheRestoration;

  // Inspection has no translation run or revision sequence of its own.
  int get revisionAfterInterruption =>
      isTranslationRun ? recordRevision + 1 : recordRevision;

  int get verifiedBlocks => phase == TranslationJobPhase.cacheRestoration
      ? cachedBlocks
      : completedBlocks;

  TranslationJob withVerifiedProgress() {
    if (phase != TranslationJobPhase.cacheRestoration) return this;
    final verified = totalBlocks <= 0
        ? 0.0
        : (cachedBlocks / totalBlocks).clamp(0.0, 1.0);
    return copyWith(progress: verified);
  }
}

/// Small, immutable description of a translation scope. It never retains the
/// chapter bodies, which the worker can release as a long book progresses.
final class TranslationSelection {
  factory TranslationSelection(List<InspectedChapter> chapters) {
    final paths = <String>[];
    int blocks = 0;
    for (final chapter in chapters) {
      if (!chapter.includeInTranslation) continue;
      paths.add(chapter.path);
      blocks += chapter.blocks.length;
    }
    return TranslationSelection._(
      List.unmodifiable(paths),
      blocks,
      chapters.firstOrNull?.sourceIdentity?.sha256,
    );
  }

  const TranslationSelection._(this.paths, this.blocks, this.archiveDigest);

  final List<String> paths;
  final int blocks;
  final String? archiveDigest;

  /// Reading order determines the context used to translate later chapters.
  bool matchesSavedPaths(List<String> saved) {
    if (saved.length != paths.length) return false;
    for (var i = 0; i < paths.length; i++) {
      if (saved[i] != paths[i]) return false;
    }
    return true;
  }

  /// A saved count alone cannot identify a selection. Older jobs with no
  /// selection retain their provisional hint only, never a charge estimate.
  TranslationJob queuedJob({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required String Function() newId,
    required int runStartedAt,
    TranslationJob? current,
    TranslationJob? previous,
    TranslationStyleProfile style = TranslationStyleProfile.empty,
    bool styleConfirmed = false,
  }) {
    final prior = previous ?? current;
    final match =
        prior != null &&
        prior.inputPath == inputPath &&
        (prior.archiveDigest == null || prior.archiveDigest == archiveDigest) &&
        (prior.selectedChapterPaths == null ||
            matchesSavedPaths(prior.selectedChapterPaths!)) &&
        (!prior.isTranslationRun || prior.totalBlocks == blocks);
    final resumable =
        match &&
        prior.isTranslationRun &&
        (prior.isBudgetPaused ||
            prior.status == TranslationJobStatus.failed ||
            prior.status == TranslationJobStatus.cancelled ||
            prior.status == TranslationJobStatus.completedWithWarnings);
    final checkpoint = resumable ? prior.verifiedBlocks.clamp(0, blocks) : 0;
    final previousUsage = match && prior.selectedChapterPaths != null
        ? prior.apiUsage
        : const <String, Object>{};
    final usage = TranslationTokenUsage(previousUsage);
    final id = resumable && prior.isBudgetPaused
        ? prior.id
        : current != null &&
              current.inputPath == inputPath &&
              (current.status == TranslationJobStatus.inspected ||
                  (current.isBudgetPaused && match))
        ? current.id
        : newId();

    return TranslationJob(
      id: id,
      inputPath: inputPath,
      outputPath: outputDirectory,
      outputDirectory: outputDirectory,
      runStartedAt: runStartedAt,
      status: TranslationJobStatus.queued,
      phase: TranslationJobPhase.cacheRestoration,
      apiUsage: {
        if (usage.accountedTokens > 0) ...{
          'chargedTokensEstimate': usage.accountedTokens,
          'priorChargedTokensEstimate': usage.accountedTokens,
          'cumulativeUsage': usage.cumulative.values,
        },
        if (previousUsage.isNotEmpty || config.maxBookTokens > 0)
          'maxBookTokens': config.maxBookTokens,
      },
      selectedChapterPaths: paths,
      archiveDigest: archiveDigest,
      progress: 0,
      currentChapter: AppStrings(config.uiLanguage).jobStatusRestoringCache,
      totalFiles: paths.length,
      totalBlocks: blocks,
      resumeCheckpointBlocks: checkpoint,
      cacheScanTotalBlocks: blocks,
      styleProfile: style,
      styleProfileConfirmed: styleConfirmed,
      styleProfileEnabled: config.styleProfileEnabled,
    );
  }
}
