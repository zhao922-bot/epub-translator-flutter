part of 'epub_chapter_translator.dart';

class _EpubTranslationSession {
  _EpubTranslationSession({
    required this.translator,
    required this.inputPath,
    required this.outputDirectory,
    required this.config,
    required List<InspectedChapter> chapters,
    required this.cancelToken,
    required this.confirmedStyleProfile,
    required this.onProgress,
    required this.isCancelled,
    required this.onChapterSourcesReleased,
    required this.workflowStyleUsage,
  }) : chapters = chapters,
       invocationChapters = chapters;

  final EpubChapterTranslator translator;
  final String inputPath;
  final String outputDirectory;
  final TranslationConfig config;
  List<InspectedChapter> chapters;
  final List<InspectedChapter> invocationChapters;
  final CancelToken cancelToken;
  final TranslationStyleProfile? confirmedStyleProfile;
  final TranslationProgressCallback? onProgress;
  final TranslationCancellationCheck? isCancelled;
  final void Function(String chapterPath)? onChapterSourcesReleased;
  final TranslationApiMetrics? workflowStyleUsage;

  late final AppStrings s = AppStrings(config.uiLanguage);
  TranslationRunResult? committedResult;
  late final int concurrency = config.maxConcurrent < 1
      ? 1
      : config.maxConcurrent;
  late final Dio dio;
  bool dioReady = false;
  TranslationBookBudget? bookBudget;
  TranslationJob? lastProgressJob;
  final ChapterSourceSpool sourceSpool = ChapterSourceSpool();
  final CacheRestorationSpool cacheSpool = CacheRestorationSpool();
  final Map<String, int> chapterIndexByPath = <String, int>{};
  final Map<String, int> invocationIndexByPath = <String, int>{};
  late List<InspectedChapter> selectedChapters;
  int totalBlocks = 0;
  late String jobId;
  late String outputFilePath;
  late Stopwatch translationStopwatch;
  Duration totalApiElapsed = Duration.zero;
  Duration totalCacheWriteElapsed = Duration.zero;
  Duration totalMemoryElapsed = Duration.zero;
  int apiTranslatedBlocks = 0;
  int cacheWriteCount = 0;
  int memoryRequestCount = 0;
  int footnoteBatchCount = 0;
  int footnoteRequestCount = 0;
  TranslationStyleProfile? userStyleProfile;
  late String inputFingerprint;
  late String jobKey;
  late _BookMemoryCheckpoint memoryCheckpoint;
  late TranslationJob currentJob;
  late TranslationProgressPersistence persistence;
  final Map<String, String> validatedCacheWrites = <String, String>{};
  _BookMemory? bookMemory;
  bool initialBookMemoryAttempted = false;
  _BookMemory? initialMemoryForRun;
  late _ChapterMemoryBatch chapterMemoryBatch;
  late Set<String> memoryChapters;
  late List<({String path, _BookMemory memory})> memoryTimeline;
  late _EpubCacheContext cache;
  late Map<String, int> selectedPositionByPath;
  int maxRecordedTimelinePosition = -1;
  late CacheRestorationResult restoration;
  int completedBlocks = 0;
  int completedFiles = 0;
  int cachedBlocks = 0;
  int resumedBlocks = 0;
  late Map<String, InspectedChapter> updatedByPath;
  final Map<int, bool> footnoteClassificationByChapter = <int, bool>{};

  // Delegates to owning translator members so extracted phases stay concise.
  TranslationRunContext get _run => translator._run;
  TranslationCacheStore get _cacheStore => translator._cacheStore;
  EpubRepacker get _repacker => translator._repacker;
  TranslationApiClient get _apiClient => translator._apiClient;
  FootnoteBatchPlanner get _footnoteBatchPlanner =>
      translator._footnoteBatchPlanner;
  _EpubBookMemory get _memory => translator._memory;
  _EpubTranslationStrategy get _strategy => translator._strategy;
  Set<String> get _degradedBlocks => translator._degradedBlocks;
  int get _apiDegradedBlocks => translator._apiDegradedBlocks;

  bool _isDegradedBlock({
    required String chapterPath,
    required String blockId,
  }) => translator._isDegradedBlock(chapterPath: chapterPath, blockId: blockId);

  Future<TranslationBookBudget> _openBookBudget(
    TranslationConfig config,
    List<InspectedChapter> chapters,
  ) => translator._openBookBudget(config, chapters);

