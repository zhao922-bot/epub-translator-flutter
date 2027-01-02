import 'translation_style_profile.dart';
import 'translation_token_usage.dart';

enum TranslationJobStatus {
  idle,
  queued,
  running,

  /// Spine inspection finished; chapters are ready for translation.
  inspected,
  cancelled,
  failed,

  /// Translation finished with an EPUB output, but some blocks fell back.
  completedWithWarnings,

  /// Translation finished and a translated EPUB path is available.
  completed,

  /// The next API request would exceed the book's configured threshold.
  budgetPaused,
}

/// Distinguishes inspection runs from translation runs in history/UI.
enum TranslationJobPhase { inspection, cacheRestoration, translation }

const Object _unset = Object();

class TranslationJob {
  const TranslationJob({
    required this.id,
    required this.inputPath,
    required this.outputPath,
    this.outputSha256,
    required this.status,
    required this.progress,
    this.outputDirectory = '',
    this.runStartedAt = 0,
    this.recordRevision = 0,
    this.phase = TranslationJobPhase.inspection,
    this.currentChapter,
    this.currentBlock,
    this.completedFiles = 0,
    this.totalFiles = 0,
    this.completedBlocks = 0,
    this.totalBlocks = 0,
    this.cachedBlocks = 0,
    this.resumedBlocks = 0,
    this.resumeCheckpointBlocks = 0,
    this.cacheScanScannedBlocks = 0,
    this.cacheScanTotalBlocks = 0,
    this.degradedBlockCount = 0,
    this.warningBlockCount = 0,
    this.apiDegradedBlocks = 0,
    this.errorMessage,
    this.styleProfile = TranslationStyleProfile.empty,
    this.styleProfileConfirmed = false,
    this.styleProfileEnabled,
    this.selectedChapterPaths,
    this.archiveDigest,
    Map<String, Object> apiUsage = const {},
    this.qualityReportPath,
    this.elapsedMilliseconds = 0,
    this.reviewSuggestionCount = 0,
    this.consistencyWarningCount = 0,
    this.unreviewedBlockCount = 0,
  }) : _usageRecord = apiUsage;

  final Map<String, Object> _usageRecord;
  ApiUsage get apiUsage => ApiUsage(_usageRecord);
  final String? qualityReportPath;
  final int elapsedMilliseconds;
  final int reviewSuggestionCount;
  final int consistencyWarningCount;
  final int unreviewedBlockCount;

  final String id;
  final String inputPath;
  final String outputPath;

  /// Null for legacy history and jobs that have not committed. The empty
  /// string marks a committed file whose identity could not be established,
  /// so actions cannot later open a different edition at the same path.
  final String? outputSha256;

  /// Destination directory, independent of the (possibly not yet created) EPUB.
  final String outputDirectory;

  /// Monotonic run timestamp and snapshot revision; zero for legacy history.
  final int runStartedAt;
  final int recordRevision;
  final TranslationJobStatus status;
  final TranslationJobPhase phase;
  final double progress;
  final String? currentChapter;
  final String? currentBlock;
  final int completedFiles;
  final int totalFiles;
  final int completedBlocks;
  final int totalBlocks;
  final int cachedBlocks;
  final int resumedBlocks;
  final int resumeCheckpointBlocks;
  final int cacheScanScannedBlocks;
  final int cacheScanTotalBlocks;
  final int degradedBlockCount;

  /// Unique blocks across fallback, consistency and semantic checks.
  /// Older history entries only recorded the fallback count.
  final int warningBlockCount;
  int get blocksToReview => warningBlockCount > degradedBlockCount
      ? warningBlockCount
      : degradedBlockCount;

  /// Degraded blocks that entered [completedBlocks] without producing a
  /// translation (kept their source text after timeout/unparseable
  /// response/HTTP 413). Unlike [degradedBlockCount] (final-report total),
  /// this is updated live during the run so throughput (speed/ETA) can
  /// exclude them: they must not count as API-translated blocks.
  final int apiDegradedBlocks;
  final String? errorMessage;
  final TranslationStyleProfile styleProfile;
  final bool styleProfileConfirmed;

