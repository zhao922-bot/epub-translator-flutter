part of 'epub_chapter_translator.dart';

extension _EpubSessionChapters on _EpubTranslationSession {
  Future<int> _translateFootnoteRun(int startChapterIndex) async {
    int endChapterIndex = startChapterIndex;
    while (endChapterIndex + 1 < selectedChapters.length &&
        isFootnoteChapter(endChapterIndex + 1)) {
      endChapterIndex += 1;
    }

    final Map<int, Map<String, ExtractedBlock>> translatedByChapterIndex =
        <int, Map<String, ExtractedBlock>>{};
    final Map<int, List<ExtractedBlock>> pendingBlocksByChapter =
        <int, List<ExtractedBlock>>{};
    int runCacheHits = 0;

    for (
      int chapterIndex = startChapterIndex;
      chapterIndex <= endChapterIndex;
      chapterIndex += 1
    ) {
      throwIfCancelled();
      final InspectedChapter chapter = selectedChapters[chapterIndex];
      await cacheSpool.loadChapter(restoration, chapter.path);
      emit(
        currentJob.copyWith(
          currentChapter: chapter.title,
          currentBlock: null,
          completedFiles: completedFiles,
          completedBlocks: completedBlocks,
        ),
        s.runLogTranslatingChapter(
          chapterIndex + 1,
          selectedChapters.length,
          chapter.title,
        ),
      );
      final Map<String, ExtractedBlock> translatedById =
          <String, ExtractedBlock>{};
      final List<ExtractedBlock> pendingBlocks = <ExtractedBlock>[];
      int chapterCacheHits = 0;
      for (final ExtractedBlock block in chapter.blocks) {
        throwIfCancelled();
        final String? cachedTranslation = restoration.translationFor(
          chapter.path,
          block.id,
        );
        if (cachedTranslation == null || cachedTranslation.trim().isEmpty) {
          pendingBlocks.add(block);
          continue;
        }
        translatedById[block.id] = block.copyWith(
          translatedHtml: cachedTranslation,
        );
        chapterCacheHits += 1;
        runCacheHits += 1;
      }
      translatedByChapterIndex[chapterIndex] = translatedById;
      pendingBlocksByChapter[chapterIndex] = pendingBlocks;

      if (chapterCacheHits > 0) {
        final TranslationJob cachedJob = currentJob.copyWith(
          progress: completedBlocks / totalBlocks,
          currentChapter: chapter.title,
          currentBlock: null,
          completedFiles: completedFiles,
          totalFiles: selectedChapters.length,
          completedBlocks: completedBlocks,
          totalBlocks: totalBlocks,
          cachedBlocks: cachedBlocks,
          resumedBlocks: resumedBlocks,
        );
        emit(
          cachedJob,
          s.runLogReusedChapterCache(chapterCacheHits, chapter.title),
        );
      }
    }

    final int pendingCount = pendingBlocksByChapter.values.fold<int>(
      0,
      (int sum, List<ExtractedBlock> blocks) => sum + blocks.length,
    );
    if (pendingCount > 0) {
      await ensureInitialBookMemory();
      throwIfCancelled();
    }
    final List<FootnoteTranslationBatch> batches = [];
    final snapshotGroup = <int, List<ExtractedBlock>>{};
    Map<String, Object?>? groupMemory;
    String? groupIdentity;
    void flushSnapshotGroup() {
      if (snapshotGroup.isEmpty) return;
      batches.addAll(
        _footnoteBatchPlanner.plan(
          chapters: selectedChapters,
          pendingBlocksByChapter: snapshotGroup,
          footnoteClassificationByChapter: footnoteClassificationByChapter,
          chunkSize: config.chunkSize,
          bookMemory: groupMemory,
        ),
      );
      snapshotGroup.clear();
    }

    for (final index in pendingBlocksByChapter.keys.toList()..sort()) {
      final snapshot = bookMemorySnapshotFor(selectedChapters[index]);
      final identity = jsonEncode(snapshot);
      if (identity != groupIdentity) flushSnapshotGroup();
      groupIdentity = identity;
      groupMemory = snapshot;
      snapshotGroup[index] = pendingBlocksByChapter[index]!;
    }
    flushSnapshotGroup();
    emit(
      currentJob.copyWith(
        currentChapter: selectedChapters[startChapterIndex].title,
        completedFiles: completedFiles,
        completedBlocks: completedBlocks,
      ),
      s.runLogPreparedFootnoteBatches(
        batches.length,
        pendingCount,
        endChapterIndex - startChapterIndex + 1,
        runCacheHits,
      ),
    );

    Future<void> persistTranslations(
      List<FootnoteBlockReference> references,
      Map<String, String> translatedByRequestId,
    ) async {
      final Stopwatch cacheStopwatch = Stopwatch()..start();
      for (final FootnoteBlockReference reference in references) {
        throwIfCancelled();
        final String? translated = translatedByRequestId[reference.requestId];
        if (translated == null || translated.isEmpty) {
          throw FormatException(
            'Translated footnote ${reference.requestId} is missing before cache write.',
          );
        }
        final bool cacheable = !_isDegradedBlock(
          chapterPath: reference.chapter.path,
          blockId: reference.block.id,
        );
        if (cacheable) {
          // Count only successful writes: a swallowed cache failure
          // must not inflate the final "cache writes" report.
          if (await putValidated(
            _blockCacheKey(
              config,
              reference.block,
              chapterPath: reference.chapter.path,
              inputFingerprint: inputFingerprint,
              contextIdentity: cacheContextForChapter(reference.chapter),
              confirmedStyleProfile: userStyleProfile,
            ),
            translated,
          )) {
            cacheWriteCount += 1;
          }
        }
        translatedByChapterIndex[reference.chapterIndex]![reference.block.id] =
            reference.block.copyWith(translatedHtml: translated);
        completedBlocks += 1;
        // Both throughput and the final report subtract degraded API
        // work, so count every completed reference before subtraction.
        apiTranslatedBlocks += 1;
        persistence.blockCompleted();
        currentJob = currentJob.copyWith(
          progress: completedBlocks / totalBlocks,
          currentChapter: reference.chapter.title,
          currentBlock: _linePreview(reference.block.sourceText),
          completedFiles: completedFiles,
          totalFiles: selectedChapters.length,
          completedBlocks: completedBlocks,
          totalBlocks: totalBlocks,
          apiDegradedBlocks: _apiDegradedBlocks,
          cachedBlocks: cachedBlocks,
          resumedBlocks: resumedBlocks,
        );
      }
      cacheStopwatch.stop();
      totalCacheWriteElapsed += cacheStopwatch.elapsed;
    }

    await const TranslationWorkQueue().map<FootnoteTranslationBatch, void>(
      batches,
      concurrency: concurrency,
      throwIfCancelled: throwIfCancelled,
      process: (FootnoteTranslationBatch batch, int batchIndex) async {
        final Stopwatch batchStopwatch = Stopwatch()..start();
        Duration batchApiElapsed = Duration.zero;
        int requestCount = 0;

        Future<Map<String, String>> sendFootnoteRequest(
          FootnoteTranslationBatch requestBatch,
        ) async {
          final Stopwatch requestStopwatch = Stopwatch()..start();
          try {
            return await _strategy._translateFootnoteBatch(
              dio: dio,
              config: config,
              batch: requestBatch,
              cancelToken: cancelToken,
              onRequestAttempt: () {
                requestCount += 1;
                footnoteRequestCount += 1;
              },
              onValidated: (String id, String html) async {
                final reference = requestBatch.references.firstWhere(
                  (r) => r.requestId == id,
                );
                final Stopwatch stopwatch = Stopwatch()..start();
                if (await putValidated(
                  _blockCacheKey(
                    config,
                    reference.block,
                    chapterPath: reference.chapter.path,
                    inputFingerprint: inputFingerprint,
                    contextIdentity: cacheContextForChapter(reference.chapter),
                    confirmedStyleProfile: userStyleProfile,
                  ),
                  html,
                )) {
                  cacheWriteCount += 1;
                }
                totalCacheWriteElapsed += stopwatch.elapsed;
              },
            );
          } finally {
            requestStopwatch.stop();
            batchApiElapsed += requestStopwatch.elapsed;
            totalApiElapsed += requestStopwatch.elapsed;
          }
        }

        try {
          final Map<String, String> translated = await sendFootnoteRequest(
            batch,
          );
          await persistTranslations(batch.references, translated);
          await saveResumeStateBestEffort(currentJob, force: true);
        } catch (error) {
          if (error is! DioException ||
              !TranslationApiClient.shouldFallbackBatchDioException(error)) {
            rethrow;
          }
          if (batch.references.length <= 1) {
            rethrow;
          }
          await const TranslationWorkQueue().map<FootnoteBlockReference, void>(
            batch.references,
            concurrency: concurrency,
            throwIfCancelled: throwIfCancelled,
            process: (FootnoteBlockReference reference, int index) async {
              final Map<String, String> translated = await sendFootnoteRequest(
                FootnoteTranslationBatch(<FootnoteBlockReference>[
                  reference,
                ], context: batch.context),
              );
              await persistTranslations(<FootnoteBlockReference>[
                reference,
              ], translated);
            },
          );
          await saveResumeStateBestEffort(currentJob, force: true);
        }
        batchStopwatch.stop();
        footnoteBatchCount += 1;
        emit(
          currentJob,
          s.runLogFootnoteBatchPerformance(
            batchIndex + 1,
            batches.length,
            batch.references.length,
            requestCount,
            _formatDuration(batchStopwatch.elapsed),
            _formatDuration(batchApiElapsed),
          ),
        );
        emit(
          currentJob,
          s.runLogFootnoteBatchDone(
            completedBlocks,
            totalBlocks,
            batchIndex + 1,
            batches.length,
          ),
        );
      },
    );

    for (
      int chapterIndex = startChapterIndex;
      chapterIndex <= endChapterIndex;
      chapterIndex += 1
    ) {
      throwIfCancelled();
      final InspectedChapter chapter = selectedChapters[chapterIndex];
      final Map<String, ExtractedBlock> translatedById =
          translatedByChapterIndex[chapterIndex]!;
      final List<ExtractedBlock> translatedBlocks = chapter.blocks
          .map((ExtractedBlock block) => translatedById[block.id] ?? block)
          .toList();
      updatedByPath[chapter.path] = chapter.copyWith(
        blocks: translatedBlocks,
        translatedBody: _previewBodyFromBlocks(translatedBlocks, fallback: ''),
      );
      completedFiles += 1;
      final TranslationJob chapterDoneJob = currentJob.copyWith(
        progress: completedBlocks / totalBlocks,
        currentChapter: chapter.title,
        currentBlock: null,
        completedFiles: completedFiles,
        totalFiles: selectedChapters.length,
        completedBlocks: completedBlocks,
        totalBlocks: totalBlocks,
        cachedBlocks: cachedBlocks,
        resumedBlocks: resumedBlocks,
      );
      emit(
        chapterDoneJob,
        s.runLogChapterCompleted(
          completedFiles,
          selectedChapters.length,
          chapter.title,
        ),
      );
      await saveResumeStateBestEffort(chapterDoneJob, force: true);
      // Footnote-run chapters are done: release their per-block source
      // strings (see EpubChapterTranslator._releaseChapterSourceStrings).
      selectedChapters[chapterIndex] =
          EpubChapterTranslator._releaseChapterSourceStrings(chapter);
      updatedByPath[chapter.path] =
          EpubChapterTranslator._releaseChapterSourceStrings(
            updatedByPath[chapter.path]!,
          );
      final released = await sourceSpool.release(
        chapter.copyWith(
          blocks: translatedBlocks,
          translatedBody: updatedByPath[chapter.path]!.translatedBody,
        ),
      );
      selectedChapters[chapterIndex] = released;
      updatedByPath[chapter.path] = released;
      final int? originalIndex = chapterIndexByPath[chapter.path];
      if (originalIndex != null) chapters[originalIndex] = released;
      final int? invocationIndex = invocationIndexByPath[chapter.path];
      if (invocationIndex != null) {
        invocationChapters[invocationIndex] = released;
      }
      try {
        onChapterSourcesReleased?.call(chapter.path);
      } catch (error) {
        // A UI-side chapter-sources-released listener must never abort a
        // translation run. Log the failure and keep the pipeline going.
        AppLogger.warn(
          'Chapter-sources-released callback failed (${error.runtimeType}); continuing.',
          tag: 'translate',
        );
      }
      translatedByChapterIndex.remove(chapterIndex);
      pendingBlocksByChapter.remove(chapterIndex);
      restoration.translationsByChapter.remove(chapter.path);
    }
    return endChapterIndex;
  }

