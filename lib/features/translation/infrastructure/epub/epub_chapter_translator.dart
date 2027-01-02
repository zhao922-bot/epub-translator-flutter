import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:meta/meta.dart';
import 'package:html/dom.dart' as dom;
import 'package:path/path.dart' as path;

import '../../../../shared/localization/app_messages.dart';
import '../../../../shared/io/atomic_file_writer.dart';
import '../../../../shared/io/cache_key_prefix.dart';
import '../../../../shared/logging/app_logger.dart';
import '../../../../shared/io/windows_long_path_exception.dart';
import '../../../../shared/security/sensitive_text.dart';
import '../../../../shared/text/unicode_prefix.dart';
import '../../domain/models/inspected_chapter.dart';
import '../../domain/models/job_resume_state.dart';
import '../../domain/models/translation_config.dart';
import '../../domain/models/translation_job.dart';
import '../../domain/models/translation_run_result.dart';
import '../../domain/models/translation_style_profile.dart';
import '../../domain/repositories/translation_repository.dart';
import '../../domain/translation_pause.dart';
import '../translation_cache_store.dart';
import '../review_report_files.dart';
import '../translation_quality.dart';
import '../translation_response_guard.dart';
import '../cache_restoration_scanner.dart';
import '../epub_isolate_worker.dart';
import '../epub_output_recovery.dart';
import '../../../../shared/io/file_fingerprint.dart';
import 'epub_repacker.dart';
import 'epub_html_extractor.dart';
import 'chapter_source_restorer.dart';
import 'chapter_source_spool.dart';
import 'epub_source_guard.dart';
import 'xhtml_html_compatibility.dart';
import '../../domain/planning/footnote_batch_planner.dart';
import 'protected_anchor_text_slots.dart';
import '../../domain/planning/epub_semantics.dart';
import 'book_source_index.dart';
import 'book_consistency_repair.dart';
import 'epub_xml_characters.dart';
import 'translation_api_client.dart';
import 'translation_artifact_cache.dart';
import 'translation_consistency_checker.dart';
import 'review_text_patch.dart';
import 'review_evidence_validator.dart';
import 'semantic_source_analysis.dart';
import 'cancellable_fingerprint.dart';
import '../../domain/planning/translation_batch_planner.dart';
import 'translation_book_budget.dart';
import 'translation_progress_persistence.dart';
import 'translation_run_context.dart';
import 'translation_work_queue.dart';
import 'unchanged_prose_check.dart';
import '../../../../shared/localization/translation_report_strings.dart';

part 'epub_book_memory.dart';
part 'epub_translation_strategy.dart';
part 'epub_semantic_reviewer.dart';
part 'epub_semantic_grounding.dart';
part 'epub_response_dom_locker.dart';
part 'epub_translator_paths.dart';
part 'epub_token_saving_strategy.dart';
part 'epub_incremental_cache.dart';
part 'epub_trial.dart';
part 'epub_cache_preflight.dart';
part 'epub_chapter_memory_batch.dart';
part 'epub_translator_session.dart';
part 'epub_translator_chapters.dart';
part 'epub_translator_finalizer.dart';
part 'epub_translator_helpers.dart';

part 'strategy_body.dart';
part 'strategy_single_block.dart';
part 'strategy_footnotes.dart';
part 'strategy_slot_batch.dart';
part 'strategy_single_slot.dart';
part 'strategy_instructions.dart';

part 'book_memory_state.dart';
part 'chapter_memory.dart';
part 'book_memory_checkpoint.dart';
part 'translation_request_budget.dart';

part 'book_memory_sampling.dart';

/// Orchestrates cache, book-memory, batch planning, and API translation.
///
/// ZIP inspect/repack live in [EpubInspector] / [EpubRepacker]. HTTP details in
/// [TranslationApiClient]; batch sizing/context in [TranslationBatchPlanner].
class EpubChapterTranslator {
  /// Revalidate a user-selected suggestion before creating a reviewed EPUB.
  static String validateReviewSuggestion({
    required TranslationConfig config,
    required ExtractedBlock block,
    required String translatedHtml,
  }) => _lockAndValidateTranslatedBlock(
    config: config,
    block: block,
    translatedHtml: translatedHtml,
  );
  EpubChapterTranslator({
    TranslationCacheStore? cacheStore,
    EpubRepacker? repacker,
    TranslationApiClient? apiClient,
    TranslationBatchPlanner? batchPlanner,
    FootnoteBatchPlanner? footnoteBatchPlanner,
    this.longPathsEnabledReader,
  }) : _cacheStore = cacheStore ?? TranslationCacheStore(),
       _repacker = repacker ?? EpubRepacker(),
       _apiClient = apiClient ?? const TranslationApiClient(),
       _batchPlanner = batchPlanner ?? const TranslationBatchPlanner(),
       _footnoteBatchPlanner =
           footnoteBatchPlanner ?? const FootnoteBatchPlanner();

  /// Blocks whose translation could not pass quality checks or whose
  /// API connection/response timed out. They degrade to their last usable
  /// translation (or source HTML when no response arrived) so the whole book
  /// can continue. Recorded so the run report can list them honestly.
  /// Keyed by chapter-scoped degraded key
  /// ([EpubRepacker.degradedKeyForBlock]), not by bare block id: block ids
  /// restart per chapter (`p-1` exists in nearly every chapter), so a bare
  /// id would collide across chapters and mis-mark innocent blocks as
  /// untranslated. (Not keyed by identity either: block instances are copied
  /// around ([ExtractedBlock.copyWith]), so identity checks would silently
  /// miss.)
  TranslationRunContext _run = TranslationRunContext(concurrency: 1);
  TranslationConfig? _rateLimitConfig;
  Set<String> get _degradedBlocks => _run.degradedBlocks;