  Future<String> _inputFingerprint(
    String inputPath, {
    String? expectedSourceFingerprint,
    required CancelToken cancelToken,
  }) => translator._inputFingerprint(
    inputPath,
    expectedSourceFingerprint: expectedSourceFingerprint,
    cancelToken: cancelToken,
  );

  String _jobKey({
    required String inputFingerprint,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
  }) => translator._jobKey(
    inputFingerprint: inputFingerprint,
    config: config,
    chapters: chapters,
    confirmedStyleProfile: confirmedStyleProfile,
  );

  String _blockCacheKey(
    TranslationConfig config,
    ExtractedBlock block, {
    required String chapterPath,
    required String inputFingerprint,
    String contextIdentity = '',
    TranslationStyleProfile? confirmedStyleProfile,
  }) => translator._blockCacheKey(
    config,
    block,
    chapterPath: chapterPath,
    inputFingerprint: inputFingerprint,
    contextIdentity: contextIdentity,
    confirmedStyleProfile: confirmedStyleProfile,
  );

  JobResumeState _resumeStateFromJob({
    required String jobKey,
    required String inputFingerprint,
    required TranslationJob job,
    String? status,
  }) => translator._resumeStateFromJob(
    jobKey: jobKey,
    inputFingerprint: inputFingerprint,
    job: job,
    status: status,
  );

  Future<TranslationRunResult> _repackZeroBlockSelection({
    required String jobId,
    required String inputPath,
    required String outputFilePath,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    required int selectedChapterCount,
    required CancelToken cancelToken,
    required TranslationStyleProfile? confirmedStyleProfile,
    required TranslationProgressCallback? onProgress,
    required TranslationCancellationCheck? isCancelled,
  }) => translator._repackZeroBlockSelection(
    jobId: jobId,
    inputPath: inputPath,
    outputFilePath: outputFilePath,
    config: config,
    chapters: chapters,
    selectedChapterCount: selectedChapterCount,
    cancelToken: cancelToken,
    confirmedStyleProfile: confirmedStyleProfile,
    onProgress: onProgress,
    isCancelled: isCancelled,
  );

  Future<String?> _translateBookTitle({
    required Dio dio,
    required TranslationConfig config,
    required String originalTitle,
    String? translatedBodyTitle,
    String inputFingerprint = '',
    CancelToken? cancelToken,
  }) => translator._translateBookTitle(
    dio: dio,
    config: config,
    originalTitle: originalTitle,
    translatedBodyTitle: translatedBodyTitle,
    inputFingerprint: inputFingerprint,
    cancelToken: cancelToken,
  );

  String _linePreview(String value) => translator._linePreview(value);
  String _safeErrorText(Object error, TranslationConfig config) =>
      translator._safeErrorText(error, config);
  String _previewBodyFromBlocks(
    List<ExtractedBlock> blocks, {
    required String fallback,
  }) => translator._previewBodyFromBlocks(blocks, fallback: fallback);
  String _formatDuration(Duration duration) =>
      translator._formatDuration(duration);
  String _formatBlocksPerMinute(int blockCount, Duration elapsed) =>
      translator._formatBlocksPerMinute(blockCount, elapsed);

  Map<String, Object?>? bookMemorySnapshotFor(InspectedChapter chapter) =>
      cache.snapshotFor(chapter);
  String cacheContextForChapter(InspectedChapter chapter) =>
      cache.contextFor(chapter);
  Future<void> saveResumeStateBestEffort(
    TranslationJob job, {
    bool force = false,
  }) => persistence.save(job, force: force);

  Future<_BookMemory> trackMemoryRequests(
    Future<_BookMemory> Function() operation,
  ) => runZoned(
    operation,
    zoneValues: {
      EpubChapterTranslator._memoryAttemptKey: (Duration elapsed) {
        memoryRequestCount += 1;
        totalMemoryElapsed += elapsed;
      },
    },
  );

  void emit(TranslationJob job, String logLine) {
    job = job.copyWith(
      apiUsage: bookBudget?.apiUsage ?? const {},
      elapsedMilliseconds: translationStopwatch.elapsedMilliseconds,
      reviewSuggestionCount: _run.semanticCorrections.length,
      unreviewedBlockCount: _run.semanticUnreviewed.length,
      consistencyWarningCount: _run.consistencyFindings.length,
    );
    currentJob = job;
    lastProgressJob = job;
    try {
      onProgress?.call(job, logLine);
    } catch (error) {
      // A UI-side progress listener must never abort a translation run.
      // Log the failure and keep the pipeline going.
      AppLogger.warn(
        'Progress callback failed (${error.runtimeType}); continuing.',
        tag: 'translate',
      );
    }
    if (logLine.isNotEmpty) AppLogger.debug(logLine, tag: 'translate');
  }