  /// Null for legacy history entries that predate style-mode persistence.
  final bool? styleProfileEnabled;

  /// Exact translation scope. Null means legacy/unknown, never "all chapters".
  final List<String>? selectedChapterPaths;

  /// The exact source bytes, when available. Older histories omit this field.
  final String? archiveDigest;

  /// True when this job represents a finished translation with an EPUB output.
  bool get hasExportableEpub {
    if (status != TranslationJobStatus.completed &&
        status != TranslationJobStatus.completedWithWarnings) {
      return false;
    }
    if (phase != TranslationJobPhase.translation) {
      return false;
    }
    final String normalized = outputPath.trim().toLowerCase();
    return normalized.endsWith('.epub');
  }

  bool get isBudgetPaused => status == TranslationJobStatus.budgetPaused;

  bool get canResumeTranslation {
    if (isBudgetPaused) return true;
    final bool resumableStatus =
        status == TranslationJobStatus.failed ||
        status == TranslationJobStatus.cancelled ||
        status == TranslationJobStatus.completedWithWarnings;
    return (phase == TranslationJobPhase.translation ||
            phase == TranslationJobPhase.cacheRestoration) &&
        resumableStatus &&
        (cachedBlocks > 0 || resumedBlocks > 0 || completedBlocks > 0);
  }

  factory TranslationJob.fromJson(Map<String, dynamic> json) {
    final String id = _readString(json['id']);
    if (id.isEmpty) {
      throw const FormatException('Translation job id is required.');
    }
    return TranslationJob(
      apiUsage: _readUsage(json['apiUsage']),
      qualityReportPath: _readNullableString(json['qualityReportPath']),
      elapsedMilliseconds: _readNonNegativeInt(json['elapsedMilliseconds']),
      reviewSuggestionCount: _readNonNegativeInt(json['reviewSuggestionCount']),
      consistencyWarningCount: _readNonNegativeInt(
        json['consistencyWarningCount'],
      ),
      unreviewedBlockCount: _readNonNegativeInt(json['unreviewedBlockCount']),
      id: id,
      inputPath: _readString(json['inputPath']),
      outputPath: _readString(json['outputPath']),
      outputSha256: _readNullableString(json['outputSha256']),
      outputDirectory: _readString(json['outputDirectory']),
      runStartedAt: _readNonNegativeInt(json['runStartedAt']),
      recordRevision: _readNonNegativeInt(json['recordRevision']),
      status: _readStatus(json['status']),
      phase: _readPhase(
        json['phase'],
        status: _readStatus(json['status']),
        totalBlocks: _readNonNegativeInt(json['totalBlocks']),
        completedBlocks: _readNonNegativeInt(json['completedBlocks']),
      ),
      progress: _readProgress(json['progress']),
      currentChapter: _readNullableString(json['currentChapter']),
      currentBlock: _readNullableString(json['currentBlock']),
      completedFiles: _readNonNegativeInt(json['completedFiles']),
      totalFiles: _readNonNegativeInt(json['totalFiles']),
      completedBlocks: _readNonNegativeInt(json['completedBlocks']),
      totalBlocks: _readNonNegativeInt(json['totalBlocks']),
      cachedBlocks: _readNonNegativeInt(json['cachedBlocks']),
      resumedBlocks: _readNonNegativeInt(json['resumedBlocks']),
      resumeCheckpointBlocks: _readNonNegativeInt(
        json['resumeCheckpointBlocks'],
      ),
      cacheScanScannedBlocks: _readNonNegativeInt(
        json['cacheScanScannedBlocks'],
      ),
      cacheScanTotalBlocks: _readNonNegativeInt(json['cacheScanTotalBlocks']),
      degradedBlockCount: _readNonNegativeInt(json['degradedBlockCount']),
      warningBlockCount: _readNonNegativeInt(json['warningBlockCount']),
      apiDegradedBlocks: _readNonNegativeInt(json['apiDegradedBlocks']),
      errorMessage: _readNullableString(json['errorMessage']),
      styleProfile: _readStyleProfile(json['styleProfile']),
      styleProfileConfirmed: json['styleProfileConfirmed'] as bool? ?? false,
      styleProfileEnabled: json['styleProfileEnabled'] as bool?,
      selectedChapterPaths: _readChapterPaths(json['selectedChapterPaths']),
      archiveDigest: _readNullableString(json['archiveDigest']),
    );
  }