  /// Degraded blocks counted as completed API work in either pipeline.
  /// Subtracted from the run-local `apiTranslatedBlocks` counter for the
  /// performance report so "translated N blocks" only counts blocks that
  /// actually got translated text.
  ///
  /// The protected-anchor slot sub-pipeline is shared by both: its degrade
  /// points take `apiCounted` from the calling pipeline (main block batches
  /// count every block up front, footnote persistence counts per reference),
  /// so the subtraction stays exact no matter which pipeline degraded.
  int get _apiDegradedBlocks => _run.apiDegradedBlocks;

  /// Records [blockId] of [chapterPath] as degraded. The chapter scope is
  /// required because block ids are only unique within a chapter.
  ///
  /// Pass [apiCounted] when the block will count as completed API work in
  /// `apiTranslatedBlocks`, including footnote-path degrades.
  /// Callers of the shared protected-slot pipeline forward their own
  /// pipeline's value.
  void _markDegradedBlock({
    required String chapterPath,
    required String blockId,
    bool apiCounted = false,
    String? reason,
    bool retainedPartialTranslation = false,
  }) {
    _run.markDegraded(
      chapterPath: chapterPath,
      blockId: blockId,
      apiCounted: apiCounted,
      reason: reason,
      retainedPartialTranslation: retainedPartialTranslation,
    );
  }

  /// Whether [blockId] of [chapterPath] was recorded as degraded.
  bool _isDegradedBlock({
    required String chapterPath,
    required String blockId,
  }) {
    return _degradedBlocks.contains(
      EpubRepacker.degradedKeyForBlock(
        chapterPath: chapterPath,
        blockId: blockId,
      ),
    );
  }

  final TranslationCacheStore _cacheStore;
  final EpubRepacker _repacker;
  final Future<bool?> Function()? longPathsEnabledReader;
  final TranslationApiClient _apiClient;
  _AdaptiveBodyBudget? _adaptiveBodyBudget;
  _AdaptiveBodyBudget _bodyBudget(TranslationConfig config) {
    final current = _adaptiveBodyBudget;
    if (current != null && identical(current.config, config)) return current;
    return _adaptiveBodyBudget = _AdaptiveBodyBudget(config);
  }

  final TranslationBatchPlanner _batchPlanner;
  final FootnoteBatchPlanner _footnoteBatchPlanner;
  late final _EpubBookMemory _memory = _EpubBookMemory(this);
  late final TranslationArtifactCache _artifactCache = TranslationArtifactCache(
    _cacheStore,
  );
  late final _EpubSemanticReviewer _semanticReviewer = _EpubSemanticReviewer(
    this,
  );
  ({String identity, TranslationApiMetrics usage})? _pendingStyleUsage;

  String _styleUsageIdentity(
    TranslationConfig config,
    List<InspectedChapter> chapters,
  ) => TranslationArtifactCache.key(config, 'style-usage', [
    for (final chapter in chapters)
      if (chapter.includeInTranslation)
        [chapter.path, chapter.sourceIdentity?.sha256],
  ]);

  Future<TranslationBookBudget> _openBookBudget(
    TranslationConfig config,
    List<InspectedChapter> chapters,
  ) {
    // Use the exact inspected EPUB revision, independent of translation/cache
    // settings. The chapter evidence is for callers without archive metadata.
    final archive = sourceIdentityForChapters(chapters)?.sha256;
    final identity = [
      config.targetLanguage.trim().toLowerCase(),
      if (archive != null)
        archive
      else
        [
          for (final chapter in chapters)
            [
              chapter.path,
              sha256.convert(utf8.encode(chapter.originalHtml)).toString(),
            ],
        ],
    ];
    final key = sha256.convert(utf8.encode(jsonEncode(identity))).toString();
    return TranslationBookBudget.open(
      file: _cacheStore.bookUsageLedger(key),
      maxTokens: config.maxBookTokens,
      throwIfCancelled: _run.throwIfCancelled,
    );
  }

  late final _EpubTranslationStrategy _strategy = _EpubTranslationStrategy(
    this,
  );

  EpubChapterTranslator _invocation(TranslationRunContext run) {
    final EpubChapterTranslator invocation = EpubChapterTranslator(
      cacheStore: _cacheStore,
      repacker: _repacker,
      apiClient: _apiClient,
      batchPlanner: _batchPlanner,
      footnoteBatchPlanner: _footnoteBatchPlanner,
      longPathsEnabledReader: longPathsEnabledReader,
    );
    invocation._run = run;
    return invocation;
  }

  Future<Response<dynamic>> _postChatCompletions({
    required Dio dio,
    required Map<String, dynamic> data,
    CancelToken? cancelToken,
  }) {
    if (!data.containsKey('max_tokens')) _TranslationRequestBudget.apply(data);
    return _run.requests.run(() async {
      _run.throwIfCancelled();
      if (cancelToken?.isCancelled ?? false) {
        throw const TranslationCancelledException();
      }
      final onMemoryAttempt =
          Zone.current[_memoryAttemptKey] as void Function(Duration)?;
      final stopwatch = onMemoryAttempt == null ? null : (Stopwatch()..start());
      try {
        return await _apiClient.postChatCompletions(
          dio: dio,
          data: data,
          cancelToken: cancelToken ?? _run.cancelToken,
        );
      } catch (error) {
        if (TranslationApiClient.isRateLimitError(error)) {
          final config = _rateLimitConfig ?? TranslationConfig.defaults();
          _run.requests.deferFor(
            _apiClient.sharedRateLimitDelayOverride ??
                TranslationApiClient.retryDelayForError(config, error, 1),
          );
        }
        rethrow;
      } finally {
        if (stopwatch != null) {
          stopwatch.stop();
          onMemoryAttempt!(stopwatch.elapsed);
        }
      }
    }, throwIfCancelled: _run.throwIfCancelled);
  }

  static final Object _memoryAttemptKey = Object();
  static const String _cacheSchemaVersion = 'v17-structure-repair';

  // Quality rules version input/job/block identities as well as checkpoints.
  static const String qualityCacheSchemaVersion =
      'v30-verified-partial-corrections';