  Future<void> _translateSingleChapter(int chapterIndex) async {
    throwIfCancelled();
    final InspectedChapter chapter = selectedChapters[chapterIndex];
    final Stopwatch chapterStopwatch = Stopwatch()..start();
    Duration chapterApiElapsed = Duration.zero;
    Duration chapterCacheWriteElapsed = Duration.zero;
    int chapterApiBlocks = 0;
    int chapterCacheWrites = 0;
    await cacheSpool.loadChapter(restoration, chapter.path);
    emit(
      currentJob.copyWith(
        currentChapter: chapter.title,
        currentBlock: null,
        completedFiles: completedFiles,
        completedBlocks: completedBlocks,
      ),
      s.runLogTranslatingChapter(
        chapterIndex + 1,
        selectedChapters.length,
        chapter.title,
      ),
    );

    final Map<String, ExtractedBlock> translatedById =
        <String, ExtractedBlock>{};
    int chapterCacheHits = 0;
    final List<ExtractedBlock> pendingBlocks = <ExtractedBlock>[];
    for (final ExtractedBlock block in chapter.blocks) {
      throwIfCancelled();
      final String? cachedTranslation = restoration.translationFor(
        chapter.path,
        block.id,
      );
      if (cachedTranslation == null || cachedTranslation.trim().isEmpty) {
        pendingBlocks.add(block);
        continue;
      }
      translatedById[block.id] = block.copyWith(
        translatedHtml: cachedTranslation,
      );
      chapterCacheHits += 1;
    }

    if (chapterCacheHits > 0) {
      final TranslationJob cachedJob = currentJob.copyWith(
        progress: completedBlocks / totalBlocks,
        currentChapter: chapter.title,
        currentBlock: null,
        completedFiles: completedFiles,
        totalFiles: selectedChapters.length,
        completedBlocks: completedBlocks,
        totalBlocks: totalBlocks,
        cachedBlocks: cachedBlocks,
        resumedBlocks: resumedBlocks,
      );
      emit(
        cachedJob,
        s.runLogReusedChapterCache(chapterCacheHits, chapter.title),
      );
    }

    if (pendingBlocks.isNotEmpty) {
      await ensureInitialBookMemory();
      throwIfCancelled();
    }

    final String chapterCacheContext = cacheContextForChapter(chapter);
    String cacheKeyForBlock(ExtractedBlock block) => _blockCacheKey(
      config,
      block,
      chapterPath: chapter.path,
      inputFingerprint: inputFingerprint,
      contextIdentity: chapterCacheContext,
      confirmedStyleProfile: userStyleProfile,
    );
    final incrementalCache = cache.incrementalFor(
      chapter,
      cacheKeyFor: cacheKeyForBlock,
    );
    final incrementalHits = <String>{};
    final batches = cache.plan(chapter, pendingBlocks);
    emit(
      currentJob.copyWith(
        currentChapter: chapter.title,
        completedFiles: completedFiles,
        completedBlocks: completedBlocks,
      ),
      s.runLogPreparedBatches(batches.length, chapter.title),
    );

    await const TranslationWorkQueue().map<TranslationBlockBatch, void>(
      batches,
      concurrency: concurrency,
      throwIfCancelled: throwIfCancelled,
      process: (TranslationBlockBatch batch, int batchIndex) async {
        final int batchNumber = batchIndex + 1;
        final blocksById = {for (final block in batch.blocks) block.id: block};
        final Stopwatch apiStopwatch = Stopwatch()..start();
        final List<String> translated = await _strategy.translateBlockBatch(
          dio: dio,
          config: config,
          batch: batch,
          chapterPath: chapter.path,
          cancelToken: cancelToken,
          readReusable: incrementalCache == null
              ? null
              : (blocks, request) async {
                  final hits = await incrementalCache.read(blocks, request);
                  incrementalHits.addAll(hits.keys);
                  cachedBlocks += hits.length;
                  return hits;
                },
          rememberReusable: incrementalCache?.remember,
          onValidated: (String id, String html) async {
            final block = blocksById[id]!;
            final Stopwatch stopwatch = Stopwatch()..start();
            if (await putValidated(cacheKeyForBlock(block), html)) {
              chapterCacheWrites += 1;
              cacheWriteCount += 1;
            }
            chapterCacheWriteElapsed += stopwatch.elapsed;
            totalCacheWriteElapsed += stopwatch.elapsed;
          },
        );
        apiStopwatch.stop();
        // Persist paid responses before reporting completion,
        // including when another worker has already failed.
        // Degraded marks for this batch's own blocks are all
        // recorded by now, so the cacheable check is complete.
        final Stopwatch cacheWriteStopwatch = Stopwatch()..start();
        final List<int> cacheableIndexes = <int>[
          for (int index = 0; index < batch.blocks.length; index += 1)
            if (!_isDegradedBlock(
              chapterPath: chapter.path,
              blockId: batch.blocks[index].id,
            ))
              index,
        ];
        final List<bool> cacheWriteResults =
            await Future.wait<bool>(<Future<bool>>[
              for (final int index in cacheableIndexes)
                putValidated(
                  cacheKeyForBlock(batch.blocks[index]),
                  translated[index],
                ),
            ]);
        cacheWriteStopwatch.stop();
        // Count only the writes that actually succeeded: a
        // swallowed cache failure must not inflate the final
        // "cache writes" report.
        final int succeededCacheWrites = cacheWriteResults
            .where((bool ok) => ok)
            .length;
        // Each compound assignment below executes synchronously
        // (no await between read and write), so concurrent
        // window closures cannot interleave mid-update.
        chapterCacheWriteElapsed += cacheWriteStopwatch.elapsed;
        totalCacheWriteElapsed += cacheWriteStopwatch.elapsed;
        chapterCacheWrites += succeededCacheWrites;
        cacheWriteCount += succeededCacheWrites;
        final _TimedBatchResult timedBatch = _TimedBatchResult(
          batch: batch,
          translatedBlocks: translated,
          batchNumber: batchNumber,
          elapsed: apiStopwatch.elapsed,
        );
        throwIfCancelled();
        final List<String> translatedBatch = timedBatch.translatedBlocks;
        chapterApiElapsed += timedBatch.elapsed;
        totalApiElapsed += timedBatch.elapsed;
        final int incrementalHitCount = batch.blocks
            .where((block) => incrementalHits.contains(block.id))
            .length;
        chapterApiBlocks += batch.blocks
            .where(
              (block) =>
                  !incrementalHits.contains(block.id) &&
                  !_run.reusedDraftBlocks.contains(
                    EpubRepacker.degradedKeyForBlock(
                      chapterPath: chapter.path,
                      blockId: block.id,
                    ),
                  ),
            )
            .length;
        apiTranslatedBlocks += batch.blocks.length - incrementalHitCount;
        emit(
          currentJob.copyWith(
            currentChapter: chapter.title,
            completedFiles: completedFiles,
            completedBlocks: completedBlocks,
          ),
          s.runLogBatchPerformance(
            timedBatch.batchNumber,
            batches.length,
            chapter.title,
            batch.blocks.length,
            _formatDuration(timedBatch.elapsed),
          ),
        );

        for (int index = 0; index < batch.blocks.length; index += 1) {
          throwIfCancelled();
          final ExtractedBlock sourceBlock = batch.blocks[index];
          final ExtractedBlock translatedBlock = sourceBlock.copyWith(
            translatedHtml: translatedBatch[index],
          );
          translatedById[sourceBlock.id] = translatedBlock;
          completedBlocks += 1;
          persistence.blockCompleted();
          final TranslationJob nextJob = currentJob.copyWith(
            progress: completedBlocks / totalBlocks,
            currentChapter: chapter.title,
            currentBlock: _linePreview(sourceBlock.sourceText),
            completedFiles: completedFiles,
            totalFiles: selectedChapters.length,
            completedBlocks: completedBlocks,
            totalBlocks: totalBlocks,
            apiDegradedBlocks: _apiDegradedBlocks,
            cachedBlocks: cachedBlocks,
            resumedBlocks: resumedBlocks,
          );
          currentJob = nextJob;
          await saveResumeStateBestEffort(
            nextJob,
            force:
                TranslationPause.current?.paused == true &&
                index == batch.blocks.length - 1,
          );
        }
        emit(
          currentJob,
          s.runLogBatchDone(
            completedBlocks,
            totalBlocks,
            timedBatch.batchNumber,
            batches.length,
            chapter.title,
          ),
        );
      },
    );

    completedFiles += 1;
    chapterStopwatch.stop();
    final List<ExtractedBlock> translatedBlocks = chapter.blocks
        .map((ExtractedBlock block) => translatedById[block.id] ?? block)
        .toList();
    if (config.residualQualityCheck &&
        chapter.category != ChapterCategory.reference) {
      unchangedProse.addChapter(
        chapter.path,
        translatedBlocks,
        glossary: config.lockedGlossary,
        degraded: _degradedBlocks,
      );
    }
    updatedByPath[chapter.path] = chapter.copyWith(
      blocks: translatedBlocks,
      translatedBody: _previewBodyFromBlocks(translatedBlocks, fallback: ''),
    );
    final TranslationJob chapterDoneJob = currentJob.copyWith(
      progress: completedBlocks / totalBlocks,
      currentChapter: chapter.title,
      currentBlock: null,
      completedFiles: completedFiles,
      totalFiles: selectedChapters.length,
      completedBlocks: completedBlocks,
      totalBlocks: totalBlocks,
      cachedBlocks: cachedBlocks,
      resumedBlocks: resumedBlocks,
    );
    emit(
      chapterDoneJob,
      s.runLogChapterCompleted(
        completedFiles,
        selectedChapters.length,
        chapter.title,
      ),
    );
    emit(
      chapterDoneJob,
      s.runLogChapterPerformance(
        chapterIndex + 1,
        selectedChapters.length,
        _formatDuration(chapterStopwatch.elapsed),
        _formatDuration(chapterApiElapsed),
        chapterApiBlocks,
        _formatDuration(chapterCacheWriteElapsed),
        chapterCacheWrites,
        _formatBlocksPerMinute(chapterApiBlocks, chapterStopwatch.elapsed),
      ),
    );
    throwIfCancelled();
    final bool futurePendingBlocks = restoration.hasPendingBlocksFromChapter(
      chapterIndex + 1,
    );
    if (config.tokenSavingMode && futurePendingBlocks) {
      await ensureInitialBookMemory();
      final int lastPending =
          selectedPositionByPath[chapterMemoryBatch.lastPath] ?? -1;
      final bool footnotesNext = isFootnoteChapter(chapterIndex + 1);
      final bool lastTranslationNext =
          memoryTimeline.isEmpty &&
          !restoration.hasPendingBlocksFromChapter(chapterIndex + 2);
      bool shouldFlush() =>
          chapterMemoryBatch.shouldUpdate ||
          footnotesNext ||
          lastTranslationNext;
      if (chapterIndex > maxRecordedTimelinePosition &&
          (chapterIndex > lastPending ||
              (chapterIndex == lastPending && shouldFlush())) &&
          !memoryChapters.contains(chapter.path)) {
        final memory = bookMemory ?? _BookMemory.empty;
        if (chapterIndex > lastPending) {
          final sample = _memory.chapterMemorySample(
            chapter: updatedByPath[chapter.path]!,
            currentMemory: memory,
            degradedBlockIds: _degradedBlocks,
          );
          if (sample != null) chapterMemoryBatch.add(sample);
        }
        final samples = chapterMemoryBatch.chapters;
        if (samples.isNotEmpty && shouldFlush()) {
          final clock = Stopwatch()..start();
          try {
            if (!footnotesNext && chapterMemoryBatch.repeatsRecentUpdate) {
              emit(
                chapterDoneJob,
                config.uiLanguage == UiLanguage.chinese
                    ? '本批章节与近期记忆一致，已跳过更新。'
                    : 'Chapter memory skipped for repeated content.',
              );
            } else {
              final _BookMemory updatedMemory = await trackMemoryRequests(
                () => _memory.updateBookMemoryBatch(
                  dio: dio,
                  config: config,
                  currentMemory: memory,
                  chapters: samples,
                  cancelToken: cancelToken,
                ),
              );
              throwIfCancelled();
              chapterMemoryBatch.rememberUpdate(
                crossedBoundary:
                    footnotesNext || identical(updatedMemory, memory),
              );
              bookMemory = updatedMemory.withLockedGlossary(
                config.lockedGlossary,
              );
              recordMemoryTimeline(chapter.path, bookMemory!);
              emit(
                chapterDoneJob,
                s.runLogBookMemoryUpdated(
                  chapter.title,
                  _formatDuration(clock.elapsed),
                ),
              );
            }
            memoryChapters.addAll(samples.map((sample) => sample.path));
          } on TranslationBookBudgetException {
            await persistBookMemory();
            rethrow;
          } catch (error) {
            if (EpubChapterTranslator._isCancelError(error) ||
                error is TranslationCancelledException) {
              await persistBookMemory();
              rethrow;
            }
            throwIfCancelled();
            chapterMemoryBatch.rememberUpdate(crossedBoundary: true);
            emit(
              chapterDoneJob,
              s.runLogBookMemoryChapterSkipped(
                chapter.title,
                _linePreview(_safeErrorText(error, config)),
              ),
            );
          }
          chapterMemoryBatch.clear();
        } else if (footnotesNext) {
          chapterMemoryBatch.rememberUpdate(crossedBoundary: true);
        }
        await persistBookMemory();
      }
    } else if (futurePendingBlocks) {
      await ensureInitialBookMemory();
      if (!memoryChapters.contains(chapter.path)) {
        try {
          final Stopwatch memoryStopwatch = Stopwatch()..start();
          final _BookMemory updatedMemory = await trackMemoryRequests(
            () => _memory.updateBookMemoryAfterChapter(
              dio: dio,
              config: config,
              currentMemory: _BookMemory.fromJson(
                bookMemorySnapshotFor(chapter) ?? <String, Object?>{},
                trustedLocks: true,
              ),
              chapter: updatedByPath[chapter.path]!,
              degradedBlockIds: _degradedBlocks,
              cancelToken: cancelToken,
            ),
          );
          memoryStopwatch.stop();
          throwIfCancelled();
          memoryChapters.add(chapter.path);
          // Resolve user locks before recording so the timeline entry
          // carries them (previously achieved by recording after the
          // persist, which applied the locks inside persistBookMemory).
          bookMemory = updatedMemory.withLockedGlossary(config.lockedGlossary);
          // Record BEFORE persist (A-2): no persist happens after the run
          // ends, so persisting first would leave the checkpoint lagging
          // one chapter behind after a cancellation.
          await EpubChapterTranslator._recordAndPersistChapterMemory(
            record: () => recordMemoryTimeline(chapter.path, bookMemory!),
            persist: persistBookMemory,
          );
          emit(
            chapterDoneJob,
            s.runLogBookMemoryUpdated(
              chapter.title,
              _formatDuration(memoryStopwatch.elapsed),
            ),
          );
        } catch (error) {
          if (error is TranslationBookBudgetException ||
              error is TranslationCancelledException ||
              EpubChapterTranslator._isCancelError(error)) {
            rethrow;
          }
          emit(
            chapterDoneJob,
            s.runLogBookMemoryChapterSkipped(
              chapter.title,
              _linePreview(_safeErrorText(error, config)),
            ),
          );
        }
      }
    } else {
      emit(
        chapterDoneJob,
        s.runLogBookMemoryChapterSkippedNoNeed(chapter.title),
      );
    }
    throwIfCancelled();
    await saveResumeStateBestEffort(
      currentJob.copyWith(
        progress: completedBlocks / totalBlocks,
        currentChapter: chapter.title,
        currentBlock: null,
        completedFiles: completedFiles,
        totalFiles: selectedChapters.length,
        completedBlocks: completedBlocks,
        totalBlocks: totalBlocks,
        apiDegradedBlocks: _apiDegradedBlocks,
        cachedBlocks: cachedBlocks,
        resumedBlocks: resumedBlocks,
      ),
      force: true,
    );
    // This chapter is fully translated and cached: release its
    // per-block source strings (see EpubChapterTranslator._releaseChapterSourceStrings).
    selectedChapters[chapterIndex] =
        EpubChapterTranslator._releaseChapterSourceStrings(chapter);
    updatedByPath[chapter.path] =
        EpubChapterTranslator._releaseChapterSourceStrings(
          updatedByPath[chapter.path]!,
        );
    final released = await sourceSpool.release(
      chapter.copyWith(
        blocks: translatedBlocks,
        translatedBody: updatedByPath[chapter.path]!.translatedBody,
      ),
    );
    selectedChapters[chapterIndex] = released;
    updatedByPath[chapter.path] = released;
    final int? originalIndex = chapterIndexByPath[chapter.path];
    if (originalIndex != null) chapters[originalIndex] = released;
    final int? invocationIndex = invocationIndexByPath[chapter.path];
    if (invocationIndex != null) {
      invocationChapters[invocationIndex] = released;
    }
    try {
      onChapterSourcesReleased?.call(chapter.path);
    } catch (error) {
      // A UI-side chapter-sources-released listener must never abort a
      // translation run. Log the failure and keep the pipeline going.
      AppLogger.warn(
        'Chapter-sources-released callback failed (${error.runtimeType}); continuing.',
        tag: 'translate',
      );
    }
    restoration.translationsByChapter.remove(chapter.path);
  }
}