  TranslationJob copyWith({
    Map<String, Object>? apiUsage,
    Object? qualityReportPath = _unset,
    int? elapsedMilliseconds,
    int? reviewSuggestionCount,
    int? consistencyWarningCount,
    int? unreviewedBlockCount,
    String? id,
    String? inputPath,
    String? outputPath,
    String? outputSha256,
    String? outputDirectory,
    int? runStartedAt,
    int? recordRevision,
    TranslationJobStatus? status,
    TranslationJobPhase? phase,
    double? progress,
    Object? currentChapter = _unset,
    Object? currentBlock = _unset,
    int? completedFiles,
    int? totalFiles,
    int? completedBlocks,
    int? totalBlocks,
    int? cachedBlocks,
    int? resumedBlocks,
    int? resumeCheckpointBlocks,
    int? cacheScanScannedBlocks,
    int? cacheScanTotalBlocks,
    int? degradedBlockCount,
    int? warningBlockCount,
    int? apiDegradedBlocks,
    Object? errorMessage = _unset,
    TranslationStyleProfile? styleProfile,
    bool? styleProfileConfirmed,
    Object? styleProfileEnabled = _unset,
    Object? selectedChapterPaths = _unset,
    Object? archiveDigest = _unset,
  }) {
    return TranslationJob(
      apiUsage: apiUsage ?? this.apiUsage,
      qualityReportPath: identical(qualityReportPath, _unset)
          ? this.qualityReportPath
          : qualityReportPath as String?,
      elapsedMilliseconds: elapsedMilliseconds ?? this.elapsedMilliseconds,
      reviewSuggestionCount:
          reviewSuggestionCount ?? this.reviewSuggestionCount,
      consistencyWarningCount:
          consistencyWarningCount ?? this.consistencyWarningCount,
      unreviewedBlockCount: unreviewedBlockCount ?? this.unreviewedBlockCount,
      id: id ?? this.id,
      inputPath: inputPath ?? this.inputPath,
      outputPath: outputPath ?? this.outputPath,
      outputSha256:
          outputSha256 ??
          (outputPath == null || outputPath == this.outputPath
              ? this.outputSha256
              : null),
      outputDirectory: outputDirectory ?? this.outputDirectory,
      runStartedAt: runStartedAt ?? this.runStartedAt,
      recordRevision: recordRevision ?? this.recordRevision,
      status: status ?? this.status,
      phase: phase ?? this.phase,
      progress: progress ?? this.progress,
      currentChapter: identical(currentChapter, _unset)
          ? this.currentChapter
          : currentChapter as String?,
      currentBlock: identical(currentBlock, _unset)
          ? this.currentBlock
          : currentBlock as String?,
      completedFiles: completedFiles ?? this.completedFiles,
      totalFiles: totalFiles ?? this.totalFiles,
      completedBlocks: completedBlocks ?? this.completedBlocks,
      totalBlocks: totalBlocks ?? this.totalBlocks,
      cachedBlocks: cachedBlocks ?? this.cachedBlocks,
      resumedBlocks: resumedBlocks ?? this.resumedBlocks,
      resumeCheckpointBlocks:
          resumeCheckpointBlocks ?? this.resumeCheckpointBlocks,
      cacheScanScannedBlocks:
          cacheScanScannedBlocks ?? this.cacheScanScannedBlocks,
      cacheScanTotalBlocks: cacheScanTotalBlocks ?? this.cacheScanTotalBlocks,
      degradedBlockCount: degradedBlockCount ?? this.degradedBlockCount,
      warningBlockCount: warningBlockCount ?? this.warningBlockCount,
      apiDegradedBlocks: apiDegradedBlocks ?? this.apiDegradedBlocks,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
      styleProfile: styleProfile ?? this.styleProfile,
      styleProfileConfirmed:
          styleProfileConfirmed ?? this.styleProfileConfirmed,
      styleProfileEnabled: identical(styleProfileEnabled, _unset)
          ? this.styleProfileEnabled
          : styleProfileEnabled as bool?,
      selectedChapterPaths: identical(selectedChapterPaths, _unset)
          ? this.selectedChapterPaths
          : selectedChapterPaths as List<String>?,
      archiveDigest: identical(archiveDigest, _unset)
          ? this.archiveDigest
          : archiveDigest as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (apiUsage.isNotEmpty) 'apiUsage': apiUsage,
      if (qualityReportPath != null) 'qualityReportPath': qualityReportPath,
      'elapsedMilliseconds': elapsedMilliseconds,
      'reviewSuggestionCount': reviewSuggestionCount,
      'consistencyWarningCount': consistencyWarningCount,
      'unreviewedBlockCount': unreviewedBlockCount,
      'id': id,
      'inputPath': inputPath,
      'outputPath': outputPath,
      if (outputSha256 != null) 'outputSha256': outputSha256,
      'outputDirectory': outputDirectory,
      'runStartedAt': runStartedAt,
      'recordRevision': recordRevision,
      'status': status.name,
      'phase': phase.name,
      'progress': progress,
      'currentChapter': currentChapter,
      'currentBlock': currentBlock,
      'completedFiles': completedFiles,
      'totalFiles': totalFiles,
      'completedBlocks': completedBlocks,
      'totalBlocks': totalBlocks,
      'cachedBlocks': cachedBlocks,
      'resumedBlocks': resumedBlocks,
      'resumeCheckpointBlocks': resumeCheckpointBlocks,
      'cacheScanScannedBlocks': cacheScanScannedBlocks,
      'cacheScanTotalBlocks': cacheScanTotalBlocks,
      'degradedBlockCount': degradedBlockCount,
      if (warningBlockCount > 0) 'warningBlockCount': warningBlockCount,
      'apiDegradedBlocks': apiDegradedBlocks,
      'errorMessage': errorMessage,
      if (styleProfileConfirmed) 'styleProfile': styleProfile.toJson(),
      'styleProfileConfirmed': styleProfileConfirmed,
      if (styleProfileEnabled != null)
        'styleProfileEnabled': styleProfileEnabled,
      if (selectedChapterPaths != null)
        'selectedChapterPaths': selectedChapterPaths,
      if (archiveDigest != null) 'archiveDigest': archiveDigest,
    };
  }
}