  static int htmlBudgetTokensForTest(String html) =>
      _TranslationRequestBudget.estimateTokens(html);

  static ({int fixedTokens, int payloadTokens, int totalTokens})
  requestBudgetForTest(Map<String, dynamic> data) =>
      _TranslationRequestBudget.forRequest(data);

  /// Test-only merge. The [memory] JSON stands in for the in-memory
  /// [_BookMemory] (locks already resolved, e.g. from a checkpoint), so its
  /// locks are trusted; the [chapter] JSON stands in for a model reply, so
  /// model-declared locks are distrusted unless [trustedChapterLocks] is set.
  static Map<String, Object?> mergeBookMemoryForTest(
    Map<String, Object?> memory,
    Map<String, Object?> chapter, {
    bool trustedMemoryLocks = true,
    bool trustedChapterLocks = false,
  }) => _BookMemory.fromJson(memory, trustedLocks: trustedMemoryLocks)
      .mergeChapter(
        _ChapterMemory.fromJson(chapter, trustedLocks: trustedChapterLocks),
      )
      .toJson();

  @visibleForTesting
  static List<String> Function() protectedSlotIdsForTest(ExtractedBlock block) {
    final request = _ProtectedSlotRequest(
      id: block.id,
      block: block,
      template: ProtectedAnchorTextSlots.parse(block.sourceHtml),
      chapterPath: '',
    );
    return () => request.slotIds;
  }

  /// Retains the production checkpoint's cache across saves in a test.
  @visibleForTesting
  static Future<
    Future<void> Function(
      List<({String path, Map<String, Object?> memory})> timeline,
    )
  >
  bookMemoryCheckpointWriterForTest({
    required TranslationCacheStore cacheStore,
    required String jobKey,
    required int chunkSize,
    bool resume = false,
  }) async {
    final checkpoint = _BookMemoryCheckpoint(cacheStore, jobKey, chunkSize);
    if (resume) await checkpoint.load();
    return (List<({String path, Map<String, Object?> memory})> timeline) =>
        checkpoint.save(
          timeline.isEmpty
              ? _BookMemory.fromJson({})
              : _BookMemory.fromJson(timeline.last.memory, trustedLocks: true),
          completedChapterPaths: timeline.map((entry) => entry.path).toSet(),
          timeline: [
            for (final entry in timeline)
              (
                path: entry.path,
                memory: _BookMemory.fromJson(entry.memory, trustedLocks: true),
              ),
          ],
        );
  }

  static Future<void> saveBookMemoryCheckpointForTest({
    required TranslationCacheStore cacheStore,
    required String jobKey,
    required int chunkSize,
    required Map<String, Object?> memory,
    bool trustedLocks = true,
    List<({String path, Map<String, Object?> memory})> timeline = const [],
    String schema = qualityCacheSchemaVersion,
  }) => _BookMemoryCheckpoint(cacheStore, jobKey, chunkSize).save(
    _BookMemory.fromJson(memory, trustedLocks: trustedLocks),
    timeline: [
      for (final entry in timeline)
        (
          path: entry.path,
          memory: _BookMemory.fromJson(
            entry.memory,
            trustedLocks: trustedLocks,
          ),
        ),
    ],
    schema: schema,
  );

  static Future<Map<String, Object?>?> loadBookMemoryCheckpointForTest({
    required TranslationCacheStore cacheStore,
    required String jobKey,
    required int chunkSize,
  }) async => (await _BookMemoryCheckpoint(
    cacheStore,
    jobKey,
    chunkSize,
  ).load())?.memory.toJson();

  static Future<List<Map<String, Object?>>> loadBookMemoryTimelineForTest({
    required TranslationCacheStore cacheStore,
    required String jobKey,
    required int chunkSize,
  }) async => [
    for (final entry
        in (await _BookMemoryCheckpoint(
              cacheStore,
              jobKey,
              chunkSize,
            ).load())?.timeline ??
            const [])
      {'path': entry.path, 'memory': entry.memory.toJson()},
  ];

  /// Mutable selection state for [selectMemorySnapshotForTest] (性能-#38).
  @visibleForTesting
  static MemorySnapshotCursor memorySnapshotCursorForTest() =>
      MemorySnapshotCursor();

  /// Incremental write-cursor decision for the positional memory timeline
  /// (性能-#52). Entries are append-only with strictly increasing positions
  /// — a re-recorded earlier chapter is dropped, never rewritten — so the
  /// write side only needs the high-water mark instead of rescanning the
  /// whole timeline per chapter (O(n^2) total). Exactly equivalent to the
  /// old per-record full scan: an entry is appended iff its position is
  /// non-null and strictly greater than every previously recorded one.
  @visibleForTesting
  static bool shouldRecordMemoryTimelineEntryForTest({
    required int? position,
    required int maxRecordedPosition,
  }) => position != null && position > maxRecordedPosition;

  /// Incremental positional memory snapshot selector (性能-#38).
  ///
  /// Returns the newest timeline entry strictly before [chapterPath]'s
  /// position in [positionByPath], serialized via [serialize], or
  /// [fallback] when there is none. [cursor] holds mutable selection
  /// state across calls; chapters are visited in non-decreasing book order
  /// so each timeline entry is examined once per run (O(n) total, not
  /// O(n²)). A non-monotonic call resyncs via a fresh scan.
  ///
  /// P2-#16: [fallback] must already implement positional snapshot
  /// isolation (null — not live rolling memory — after a checkpoint
  /// restore with a non-empty timeline).
  @visibleForTesting
  static Map<String, Object?>? selectMemorySnapshotForTest({
    required List<({String path, Object memory})> timeline,
    required Map<String, int> positionByPath,
    required String chapterPath,
    required MemorySnapshotCursor cursor,
    required Map<String, Object?> Function(Object memory) serialize,
    required Map<String, Object?>? Function() fallback,
  }) {
    final int? position = positionByPath[chapterPath];
    if (position == null || position <= 0) {
      return fallback();
    }
    if (position < cursor.lastPosition) {
      cursor.index = 0;
      cursor.winner = null;
      cursor.lastPosition = -1;
    }
    cursor.lastPosition = position;
    while (cursor.index < timeline.length) {
      final entry = timeline[cursor.index];
      final int? entryPosition = positionByPath[entry.path];
      if (entryPosition == null) {
        cursor.index++;
        continue;
      }
      if (entryPosition >= position) {
        break;
      }
      cursor.winner = entry.memory;
      cursor.index++;
    }
    final Object? winner = cursor.winner;
    if (winner == null) {
      return fallback();
    }
    return serialize(winner);
  }