  void throwIfCancelled() {
    _run.throwIfCancelled();
  }

  Future<bool> putValidated(String key, String html) async {
    // Retain only a digest: completed chapter HTML is released to keep
    // large-book memory bounded.
    final String digest = sha256.convert(utf8.encode(html)).toString();
    if (validatedCacheWrites[key] == digest) return false;
    final bool written = await persistence.putBlock(key, html);
    if (written) validatedCacheWrites[key] = digest;
    return written;
  }

  /// Records a chapter's post-update memory in the positional timeline.
  /// Only forward progress extends the timeline: re-updating an earlier
  /// chapter must not rewrite history that later chapters already rely
  /// on for their own snapshots.
  void recordMemoryTimeline(String chapterPath, _BookMemory memory) {
    final int? position = selectedPositionByPath[chapterPath];
    // 性能-#52: incremental cursor — only forward progress extends the
    // timeline. Anything at or behind the high-water mark is a
    // re-recorded earlier chapter and must not rewrite history that
    // later chapters already rely on for their own snapshots.
    if (!EpubChapterTranslator.shouldRecordMemoryTimelineEntryForTest(
      position: position,
      maxRecordedPosition: maxRecordedTimelinePosition,
    )) {
      return;
    }
    memoryTimeline.add((path: chapterPath, memory: memory));
    maxRecordedTimelinePosition = position!;
  }

  Future<void> persistBookMemory() async {
    final memory = bookMemory;
    if (memory == null) return;
    bookMemory = memory.withLockedGlossary(config.lockedGlossary);
    if (config.tokenSavingMode) initialMemoryForRun ??= bookMemory;
    try {
      await memoryCheckpoint.save(
        bookMemory!,
        completedChapterPaths: memoryChapters,
        timeline: memoryTimeline,
        initialMemory: config.tokenSavingMode ? initialMemoryForRun : null,
        pendingChapters: config.tokenSavingMode
            ? chapterMemoryBatch.chapters
            : const [],
        recentFingerprints: chapterMemoryBatch.recentFingerprints,
      );
    } catch (error) {
      AppLogger.warn(
        'Book memory checkpoint save failed (${error.runtimeType}).',
        tag: 'book-memory',
      );
    }
  }

  Future<void> ensureInitialBookMemory() async {
    if (initialBookMemoryAttempted) {
      return;
    }
    initialBookMemoryAttempted = true;
    throwIfCancelled();
    try {
      final Stopwatch memoryStopwatch = Stopwatch()..start();
      final _BookMemory initialMemory = await trackMemoryRequests(
        () => _memory.generateInitialBookMemory(
          dio: dio,
          config: config,
          chapters: chapters,
          cancelToken: cancelToken,
          includeStyleProfile: userStyleProfile == null,
        ),
      );
      bookMemory = userStyleProfile == null
          ? initialMemory
          : initialMemory.copyWith(
              styleProfile: userStyleProfile,
              styleProfileConfirmed: true,
            );
      memoryStopwatch.stop();
      await persistBookMemory();
      final TranslationStyleProfile? userStyle = userStyleProfile;
      if (initialMemory.isEmpty && (userStyle == null || userStyle.isEmpty)) {
        emit(
          currentJob,
          s.runLogBookMemoryNone(_formatDuration(memoryStopwatch.elapsed)),
        );
      } else {
        emit(
          currentJob,
          s.runLogBookMemoryCreated(_formatDuration(memoryStopwatch.elapsed)),
        );
        final TranslationStyleProfile styleProfile =
            bookMemory?.styleProfile ?? TranslationStyleProfile.empty;
        if (!config.styleProfileEnabled) {
          emit(currentJob, s.runLogStyleProfileDisabled);
        } else if (userStyle != null && !userStyle.isEmpty) {
          emit(
            currentJob,
            s.runLogStyleProfileWillGuide(userStyle.summaryLabel),
          );
        } else if (styleProfile.shouldInject) {
          emit(
            currentJob,
            s.runLogStyleProfileGenerated(styleProfile.summaryLabel),
          );
        } else if (!styleProfile.isEmpty) {
          emit(
            currentJob,
            s.runLogStyleProfileLowConfidence(styleProfile.summaryLabel),
          );
        } else {
          emit(currentJob, s.runLogStyleProfileNoSignal);
        }
      }
    } catch (error) {
      if (error is TranslationBookBudgetException) rethrow;
      throwIfCancelled();
      if (config.autoApplyVerifiedCorrections) {
        try {
          final recovered = await _memory.completeEntityMemory(
            dio: dio,
            config: config,
            memory: _BookMemory.empty,
            cancelToken: cancelToken,
          );
          bookMemory = userStyleProfile == null
              ? recovered
              : recovered.copyWith(
                  styleProfile: userStyleProfile,
                  styleProfileConfirmed: true,
                );
          await persistBookMemory();
          if (recovered.glossary.isNotEmpty) {
            emit(
              currentJob,
              config.uiLanguage == UiLanguage.chinese
                  ? '书籍摘要生成失败，已通过独立请求恢复专名表。'
                  : 'Book summary failed; recovered the entity glossary separately.',
            );
            return;
          }
        } catch (error) {
          if (error is TranslationBookBudgetException) rethrow;
          throwIfCancelled();
        }
      }
      if (userStyleProfile != null) {
        bookMemory = _BookMemory.empty.copyWith(
          styleProfile: userStyleProfile,
          styleProfileConfirmed: true,
        );
        emit(
          currentJob,
          s.runLogBookMemorySkippedConfirmed(
            _linePreview(_safeErrorText(error, config)),
          ),
        );
      } else {
        emit(
          currentJob,
          s.runLogBookMemorySkipped(
            _linePreview(_safeErrorText(error, config)),
          ),
        );
      }
      if (config.tokenSavingMode && initialMemoryForRun == null) {
        bookMemory ??= _BookMemory.empty;
        await persistBookMemory();
      }
    }
  }