List<String>? _readChapterPaths(Object? value) {
  if (value is! List || value.any((item) => item is! String || item.isEmpty)) {
    return null;
  }
  return List<String>.unmodifiable(value.cast<String>().toSet());
}

TranslationStyleProfile _readStyleProfile(Object? value) {
  if (value is! Map) {
    return TranslationStyleProfile.empty;
  }
  return TranslationStyleProfile.fromJson(
    value.map<String, Object?>(
      (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
    ),
  );
}

String _readString(Object? value) => value is String ? value : '';

String? _readNullableString(Object? value) => value is String ? value : null;

int _readNonNegativeInt(Object? value) {
  final int? parsed = switch (value) {
    int value => value,
    double value when value.isFinite => value.round(),
    String value => int.tryParse(value),
    _ => null,
  };
  if (parsed == null || parsed < 0) {
    return 0;
  }
  return parsed;
}

double _readProgress(Object? value) {
  final double? parsed = switch (value) {
    int value => value.toDouble(),
    double value => value,
    String value => double.tryParse(value),
    _ => null,
  };
  if (parsed == null || !parsed.isFinite) {
    return 0;
  }
  return parsed.clamp(0, 1);
}

TranslationJobStatus _readStatus(Object? value) {
  if (value is String) {
    for (final TranslationJobStatus status in TranslationJobStatus.values) {
      if (status.name == value) {
        return status;
      }
    }
  }
  return TranslationJobStatus.idle;
}

TranslationJobPhase _readPhase(
  Object? value, {
  required TranslationJobStatus status,
  required int totalBlocks,
  required int completedBlocks,
}) {
  if (value is String) {
    for (final TranslationJobPhase phase in TranslationJobPhase.values) {
      if (phase.name == value) {
        return phase;
      }
    }
  }
  // Legacy history: completed with .epub path => translation.
  if (status == TranslationJobStatus.completed ||
      status == TranslationJobStatus.completedWithWarnings) {
    return TranslationJobPhase.translation;
  }
  if (status == TranslationJobStatus.inspected) {
    return TranslationJobPhase.inspection;
  }
  // Only legacy records without a recognized phase need this heuristic.
  // A known inspection phase can also have indexed blocks and must win.
  if (totalBlocks > 0 || completedBlocks > 0) {
    return TranslationJobPhase.translation;
  }
  return TranslationJobPhase.inspection;
}

// History stores counters only, never arbitrary response data or credentials.
Map<String, Object> _readUsage(Object? value, {bool includeCumulative = true}) {
  if (value is! Map) return const {};
  const counters = [
    'requests',
    'errors',
    'promptTokens',
    'completionTokens',
    'elapsedMs',
    'usageReportedRequests',
    'reasoningTokens',
    'reasoningReportedRequests',
    'cachedPromptTokens',
    'promptCacheReportedRequests',
    'totalUsageReportedRequests',
    'reportedTotalTokens',
    'chargedTokensEstimate',
    'priorChargedTokensEstimate',
    'estimatedUnreportedTokens',
    'maxBookTokens',
    'nextRequestEstimatedTokens',
  ];
  const kinds = [
    'styleProfile',
    'initialBookMemory',
    'chapterMemory',
    'chapterMemoryBatch',
    'entityGlossary',
    'translation',
    'bodyRepair',
    'footnoteTranslation',
    'protectedSlots',
    'semanticReview',
    'semanticVerification',
    'semanticSourceAnalysis',
    'semanticDraftAnalysis',
    'semanticReviewRepair',
    'semanticEquivalence',
    'bookTitle',
    'probe',
  ];
  return {
    if (includeCumulative && value['batchBudgetPaused'] == true)
      'batchBudgetPaused': true,
    if (includeCumulative && value['cumulativeUsage'] is Map)
      'cumulativeUsage': _readUsage(
        value['cumulativeUsage'],
        includeCumulative: false,
      ),
    for (final key in counters)
      if (value.containsKey(key)) key: _readNonNegativeInt(value[key]),
    for (final key in [
      'byKind',
      'elapsedMsByKind',
      'promptTokensByKind',
      'finishReasons',
      'completionTokensByKind',
      'chargedTokensEstimateByKind',
      'priorChargedTokensEstimateByKind',
    ])
      if (value[key] is Map)
        key: <String, int>{
          for (final kind
              in key == 'finishReasons'
                  ? const [
                      'omitted',
                      'stop',
                      'eos_token',
                      'length',
                      'content_filter',
                      'tool_calls',
                      'function_call',
                      'unsupported',
                    ]
                  : kinds)
            if ((value[key] as Map).containsKey(kind))
              kind: _readNonNegativeInt((value[key] as Map)[kind]),
        },
  };
}