  /// P2-#16: snapshot fallback selection. The live rolling memory is only
  /// a safe fallback for a fresh run (or a restore that never recorded a
  /// chapter, where the live memory is still the initial memory). After a
  /// checkpoint restore with a non-empty timeline the live memory may
  /// already contain later chapters, so a chapter with no earlier entry
  /// must not receive the whole live memory (that would leak future
  /// chapters' glossary/plot/summaries).
  /// P2-#9: returning null wholesale also dropped the user-confirmed style
  /// profile (empty memory == empty style). Keep just the style-profile
  /// slice instead: later-chapter memory stays isolated, but the user's
  /// confirmed style choices survive.
  @visibleForTesting
  static Map<String, Object?>? memorySnapshotFallbackForTest({
    required bool hasRestoredMemory,
    required bool timelineIsEmpty,
    required Map<String, Object?>? liveMemory,
  }) {
    if (!hasRestoredMemory || timelineIsEmpty) {
      return liveMemory;
    }
    return _styleProfileOnlyMemory(liveMemory);
  }

  /// The user-confirmed style-profile slice of [liveMemory] (the
  /// `styleProfile`/`styleProfileConfirmed` keys only), or null when there
  /// is nothing to keep. Used by [memorySnapshotFallbackForTest] (P2-#9).
  static Map<String, Object?>? _styleProfileOnlyMemory(
    Map<String, Object?>? liveMemory,
  ) {
    if (liveMemory == null) {
      return null;
    }
    final Map<String, Object?> styleOnly = <String, Object?>{};
    final Object? styleProfile = liveMemory['styleProfile'];
    if (styleProfile != null) {
      styleOnly['styleProfile'] = styleProfile;
    }
    if (liveMemory['styleProfileConfirmed'] == true) {
      styleOnly['styleProfileConfirmed'] = true;
    }
    return styleOnly.isEmpty ? null : styleOnly;
  }

  /// Positional memory snapshot: the newest timeline entry strictly before
  /// [chapterPath] in [orderedPaths] book order, or [fallback] when none
  /// exists. A retranslated earlier chapter thus never sees rolling memory
  /// that already contains later chapters.
  @visibleForTesting
  static Map<String, Object?>? positionalMemorySnapshotForTest({
    required List<Map<String, Object?>> timeline,
    required List<String> orderedPaths,
    required String chapterPath,
    Map<String, Object?>? fallback,
  }) {
    final Map<String, int> positionByPath = <String, int>{};
    for (int i = 0; i < orderedPaths.length; i++) {
      positionByPath.putIfAbsent(orderedPaths[i], () => i);
    }
    final int? position = positionByPath[chapterPath];
    Map<String, Object?>? snapshot;
    if (position != null && position > 0) {
      for (final entry in timeline) {
        final int? entryPosition = positionByPath[entry['path'] as String?];
        final Object? memory = entry['memory'];
        if (entryPosition != null &&
            entryPosition < position &&
            memory is Map<String, Object?>) {
          snapshot = memory;
        }
      }
    }
    return snapshot ?? fallback;
  }

  static Future<InspectedChapter> releaseChapterSourcesForTest(
    InspectedChapter chapter,
    Directory directory,
  ) => ChapterSourceSpool(directory: directory).release(chapter);

  static Future<InspectedChapter> restoreChapterSourcesForTest(
    InspectedChapter chapter,
    Directory directory, {
    bool Function()? isCancelled,
  }) => ChapterSourceSpool(
    directory: directory,
  ).restore(chapter, isCancelled: isCancelled);

  static String chineseSecondPersonInstructionForTest({
    required TranslationConfig config,
    String? normalizedTargetLanguage,
  }) {
    return EpubChapterTranslator()._strategy._chineseSecondPersonInstruction(
      config: config,
      normalizedTargetLanguage: normalizedTargetLanguage,
    );
  }

  /// Test hook for the C-30 combined style fragment (style profile +
  /// terminology gloss + second-person rule), which normalizes the target
  /// language once and reuses the result.
  static String styleInstructionFragmentForTest({
    required TranslationConfig config,
    TranslationStyleProfile? styleProfile,
    bool confirmed = false,
  }) {
    return EpubChapterTranslator()._strategy._styleInstructionFragment(
      config: config,
      styleProfile: styleProfile,
      confirmed: confirmed,
    );
  }

  /// Test hook for the terminology gloss builder, exposing the
  /// pre-normalized language override used by the combined style fragment
  /// (C-30: normalize once, reuse).
  static String terminologyGlossInstructionForTest({
    required TranslationConfig config,
    String? normalizedTargetLanguage,
  }) {
    return EpubChapterTranslator()._strategy._terminologyGlossInstruction(
      config: config,
      normalizedTargetLanguage: normalizedTargetLanguage,
    );
  }

  static bool shouldFallbackBatchDioExceptionForTest(DioException error) {
    return TranslationApiClient.shouldFallbackBatchDioException(error);
  }

  /// Records a chapter's memory timeline entry and persists the checkpoint.
  /// The record MUST precede the persist (A-2): no persist happens after the
  /// run ends, so persisting first would leave the checkpoint lagging one
  /// chapter behind after a cancellation.
  static Future<void> _recordAndPersistChapterMemory({
    required void Function() record,
    required Future<void> Function() persist,
  }) async {
    record();
    await persist();
  }