  bool isFootnoteChapter(int index) =>
      footnoteClassificationByChapter.putIfAbsent(
        index,
        () => FootnoteBatchPlanner.isStandaloneFootnoteChapter(
          selectedChapters[index],
        ),
      );

  Future<TranslationRunResult> execute() async {
    try {
      chapters = await ChapterSourceRestorer.restore(
        chapters: chapters,
        isCancelled: () =>
            cancelToken.isCancelled || (isCancelled?.call() ?? false),
      );
      // The invocation owns this list; replace completed entries in every
      // retained list, rather than retaining the original restored chapters.
      chapters = chapters.toList(growable: false);
      // O(1) path lookups for the per-chapter release below: the loops only
      // replace entries, never reorder, so these indexes stay valid for the
      // whole run (first occurrence wins, matching indexWhere semantics).

      for (int i = 0; i < chapters.length; i++) {
        chapterIndexByPath.putIfAbsent(chapters[i].path, () => i);
      }

      for (int i = 0; i < invocationChapters.length; i++) {
        invocationIndexByPath.putIfAbsent(invocationChapters[i].path, () => i);
      }
      selectedChapters = _EpubCacheContext.prepare(chapters, config);
      totalBlocks = selectedChapters.fold<int>(
        0,
        (int sum, InspectedChapter chapter) => sum + chapter.blocks.length,
      );
      if (selectedChapters.isEmpty) {
        throw const FormatException(
          'No chapters are selected. Check at least one chapter before starting translation.',
        );
      }
      jobId = DateTime.now().millisecondsSinceEpoch.toString();
      outputFilePath = EpubChapterTranslator.outputFilePath(
        inputPath: inputPath,
        outputDirectory: outputDirectory,
        suffix: config.outputSuffix,
      );
      // Windows: a reader holding the previous output file open (no share
      // access) would make the final commit fail at ~98% after every API
      // call was already billed. Probe for an exclusive-access lock now so
      // the user can close the file before any paid work starts. Opening
      // in append mode never truncates; a locked file throws
      // FileSystemException here.
      //
      // This probe is deliberately best-effort: it cannot close the TOCTOU
      // window (the user may open the file mid-run), and append mode only
      // checks WRITE access while the commit rename needs DELETE. The
      // commit path itself is recoverable instead: EpubIsolateWorker
      // preserves the translated temp file and throws a localized
      // OutputFileLockedException when the rename hits a sharing
      // violation, so a late lock no longer destroys paid work.
      if (Platform.isWindows) {
        final File outputFile = File(outputFilePath);
        if (await outputFile.exists()) {
          try {
            final RandomAccessFile probe = await outputFile.open(
              mode: FileMode.append,
            );
            await probe.close();
          } on FileSystemException catch (probeError) {
            // Classify: a real sharing/lock violation (osError 32/33)
            // means another program has the file open; anything else
            // (e.g. ERROR_ACCESS_DENIED = 5 on a read-only file) is an
            // access problem and must not be misreported as "locked".
            throw StateError(
              EpubChapterTranslator.preRunProbeErrorMessage(
                probeError,
                AppStrings(config.uiLanguage),
                outputFilePath,
              ),
            );
          }
        }
        // Windows: the lock-conflict recovery path keeps
        // `<output>.recovery.<16 digits>` (+26) beside the output, and the
        // repack commit writes `<output>.tmp.<16 digits>` (+21) before
        // promoting it. The pick-time warning only measures the directory
        // the user chose, so a deep directory plus a long book name can push
        // the longest write path past MAX_PATH (260) — failing at ~98% after
        // every API call was already billed. Fail loudly now, before any
        // paid work starts.
        await EpubChapterTranslator.throwIfOutputPathTooLongForWindows(
          outputFilePath,
          longPathsEnabledReader: translator.longPathsEnabledReader,
        );
      }
      await EpubChapterTranslator.validateOutputDirectory(
        outputDirectory,
        config.uiLanguage,
      );
      if (totalBlocks == 0) {
        await validateInspectedSource(
          chapters,
          inputPath: inputPath,
          cancelToken: cancelToken,
          throwIfCancelled: _run.throwIfCancelled,
        );
        return await _repackZeroBlockSelection(
          jobId: jobId,
          inputPath: inputPath,
          outputFilePath: outputFilePath,
          config: config,
          chapters: chapters,
          selectedChapterCount: selectedChapters.length,
          cancelToken: cancelToken,
          confirmedStyleProfile: confirmedStyleProfile,
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
      }
      if (config.apiBaseUrl.trim().isEmpty ||
          config.apiKey.trim().isEmpty ||
          config.model.trim().isEmpty) {
        throw const FormatException(
          'API base URL, API key, and model are required before translation can start.',
        );
      }

      dio = _apiClient.buildDio(config);
      dioReady = true;
      final gate = TranslationPause.current;
      translationStopwatch = gate?.elapsed ?? Stopwatch();
      if (gate?.paused != true) translationStopwatch.start();

      final TranslationStyleProfile? confirmedProfile =
          config.styleProfileEnabled ? confirmedStyleProfile : null;
      userStyleProfile = confirmedProfile;
      inputFingerprint = await _inputFingerprint(
        inputPath,
        expectedSourceFingerprint: sourceIdentityForChapters(chapters)?.sha256,
        cancelToken: cancelToken,
      );
      bookBudget = await _openBookBudget(config, chapters);
      final styleUsage = workflowStyleUsage;
      if (styleUsage != null) {
        bookBudget!.includeStyleUsage(styleUsage);
      }
      jobKey = _jobKey(
        inputFingerprint: inputFingerprint,
        config: config,
        chapters: selectedChapters,
        confirmedStyleProfile: userStyleProfile,
      );
      _run.cacheSourceIdentity = inputFingerprint;
      JobResumeState? previousState;
      bool unreadableResumeState = false;
      memoryCheckpoint = _BookMemoryCheckpoint(
        _cacheStore,
        jobKey,
        config.chunkSize,
      );
      final restoredMemory = await memoryCheckpoint.load();
      try {
        previousState = await _cacheStore.loadJobState(jobKey);
        if (previousState != null &&
            (restoredMemory == null ||
                !previousState.matchesRun(
                  key: jobKey,
                  fingerprint: inputFingerprint,
                  files: selectedChapters.length,
                  blocks: totalBlocks,
                ))) {
          AppLogger.warn(
            'Incompatible memory or progress checkpoint; verifying block caches independently.',
            tag: 'translate',
          );
          previousState = null;
        }
      } catch (error) {
        unreadableResumeState = true;
        AppLogger.warn(
          'Saved checkpoint could not be read (${error.runtimeType}); scanning block caches without it.',
          tag: 'translate',
        );
      }
      final int checkpointBlocks = min(
        previousState?.completedBlocks ?? 0,
        totalBlocks,
      );
      currentJob = TranslationJob(
        id: jobId,
        inputPath: inputPath,
        outputPath: outputFilePath,
        status: TranslationJobStatus.running,
        phase: TranslationJobPhase.cacheRestoration,
        progress: checkpointBlocks / totalBlocks,
        currentChapter: 'Restoring cached translations',
        completedFiles: 0,
        totalFiles: selectedChapters.length,
        completedBlocks: checkpointBlocks,
        totalBlocks: totalBlocks,
        cachedBlocks: 0,
        resumedBlocks: 0,
        resumeCheckpointBlocks: checkpointBlocks,
        cacheScanScannedBlocks: 0,
        cacheScanTotalBlocks: totalBlocks,
        styleProfile: confirmedProfile ?? TranslationStyleProfile.empty,
        styleProfileConfirmed:
            !config.styleProfileEnabled || confirmedProfile != null,
        styleProfileEnabled: config.styleProfileEnabled,
      );

      _apiClient.useBookBudget(
        dio,
        bookBudget!,
        onAttemptSettled: () => emit(currentJob, ''),
        syncCancellation: _run.syncCancellation,
      );

      persistence = TranslationProgressPersistence(
        cacheStore: _cacheStore,
        stateFor: (TranslationJob job) => _resumeStateFromJob(
          jobKey: jobKey,
          inputFingerprint: inputFingerprint,
          job: job,
        ),
        onCacheError: (Object cacheError, bool firstFailure) {
          AppLogger.warn(
            'Block cache write failed (${cacheError.runtimeType}); continuing '
            'without cache.',
            tag: 'translate',
          );
          if (firstFailure) {
            emit(
              currentJob,
              s.runLogCacheWriteFailing('${cacheError.runtimeType}'),
            );
          }
        },
        onCheckpointError: (Object error, bool firstFailure) {
          AppLogger.warn(
            'Checkpoint save failed (${error.runtimeType}); continuing '
            'without a fresh checkpoint.',
            tag: 'translate',
          );
          if (firstFailure) {
            emit(
              currentJob,
              s.runLogCheckpointSaveFailing('${error.runtimeType}'),
            );
          }
        },
      );

      if (previousState != null) {
        emit(
          currentJob,
          s.runLogFoundCheckpoint(
            checkpointBlocks,
            totalBlocks,
            previousState.updatedAtIso8601,
          ),
        );
      } else if (unreadableResumeState) {
        emit(currentJob, s.runLogCheckpointUnreadable);
      }

      _EpubCacheContext.indexSources(translator, selectedChapters, config);
      emit(
        currentJob,
        s.runLogRestoringCache(selectedChapters.length, totalBlocks),
      );
      throwIfCancelled();

      bookMemory = _EpubCacheContext.styleMemory(userStyleProfile);
      initialMemoryForRun = restoredMemory?.initialMemory;
      chapterMemoryBatch = _ChapterMemoryBatch(
        config.tokenSavingMode
            ? restoredMemory?.pendingChapters ?? const []
            : const [],
        recentFingerprints: config.tokenSavingMode
            ? restoredMemory?.recentFingerprints ?? const {}
            : const {},
      );
      memoryChapters = <String>{...?restoredMemory?.completedChapterPaths};
      // Positional memory history for retranslated chapters: each entry is
      // the rolling memory right after its chapter's update, in book order.
      // A chapter that is (re)translated later receives the newest entry
      // before its own position, never memory already containing later
      // chapters' summaries and terms.
      memoryTimeline = [...?restoredMemory?.timeline];
      cache = _EpubCacheContext(
        owner: translator,
        config: config,
        inputPath: inputPath,
        chapters: selectedChapters,
        selection: selectedChapters,
        fingerprint: inputFingerprint,
        style: userStyleProfile,
        timeline: memoryTimeline,
        hasCheckpoint: restoredMemory != null,
        initialMemory: () => initialMemoryForRun,
        liveMemory: () => bookMemory,
      );
      selectedPositionByPath = cache.positions;
      // 性能-#52: incremental write cursor for [recordMemoryTimeline].
      // Entries are append-only with strictly increasing positions (a
      // re-recorded earlier chapter is dropped, never rewritten), so the
      // write side only needs the high-water mark instead of rescanning
      // the whole timeline per chapter (O(n^2) total for a book).

      for (final entry in memoryTimeline) {
        final int? restoredPosition = selectedPositionByPath[entry.path];
        if (restoredPosition != null &&
            restoredPosition > maxRecordedTimelinePosition) {
          maxRecordedTimelinePosition = restoredPosition;
        }
      }
      if (restoredMemory != null) {
        bookMemory = restoredMemory.memory;
        initialBookMemoryAttempted = true;
        AppLogger.info(
          'Restored book memory; skipping initial API generation.',
          tag: 'book-memory',
        );
      }

      if (config.tokenSavingMode && restoredMemory == null) {
        final seeded = await _EpubCacheContext.cachedSeed(
          translator,
          config,
          chapters,
          userStyleProfile,
        );
        if (seeded != null) {
          initialMemoryForRun ??= seeded;
          bookMemory = seeded;
          if (!config.autoApplyVerifiedCorrections) {
            initialBookMemoryAttempted = true;
          }
        }
      }

      restoration = await cache.scan(
        chapters: selectedChapters,
        spool: cacheSpool,
        persistMigrations: true,
        onProgress: (CacheRestorationProgress progress) {
          emit(
            currentJob.copyWith(
              phase: TranslationJobPhase.cacheRestoration,
              progress: checkpointBlocks / totalBlocks,
              completedBlocks: checkpointBlocks,
              cachedBlocks: progress.cachedBlocks,
              resumedBlocks: previousState == null ? 0 : progress.cachedBlocks,
              cacheScanScannedBlocks: progress.scannedBlocks,
              cacheScanTotalBlocks: progress.totalBlocks,
              currentChapter: s.runProgressRestoringCache,
              currentBlock: null,
            ),
            s.runLogCacheScanProgress(
              progress.scannedBlocks,
              progress.totalBlocks,
              progress.cachedBlocks,
            ),
          );
        },
      );
      throwIfCancelled();

      completedBlocks = restoration.cachedBlocks;
      completedFiles = 0;
      cachedBlocks = restoration.cachedBlocks;
      resumedBlocks = previousState == null ? 0 : restoration.cachedBlocks;
      final bool hasPendingBlocks = cachedBlocks < totalBlocks;
      currentJob = currentJob.copyWith(
        phase: hasPendingBlocks
            ? TranslationJobPhase.translation
            : TranslationJobPhase.cacheRestoration,
        progress: completedBlocks / totalBlocks,
        completedBlocks: completedBlocks,
        cachedBlocks: cachedBlocks,
        resumedBlocks: resumedBlocks,
        cacheScanScannedBlocks: restoration.scannedBlocks,
        cacheScanTotalBlocks: totalBlocks,
        currentChapter: hasPendingBlocks
            ? s.runProgressContinuingTranslation
            : s.runProgressAllRestoredFromCache,
        currentBlock: null,
      );
      emit(
        currentJob,
        hasPendingBlocks
            ? s.runLogCacheRestoredPartial(
                cachedBlocks,
                totalBlocks - cachedBlocks,
              )
            : s.runLogCacheRestoredAll(totalBlocks),
      );
      await saveResumeStateBestEffort(currentJob, force: true);

      updatedByPath = <String, InspectedChapter>{
        for (final InspectedChapter chapter in chapters) chapter.path: chapter,
      };

      final TranslationStyleProfile? confirmedStyle = userStyleProfile;
      if (confirmedStyle != null && !confirmedStyle.isEmpty) {
        emit(
          currentJob,
          s.runLogStyleProfileConfirmed(confirmedStyle.summaryLabel),
        );
      }

      bool isIndependentOfSequentialMemory(int index) {
        if (index < 0 ||
            index >= selectedChapters.length ||
            isFootnoteChapter(index)) {
          return false;
        }
        final InspectedChapter candidate = selectedChapters[index];
        return (config.tokenSavingMode &&
                index <= maxRecordedTimelinePosition) ||
            memoryChapters.contains(candidate.path) ||
            !restoration.hasPendingBlocksFromChapter(index + 1);
      }

      try {
        for (
          int chapterIndex = 0;
          chapterIndex < selectedChapters.length;
          chapterIndex += 1
        ) {
          if (TranslationPause.current?.paused == true) {
            await saveResumeStateBestEffort(currentJob, force: true);
            await TranslationPause.current!.wait();
          }
          throwIfCancelled();
          if (isFootnoteChapter(chapterIndex)) {
            chapterIndex = await _translateFootnoteRun(chapterIndex);
            continue;
          }
          if (concurrency > 1 &&
              isIndependentOfSequentialMemory(chapterIndex)) {
            final List<int> parallelGroup = <int>[chapterIndex];
            while (parallelGroup.length < concurrency &&
                chapterIndex + parallelGroup.length < selectedChapters.length &&
                isIndependentOfSequentialMemory(
                  chapterIndex + parallelGroup.length,
                )) {
              parallelGroup.add(chapterIndex + parallelGroup.length);
            }
            if (parallelGroup.length >= 2) {
              final bool anyPending = parallelGroup.any(
                restoration.hasPendingBlocksInChapter,
              );
              if (anyPending) {
                await ensureInitialBookMemory();
              }
              await const TranslationWorkQueue().map<int, void>(
                parallelGroup,
                concurrency: concurrency,
                throwIfCancelled: throwIfCancelled,
                process: (int idx, _) => _translateSingleChapter(idx),
              );
              chapterIndex += parallelGroup.length - 1;
              continue;
            }
          }
          await _translateSingleChapter(chapterIndex);
        }
      } catch (error) {
        final bool cancelled =
            error is TranslationCancelledException ||
            EpubChapterTranslator._isCancelError(error);
        // The final checkpoint is best-effort: a locked jobs/<jobKey>.json
        // (Windows antivirus/OneDrive) must not mask the original
        // translation error that brought us here.
        try {
          await _cacheStore.saveJobState(
            JobResumeState(
              jobKey: jobKey,
              inputFingerprint: inputFingerprint,
              inputPath: currentJob.inputPath,
              outputPath: currentJob.outputPath,
              status: cancelled
                  ? 'cancelled'
                  : (bookBudget!.isPaused ? 'budgetPaused' : 'failed'),
              completedFiles: completedFiles,
              totalFiles: selectedChapters.length,
              completedBlocks: completedBlocks,
              totalBlocks: totalBlocks,
              cachedBlocks: cachedBlocks,
              resumedBlocks: resumedBlocks,
              currentChapter: currentJob.currentChapter ?? '',
              updatedAtIso8601: DateTime.now().toIso8601String(),
            ),
          );
        } catch (checkpointError) {
          AppLogger.warn(
            'Final checkpoint save failed (${checkpointError.runtimeType}); '
            'rethrowing the original error.',
            tag: 'translate',
          );
        }
        if (cancelled) {
          throw const TranslationCancelledException();
        }
        rethrow;
      }
      return await _repackAndFinalize();
    } catch (error) {
      final TranslationRunResult? done = committedResult;
      if (done != null) {
        // The translated EPUB is already committed to disk. A late error
        // (progress callback, checkpoint save) or a cancellation that
        // arrived after the commit must not reframe the finished output as
        // an aborted translation.
        AppLogger.warn(
          'Ignoring late ${error.runtimeType} after the translated EPUB was '
          'committed; reporting the completed run.',
          tag: 'translate',
        );
        return done;
      }
      if (lastProgressJob != null &&
          error is! TranslationBudgetAccountingException &&
          error is! TranslationCancelledException &&
          !EpubChapterTranslator._isCancelError(error) &&
          (bookBudget?.isPaused ?? false)) {
        bookBudget!.throwIfAccountingFailed();
        final usage = bookBudget!.apiUsage;
        final paused = lastProgressJob!.copyWith(
          status: TranslationJobStatus.budgetPaused,
          outputPath: '',
          apiUsage: usage,
        );
        try {
          onProgress?.call(
            paused,
            s.isChinese
                ? '已达到整本令牌预算，已保存完成的工作。'
                : 'Paused at the whole-book token budget. Completed work was saved.',
          );
        } catch (callbackError) {
          AppLogger.warn(
            'Progress callback failed (${callbackError.runtimeType}).',
            tag: 'translate',
          );
        }
        return TranslationRunResult(
          job: paused,
          chapters: chapters,
          apiUsage: usage,
        );
      }
      if (dioReady && lastProgressJob != null) {
        try {
          onProgress?.call(
            lastProgressJob!.copyWith(
              apiUsage: bookBudget?.apiUsage ?? const {},
            ),
            config.uiLanguage == UiLanguage.chinese
                ? '任务已中断；已完成请求计入用量统计。'
                : 'Run interrupted; completed requests are included in usage.',
          );
        } catch (_) {
          /* Preserve the original interruption. */
        }
      }
      if (error is TranslationCancelledException) {
        rethrow;
      }
      if (EpubChapterTranslator._isCancelError(error)) {
        throw const TranslationCancelledException();
      }
      rethrow;
    } finally {
      try {
        await cacheSpool.dispose();
        await sourceSpool.dispose();
        if (dioReady) {
          dio.close(force: true);
        }
      } finally {
        await bookBudget?.close();
      }
    }
  }
}