  /// Test hook for the A-2 ordering contract: [record] must run before
  /// [persist].
  @visibleForTesting
  static Future<void> recordAndPersistChapterMemoryForTest({
    required void Function() record,
    required Future<void> Function() persist,
  }) => _recordAndPersistChapterMemory(record: record, persist: persist);

  /// Selects the memory-timeline entry behind [chapterPath]'s snapshot (the
  /// newest entry strictly before the chapter in book order) and serializes
  /// only that entry via [serialize]. Selecting before serializing keeps the
  /// per-chapter cost O(1) instead of O(timeline length); [fallback] is
  /// returned when no earlier entry exists.
  @visibleForTesting
  static Map<String, Object?>? memorySnapshotForTest({
    required List<({String path, Object? memory})> timeline,
    required Map<String, int> positionByPath,
    required String chapterPath,
    required Map<String, Object?> Function(Object? memory) serialize,
    Map<String, Object?>? fallback,
  }) {
    final int? position = positionByPath[chapterPath];
    Object? winner;
    if (position != null && position > 0) {
      for (final entry in timeline) {
        final int? entryPosition = positionByPath[entry.path];
        if (entryPosition != null && entryPosition < position) {
          winner = entry.memory;
        }
      }
    }
    return winner == null ? fallback : serialize(winner);
  }

  static String sanitizeOutputSuffixForTest(String suffix) {
    return TranslationApiClient.sanitizeOutputSuffix(suffix);
  }

  /// Test-visible core of the run-local `cachePutBestEffort` closure: null
  /// when the write succeeded, or the swallowed error when it failed. The
  /// closure itself adds the warn-once logging on top of this and converts
  /// the result to the bool the write counters consume.
  static Future<Object?> putBlockCacheErrorForTest(
    TranslationCacheStore cacheStore,
    String cacheKey,
    String translatedHtml,
  ) async {
    return TranslationProgressPersistence.putError(
      cacheStore,
      cacheKey,
      translatedHtml,
    );
  }

  static String prepareBlockHtmlForTargetForTest({
    required String sourceHtml,
    required String targetLanguage,
  }) {
    return _prepareBlockHtmlForTarget(
      sourceHtml: sourceHtml,
      targetLanguage: targetLanguage,
    );
  }

  static String blockCacheKeyForTest({
    required TranslationConfig config,
    required ExtractedBlock block,
    required String chapterPath,
    String inputFingerprint = 'test-book',
    TranslationStyleProfile? confirmedStyleProfile,
  }) {
    return EpubChapterTranslator()._blockCacheKey(
      config,
      block,
      chapterPath: chapterPath,
      inputFingerprint: inputFingerprint,
      confirmedStyleProfile: confirmedStyleProfile,
    );
  }

  static String jobKeyForTest({
    required String inputFingerprint,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
  }) {
    return EpubChapterTranslator()._jobKey(
      inputFingerprint: inputFingerprint,
      config: config,
      chapters: chapters,
      confirmedStyleProfile: confirmedStyleProfile,
    );
  }

  static String normalizeInputPathForCacheForTest(String inputPath) {
    return _normalizeInputPathForCache(inputPath);
  }

  static List<Map<String, String>> styleProfileSourceChaptersForTest(
    List<InspectedChapter> chapters,
  ) {
    return _MemorySampling._styleProfileSourceChapters(chapters);
  }

  static bool hasRepresentativeStyleTextForTest(List<ExtractedBlock> blocks) =>
      _MemorySampling._hasRepresentativeStyleText(blocks);

  static Future<List<Map<String, String>>>
  restoredStyleProfileSourceChaptersForTest(
    List<InspectedChapter> chapters, {
    required bool Function() isCancelled,
    void Function(int, int)? onProgress,
  }) => _MemorySampling.restoredStyleProfileSourceChapters(
    chapters,
    isCancelled: isCancelled,
    onProgress: onProgress,
  );

  static String outputFilePathForTest({
    required String inputPath,
    required String outputDirectory,
    required String suffix,
  }) {
    return outputFilePath(
      inputPath: inputPath,
      outputDirectory: outputDirectory,
      suffix: suffix,
    );
  }

  static bool htmlStructureMatchesForTest({
    required String sourceHtml,
    required String translatedHtml,
  }) {
    return _htmlStructureMatches(sourceHtml, translatedHtml);
  }

  static String lockHtmlStructureForTest({
    required String sourceHtml,
    required String translatedHtml,
    Map<String, int>? instrumentation,
  }) {
    return _lockHtmlStructure(
      sourceHtml: sourceHtml,
      translatedHtml: translatedHtml,
      instrumentation: instrumentation,
    );
  }

  static List<Map<String, Object?>> batchPlanForTest({
    required String chapterTitle,
    required int chunkSize,
    required List<ExtractedBlock> pendingBlocks,
    required List<ExtractedBlock> chapterBlocks,
  }) {
    return const TranslationBatchPlanner().planForTest(
      chapterTitle: chapterTitle,
      chunkSize: chunkSize,
      pendingBlocks: pendingBlocks,
      chapterBlocks: chapterBlocks,
    );
  }

  /// Test-only view of the blocks degraded for this translator instance.
  /// Keys are chapter-scoped (see [EpubRepacker.degradedKeyForBlock]); build
  /// the expected key with [degradedKeyForTest].
  Set<String> getDegradedBlockIdsForTest() => _degradedBlocks.toSet();

  /// Builds the chapter-scoped degraded key a test should expect in
  /// [getDegradedBlockIdsForTest].
  static String degradedKeyForTest({
    String chapterPath = '',
    required String blockId,
  }) {
    return EpubRepacker.degradedKeyForBlock(
      chapterPath: chapterPath,
      blockId: blockId,
    );
  }

  /// Test-only view of the reason recorded for a degraded block (the text
  /// shown in the run report's degraded-block sample line), or null when
  /// the block degraded without a reason.
  String? degradedReasonForTest({
    String chapterPath = '',
    required String blockId,
  }) {
    return _run.degradedReasons[degradedKeyForTest(
      chapterPath: chapterPath,
      blockId: blockId,
    )];
  }

  void _beginDegradedTracking({int concurrency = 1}) {
    _run = TranslationRunContext(concurrency: concurrency);
  }

  Future<List<String>> translateBlockBatchForTest({
    required Dio dio,
    required TranslationConfig config,
    required List<ExtractedBlock> blocks,
    String chapterTitle = '',
    String chapterPath = '',
    List<ExtractedBlock> contextBefore = const <ExtractedBlock>[],
    List<ExtractedBlock> contextAfter = const <ExtractedBlock>[],
    Map<String, Object?>? bookMemory,
    Future<void> Function(String id, String html)? onValidated,
  }) {
    _beginDegradedTracking(concurrency: config.maxConcurrent);
    return _strategy.translateBlockBatch(
      dio: dio,
      config: config,
      chapterPath: chapterPath,
      batch: TranslationBlockBatch(
        blocks,
        context: TranslationBatchContext(
          chapterTitle: chapterTitle,
          before: _batchPlanner.contextSnippets(contextBefore),
          after: _batchPlanner.contextSnippets(contextAfter),
          bookMemory: bookMemory,
        ),
      ),
      retryDelayOverride: Duration.zero,
      onValidated: onValidated,
    );
  }

  Future<Map<String, String>> translateFootnoteBatchForTest({
    required Dio dio,
    required TranslationConfig config,
    required List<FootnoteBlockReference> references,
    Map<String, Object?>? bookMemory,
    Future<void> Function(String id, String html)? onValidated,
  }) {
    _beginDegradedTracking(concurrency: config.maxConcurrent);
    return _strategy._translateFootnoteBatch(
      dio: dio,
      config: config,
      batch: FootnoteTranslationBatch(
        references,
        context: TranslationBatchContext(
          chapterTitle: 'Cross-file footnotes',
          bookMemory: bookMemory,
        ),
      ),
      retryDelayOverride: Duration.zero,
      onValidated: onValidated,
    );
  }

  Future<Map<String, Object?>> generateInitialBookMemoryForTest({
    required Dio dio,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
  }) async {
    return (await _memory.generateInitialBookMemory(
      dio: dio,
      config: config,
      chapters: chapters,
      useCache: false,
    )).toJson();
  }

  Future<TranslationStyleProfile> generateStyleProfile({
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    CancelToken? cancelToken,
    TranslationCancellationCheck? isCancelled,
  }) async {
    final TranslationRunContext run = TranslationRunContext(
      concurrency: config.maxConcurrent,
      cancelToken: cancelToken,
      isCancelled: isCancelled,
    );
    run.throwIfCancelled();
    if (!config.styleProfileEnabled) {
      return TranslationStyleProfile.empty;
    }
    run.watchCancellation();
    Dio? dio;
    TranslationBookBudget? bookBudget;
    try {
      await validateInspectedSource(
        chapters,
        cancelToken: cancelToken,
        throwIfCancelled: run.throwIfCancelled,
      );
      run.throwIfCancelled();
      dio = _apiClient.buildDio(config);
      final invocation = _invocation(run).._rateLimitConfig = config;
      bookBudget = await invocation._openBookBudget(config, chapters);
      _apiClient.useBookBudget(
        dio,
        bookBudget,
        syncCancellation: run.syncCancellation,
      );
      final profile = await invocation._memory.generateStyleProfile(
        dio: dio,
        config: config,
        chapters: chapters,
        cancelToken: run.cancelToken,
        throwIfCancelled: run.throwIfCancelled,
      );
      bookBudget.throwIfAccountingFailed();
      final identity = _styleUsageIdentity(config, chapters);
      final usage = TranslationApiMetrics()..add(_apiClient.metricsFor(dio));
      final previous = _pendingStyleUsage;
      if (previous != null && previous.identity == identity) {
        usage.add(previous.usage);
      }
      _pendingStyleUsage = (identity: identity, usage: usage);
      return profile;
    } finally {
      // Fresh Dio per call (own HttpClient pool); close it so sockets/FDs
      // do not accumulate across runs.
      try {
        run.dispose();
        dio?.close(force: true);
      } finally {
        await bookBudget?.close();
      }
    }
  }

  Future<TranslationStyleProfile> generateStyleProfileForTest({
    required Dio dio,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    CancelToken? cancelToken,
    TranslationCancellationCheck? isCancelled,
  }) async {
    final TranslationRunContext run = TranslationRunContext(
      concurrency: config.maxConcurrent,
      cancelToken: cancelToken,
      isCancelled: isCancelled,
    );
    run.watchCancellation();
    try {
      return await _invocation(run)._memory.generateStyleProfile(
        dio: dio,
        config: config,
        chapters: chapters,
        cancelToken: run.cancelToken,
        throwIfCancelled: run.throwIfCancelled,
        useCache: false,
      );
    } finally {
      run.dispose();
    }
  }

  Future<Map<String, Object?>> updateBookMemoryAfterChapterForTest({
    required Dio dio,
    required TranslationConfig config,
    required Map<String, Object?> currentMemory,
    required InspectedChapter chapter,
    Set<String> degradedBlockIds = const <String>{},
  }) async {
    return (await _memory.updateBookMemoryAfterChapter(
      dio: dio,
      config: config,
      currentMemory: _BookMemory.fromJson(currentMemory, trustedLocks: true),
      chapter: chapter,
      degradedBlockIds: degradedBlockIds,
    )).toJson();
  }

  static bool _isCancelError(Object error) {
    return TranslationApiClient.isCancelError(error);
  }

  Future<String> testConnection({required TranslationConfig config}) {
    return _apiClient.testConnection(config: config);
  }

  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    required CancelToken cancelToken,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    // Release the parent async frame's source references together with the
    // worker's lists, without mutating an immutable caller inspection list.
    chapters = chapters.toList(growable: false);
    final TranslationRunContext run = TranslationRunContext(
      concurrency: config.maxConcurrent,
      cancelToken: cancelToken,
      isCancelled: isCancelled,
    );
    final EpubChapterTranslator invocation = _invocation(run);
    final pendingStyle = _pendingStyleUsage;
    _pendingStyleUsage = null;
    final workflowStyleUsage =
        pendingStyle != null &&
            pendingStyle.identity == _styleUsageIdentity(config, chapters)
        ? pendingStyle.usage
        : null;
    invocation._rateLimitConfig = config;
    _run = run;
    run.watchCancellation();
    try {
      return await invocation._translateChapters(
        inputPath: inputPath,
        outputDirectory: outputDirectory,
        config: config,
        chapters: chapters,
        cancelToken: run.cancelToken,
        confirmedStyleProfile: confirmedStyleProfile,
        onProgress: onProgress,
        isCancelled: isCancelled,
        onChapterSourcesReleased: onChapterSourcesReleased,
        workflowStyleUsage: workflowStyleUsage,
      );
    } finally {
      run.dispose();
    }
  }

  Future<TranslationRunResult> _translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    required CancelToken cancelToken,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
    TranslationApiMetrics? workflowStyleUsage,
  }) => _EpubTranslationSession(
    translator: this,
    inputPath: inputPath,
    outputDirectory: outputDirectory,
    config: config,
    chapters: chapters,
    cancelToken: cancelToken,
    confirmedStyleProfile: confirmedStyleProfile,
    onProgress: onProgress,
    isCancelled: isCancelled,
    onChapterSourcesReleased: onChapterSourcesReleased,
    workflowStyleUsage: workflowStyleUsage,
  ).execute();

  /// Drops the per-block source HTML/text of a finished chapter to release
  /// memory. The chapter's translations are already in the block cache and
  /// staged for repack; repack only needs [InspectedChapter.originalHtml]
  /// plus each block's translated HTML (see `renderTranslatedChapter`), and
  /// nothing later in the run reads source strings again (cache restoration
  /// ran upfront; pending-block checks only read block ids).
  static InspectedChapter _releaseChapterSourceStrings(
    InspectedChapter chapter,
  ) {
    return chapter.copyWith(
      blocks: <ExtractedBlock>[
        for (final ExtractedBlock block in chapter.blocks)
          block.copyWith(sourceHtml: '', sourceText: ''),
      ],
    );
  }

  static String _lockAndValidateTranslatedBlock({
    required TranslationConfig config,
    required ExtractedBlock block,
    required String translatedHtml,
    Map<String, int>? instrumentation,
    bool rejectEmptyResponse = false,
    void Function(String html, String text)? onLocked,
  }) => _EpubResponseDomLocker._lockAndValidateTranslatedBlock(
    config: config,
    block: block,
    translatedHtml: translatedHtml,
    instrumentation: instrumentation,
    rejectEmptyResponse: rejectEmptyResponse,
    onLocked: onLocked,
  );

  static String _lockAndValidateTranslatedBlockDom({
    required TranslationConfig config,
    required ExtractedBlock block,
    required _ResponseHtml replyDom,
    Map<String, int>? instrumentation,
    void Function(String html, String text)? onLocked,
  }) => _EpubResponseDomLocker._lockAndValidateTranslatedBlockDom(
    config: config,
    block: block,
    replyDom: replyDom,
    instrumentation: instrumentation,
    onLocked: onLocked,
  );

  static String _lockHtmlStructure({
    required String sourceHtml,
    required String translatedHtml,
    Map<String, int>? instrumentation,
  }) => _EpubResponseDomLocker._lockHtmlStructure(
    sourceHtml: sourceHtml,
    translatedHtml: translatedHtml,
    instrumentation: instrumentation,
  );

  static _ResponseHtml _cleanResponseDom(
    String response, {
    required String sourceText,
    Map<String, int>? instrumentation,
    bool rejectEmptyResponse = false,
  }) => _EpubResponseDomLocker._cleanResponseDom(
    response,
    sourceText: sourceText,
    instrumentation: instrumentation,
    rejectEmptyResponse: rejectEmptyResponse,
  );

  static void _validateTranslatedBlockQuality({
    required TranslationConfig config,
    required ExtractedBlock block,
    required _ResponseHtml sourceDom,
    required _ResponseHtml translatedDom,
  }) => _EpubResponseDomLocker._validateTranslatedBlockQuality(
    config: config,
    block: block,
    sourceDom: sourceDom,
    translatedDom: translatedDom,
  );

  static bool _htmlStructureMatches(String sourceHtml, String translatedHtml) =>
      _EpubResponseDomLocker._htmlStructureMatches(sourceHtml, translatedHtml);

  /// Test-visible detector used by individual protected-slot translation.
  @visibleForTesting
  static bool slotTranslationHasWrapperTag(String text) =>
      _EpubTranslationStrategy._slotWrapperTagPattern.hasMatch(text);

  static InspectedChapter _prepareChapterForTarget(
    InspectedChapter chapter, {
    required String targetLanguage,
  }) => _EpubResponseDomLocker._prepareChapterForTarget(
    chapter,
    targetLanguage: targetLanguage,
  );

  static String _prepareBlockHtmlForTarget({
    required String sourceHtml,
    required String targetLanguage,
  }) => _EpubResponseDomLocker._prepareBlockHtmlForTarget(
    sourceHtml: sourceHtml,
    targetLanguage: targetLanguage,
  );

  static String normalizeTargetLanguage(String language) =>
      _EpubResponseDomLocker.normalizeTargetLanguage(language);

  static String idiomaticTranslationInstructionForTest() {
    return EpubChapterTranslator()._strategy._idiomaticTranslationInstruction();
  }

  /// Whether [text] already appears to be in the target language's script.
  /// Used to skip translating book titles that need no translation.
  @visibleForTesting
  static bool titleAlreadyInTargetLanguage(String text, String targetLanguage) {
    final String normalized = normalizeTargetLanguage(targetLanguage);
    final letters = text.replaceAll(
      RegExp(r'[\s\d\p{P}\p{S}]', unicode: true),
      '',
    );
    if (normalized == 'ja') {
      return RegExp(r'[\u3040-\u30ff]').hasMatch(letters) &&
          RegExp(r'^[\u3040-\u30ff\u3400-\u9fff]+$').hasMatch(letters);
    }
    if (normalized == 'ko') {
      return RegExp(r'^[\uac00-\ud7a3]+$').hasMatch(letters);
    }
    // Han characters alone cannot distinguish Chinese variants or a Japanese
    // kanji-only title. Ask the translator rather than guessing, including
    // simplified/traditional conversion and mixed-script titles.
    return false;
  }

  static String cleanBookTitleForTest(
    String raw, {
    bool checkHtmlTags = true,
  }) => _cleanBookTitle(raw, checkHtmlTags: checkHtmlTags);

  /// P2-#21 / 性能-#37: per-slot context summary. [slotIndex]/[slotTexts]
  /// locate the slot's own occurrence when texts repeat; [normalizedBlockText]
  /// is the cached normalized block text.
  @visibleForTesting
  static String blockContextSummaryForTest(
    ExtractedBlock block, {
    String? slotText,
    int? slotIndex,
    List<String>? slotTexts,
    List<String>? normalizedSlotTexts,
    String? normalizedBlockText,
  }) => _EpubTranslationStrategy._blockContextSummary(
    block,
    slotText: slotText,
    slotIndex: slotIndex,
    slotTexts: slotTexts,
    normalizedSlotTexts: normalizedSlotTexts,
    normalizedBlockText: normalizedBlockText,
  );

  /// P2-#17: extracts the single block text from a retry request payload,
  /// or null when the payload is not a recognized single-block fallback.
  @visibleForTesting
  static String? singleBlockTextForTest(Map<String, dynamic> data) =>
      _TranslationRequestBudget._singleBlockText(data);

  /// 性能-#40: bounded preview body for [blocks].
  @visibleForTesting
  String previewBodyFromBlocksForTest(
    List<ExtractedBlock> blocks, {
    required String fallback,
  }) => _previewBodyFromBlocks(blocks, fallback: fallback);

  /// 性能-#40: plain text from [html], truncated to [maxChars] when given.
  @visibleForTesting
  String? plainTextFromHtmlForTest(String? html, {int? maxChars}) =>
      _plainTextFromHtml(html, maxChars: maxChars);

  static String _cleanBookTitle(String raw, {bool checkHtmlTags = true}) =>
      _cleanBookTitleImpl(raw, checkHtmlTags: checkHtmlTags);

  static bool _hasNonLiteralTag(String value) => _hasNonLiteralTagImpl(value);

  /// Single-letter HTML element names. A lone `<b>`/`<i>`/... is markup,
  /// never a literal, so the P2-#15 literal whitelist must not admit it
  /// (P2-#8).
  static const Set<String> _singleLetterHtmlElements = <String>{
    'a',
    'b',
    'i',
    'p',
    'q',
    's',
    'u',
  };

  static String _apiRequestBreakdown(Map<String, Object> usage) =>
      _apiRequestBreakdownImpl(usage);

  static String _truncateUtf16(String value, int limit) =>
      _truncateUtf16Impl(value, limit);

  /// small even when the original batch exceeded the provider's window.
  static Map<String, String> _fallbackContextMessage(
    TranslationBatchContext context,
  ) => _fallbackContextMessageImpl(context);

  static String outputFilePath({
    required String inputPath,
    required String outputDirectory,
    required String suffix,
  }) => _EpubTranslatorPaths.outputFilePath(
    inputPath: inputPath,
    outputDirectory: outputDirectory,
    suffix: suffix,
  );

  static const int outputPathSuffixBudget =
      _EpubTranslatorPaths.outputPathSuffixBudget;

  @visibleForTesting
  static String outputFileNameForTest(
    String baseName,
    String suffix, {
    bool? windows,
  }) => outputFileName(baseName, suffix, windows: windows);

  static String outputFileName(
    String baseName,
    String suffix, {
    bool? windows,
  }) => _EpubTranslatorPaths.outputFileName(baseName, suffix, windows: windows);

  @visibleForTesting
  static Future<void> validateOutputDirectory(
    String directory,
    UiLanguage language,
  ) => _EpubTranslatorPaths.validateOutputDirectory(directory, language);

  @visibleForTesting
  static bool outputPathExceedsWindowsMaxPath(String outputFilePath) =>
      _EpubTranslatorPaths.outputPathExceedsWindowsMaxPath(outputFilePath);

  static Future<void> throwIfOutputPathTooLongForWindows(
    String outputFilePath, {
    Future<bool?> Function()? longPathsEnabledReader,
  }) => _EpubTranslatorPaths.throwIfOutputPathTooLongForWindows(
    outputFilePath,
    longPathsEnabledReader: longPathsEnabledReader,
  );

  @visibleForTesting
  static String preRunProbeErrorMessage(
    FileSystemException error,
    AppStrings strings,
    String outputFilePath,
  ) => _EpubTranslatorPaths.preRunProbeErrorMessage(
    error,
    strings,
    outputFilePath,
  );

  static String _normalizeInputPathForCache(String inputPath) =>
      _EpubTranslatorPaths._normalizeInputPathForCache(inputPath);

  /// 性能-#40: the translated-body preview is only a UI snippet. Bound it
  /// by characters (not just block count) so a giant block does not pay
  /// for a full HTML parse and whitespace normalization.
  static const int _previewBodyMaxChars = 4000;

  /// Generous HTML-to-text size headroom when truncating a block's HTML
  /// before parsing it for the preview.
  static const int _previewHtmlHeadroomFactor = 8;

  static Map<String, int> _countBlocksByChapter(Iterable<String> scopedKeys) =>
      _countBlocksByChapterImpl(scopedKeys);
}
