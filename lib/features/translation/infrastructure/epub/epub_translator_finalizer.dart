part of 'epub_chapter_translator.dart';

extension _EpubSessionFinalizer on _EpubTranslationSession {
  Future<TranslationRunResult> _repackAndFinalize() async {
    await TranslationPause.current?.wait();
    throwIfCancelled();
    emit(
      currentJob.copyWith(
        progress: 0.98,
        currentChapter: s.runProgressRepacking,
        currentBlock: null,
        completedFiles: completedFiles,
        totalFiles: selectedChapters.length,
        completedBlocks: completedBlocks,
        totalBlocks: totalBlocks,
        cachedBlocks: cachedBlocks,
        resumedBlocks: resumedBlocks,
      ),
      s.runLogRepacking,
    );

    List<InspectedChapter> updatedChapters = chapters
        .map(
          (InspectedChapter chapter) => updatedByPath[chapter.path] ?? chapter,
        )
        .toList();
    // Repack needs the original document skeleton. Reload only that string;
    // block sources remain released. Retry on the next invocation restores
    // from the inspected EPUB; within this invocation the spool is exact.
    for (int index = 0; index < updatedChapters.length; index++) {
      throwIfCancelled();
      final restored = await sourceSpool.restore(
        updatedChapters[index],
        blocks: false,
        isCancelled: () =>
            cancelToken.isCancelled || (isCancelled?.call() ?? false),
      );
      updatedChapters[index] = restored;
    }
    final relationshipRepair =
        BookRelationshipConsistency.repairUnqualifiedCousins(
          chapters: updatedChapters,
          config: config,
          glossary: bookMemory?.glossary ?? const <Map<String, String>>[],
          sourceHints: _run.sourceHints,
        );
    updatedChapters = relationshipRepair.chapters;
    for (final correction in relationshipRepair.corrections) {
      _run.automaticCorrections['book-consistency\u0000${correction.chapterPath}\u0000${correction.blockId}'] =
          correction.toJson();
    }
    if (relationshipRepair.corrections.isNotEmpty) {
      AppLogger.warn(
        'Canonicalized ${relationshipRepair.corrections.length} '
        'unsupported kinship variants.',
        tag: 'book-consistency',
      );
    }
    final int degradedBlockCount = _degradedBlocks.length;
    final degradedDetails = [
      for (final key in _degradedBlocks)
        {
          'block': key.replaceAll('\u0000', ':'),
          'reason': _run.degradedReasons[key]!,
          'fallback': _run.degradedFallbacks[key]!,
        },
    ];
    if (degradedBlockCount > 0) {
      // Scoped keys use \u0000 as the separator; render it readably.
      final String degradedBlockSample = _degradedBlocks
          .take(20)
          .map(
            (String key) =>
                '${key.replaceAll('\u0000', ':')} '
                '(${_run.degradedReasons[key]}; '
                '${_run.degradedFallbacks[key] == 'partialTranslation' ? (s.isChinese ? '保留待复核译文' : 'partial translation retained; needs review') : (s.isChinese ? '保留原文' : 'source retained')})',
          )
          .join(',');
      emit(
        currentJob.copyWith(
          currentChapter: s.runProgressRepacking,
          currentBlock: null,
          degradedBlockCount: degradedBlockCount,
        ),
        s.runLogDegradedBlocks(degradedBlockCount, degradedBlockSample),
      );
    }
    final Stopwatch repackStopwatch = Stopwatch()..start();
    throwIfCancelled();
    // Translate the book's metadata title (one lightweight call) so the
    // finished EPUB's dc:title / NCX docTitle show the target language.
    // Fail-safe: null keeps the original title.
    String? translatedTitle;
    bool titleTranslationFailed = false;
    if (dioReady) {
      final String? originalTitle = await EpubIsolateWorker.readBookTitle(
        inputPath,
        expectedSourceFingerprint: sourceIdentityForChapters(chapters)?.sha256,
      );
      if (originalTitle != null) {
        try {
          final translatedBodyTitle = BookTitleConsistency.translatedBodyTitle(
            metadataTitle: originalTitle,
            chapters: updatedChapters,
            sourceHints: _run.sourceHints,
          );
          translatedTitle = await _translateBookTitle(
            dio: dio,
            config: config,
            originalTitle: originalTitle,
            translatedBodyTitle: translatedBodyTitle,
            inputFingerprint: inputFingerprint,
            cancelToken: cancelToken,
          );
        } catch (error) {
          if (error is TranslationBookBudgetException ||
              error is TranslationCancelledException ||
              EpubChapterTranslator._isCancelError(error)) {
            rethrow;
          }
          throwIfCancelled();
          titleTranslationFailed = true;
          // Log only the error category, never HTTP payloads, credentials or
          // request headers embedded in a transport exception.
          AppLogger.warn(
            'Book title translation failed (${error.runtimeType}); kept original title.',
            tag: 'translate',
          );
          emit(currentJob, s.runLogBookTitleTranslationFailed);
        }
      }
    }
    final reviewSnapshots = <String, Object?>{};
    final sourceLanguages = config.semanticQualityCheck
        ? await EpubIsolateWorker.readBookLanguages(
            inputPath,
            expectedSourceFingerprint: sourceIdentityForChapters(
              chapters,
            )?.sha256,
          )
        : null;
    await TranslationPause.current?.wait();
    throwIfCancelled();
    bookBudget!.throwIfAccountingFailed();
    await _repacker.writeTranslatedEpub(
      reviewSnapshots: reviewSnapshots,
      reviewChapterPaths: {
        if (config.semanticQualityCheck) ...selectedChapters.map((c) => c.path),
        ..._degradedBlocks.map((key) => key.split('\u0000').first),
      },
      inputPath: inputPath,
      outputFilePath: outputFilePath,
      config: config,
      chapters: updatedChapters,
      cancelToken: cancelToken,
      isCancelled: isCancelled,
      degradedBlockIds: _degradedBlocks,
      translatedTitle: translatedTitle,
      onProgress: (done, total) {
        if (done % 20 != 0 && done != total) return;
        emit(
          currentJob.copyWith(
            currentChapter: '${s.runProgressRepacking} ($done/$total)',
            currentBlock: null,
          ),
          s.runLogRepacking,
        );
      },
    );
    repackStopwatch.stop();
    for (final detail in degradedDetails) {
      final scoped = _degradedBlocks.firstWhere(
        (key) => key.replaceAll('\u0000', ':') == detail['block'],
      );
      final parts = scoped.split('\u0000');
      final snapshot = reviewSnapshots[parts.first];
      final states = snapshot is Map ? snapshot['finalDegradedBlocks'] : null;
      detail['processingFallback'] = detail['fallback']!;
      detail['finalContentState'] = states is Map
          ? states[parts.last]?.toString() ?? 'unknown'
          : 'unknown';
    }

    final bool allBlocksDegraded =
        totalBlocks > 0 && degradedBlockCount >= totalBlocks;
    final bool hasWarnings =
        degradedBlockCount > 0 ||
        titleTranslationFailed ||
        _run.semanticUnreviewed.isNotEmpty ||
        _run.semanticCorrections.isNotEmpty ||
        _run.consistencyFindings.isNotEmpty;
    final TranslationJobStatus terminalStatus = allBlocksDegraded
        ? TranslationJobStatus.failed
        : hasWarnings
        ? TranslationJobStatus.completedWithWarnings
        : TranslationJobStatus.completed;
    final apiUsage = bookBudget!.apiUsage;
    TranslationJob terminalJob = currentJob.copyWith(
      apiUsage: apiUsage,
      elapsedMilliseconds: translationStopwatch.elapsedMilliseconds,
      qualityReportPath: null,
      reviewSuggestionCount: _run.semanticCorrections.length,
      consistencyWarningCount: _run.consistencyFindings.length,
      unreviewedBlockCount: _run.semanticUnreviewed.length,
      status: terminalStatus,
      phase: TranslationJobPhase.translation,
      progress: 1,
      currentChapter: allBlocksDegraded
          ? s.runProgressTranslationFailed
          : hasWarnings
          ? s.runProgressEpubReadyWithWarnings
          : s.runProgressEpubReady,
      currentBlock: null,
      completedFiles: completedFiles,
      totalFiles: selectedChapters.length,
      completedBlocks: completedBlocks,
      totalBlocks: totalBlocks,
      apiDegradedBlocks: _apiDegradedBlocks,
      cachedBlocks: cachedBlocks,
      resumedBlocks: resumedBlocks,
      degradedBlockCount: degradedBlockCount,
      errorMessage: allBlocksDegraded ? s.runErrorAllBlocksDegraded : null,
    );
    translationStopwatch.stop();
    // The EPUB file is committed from here on. Capture the terminal result
    // now so a late error or cancellation below still reports the finished
    // output instead of an aborted translation.
    final degradedByChapter = EpubChapterTranslator._countBlocksByChapter(
      _degradedBlocks,
    );
    final suggestionKeys = {
      for (final item in _run.semanticCorrections)
        if (item case {'chapter': final String path, 'id': final String id})
          EpubRepacker.degradedKeyForBlock(chapterPath: path, blockId: id),
    };
    final reviewKeys = {
      ..._run.semanticUnreviewed,
      ..._run.consistencyFindings.keys,
      ...suggestionKeys,
    };
    final reviewWarningsByChapter = EpubChapterTranslator._countBlocksByChapter(
      reviewKeys,
    );
    final warningKeys = {...reviewKeys, ..._degradedBlocks};
    terminalJob = terminalJob.copyWith(warningBlockCount: warningKeys.length);
    for (var index = 0; index < updatedChapters.length; index++) {
      final chapter = updatedChapters[index];
      final reasons = <String, Set<BlockWarningReason>>{};
      if (reviewWarningsByChapter.containsKey(chapter.path) ||
          degradedByChapter.containsKey(chapter.path)) {
        for (final block in chapter.blocks) {
          final key = EpubRepacker.degradedKeyForBlock(
            chapterPath: chapter.path,
            blockId: block.id,
          );
          if (!warningKeys.contains(key)) continue;
          reasons[block.id] = {
            if (_degradedBlocks.contains(key)) BlockWarningReason.fallback,
            if (_run.semanticUnreviewed.contains(key))
              BlockWarningReason.unreviewed,
            if (_run.consistencyFindings.containsKey(key))
              BlockWarningReason.consistency,
            if (suggestionKeys.contains(key)) BlockWarningReason.suggestion,
          };
        }
      }
      updatedChapters[index] = chapter.copyWith(
        warningBlockIds: reasons.keys.toList(growable: false),
        warningReasons: reasons,
        originalHtml:
            chapter.sourceIdentity != null && chapter.includeInTranslation
            ? ''
            : chapter.originalHtml,
        degradedBlockCount: degradedByChapter[chapter.path] ?? 0,
        reviewWarningBlockCount: reviewWarningsByChapter[chapter.path] ?? 0,
      );
    }
    committedResult = TranslationRunResult(
      job: terminalJob,
      chapters: updatedChapters,
      apiUsage: apiUsage,
      qualityReportPath: null,
    );
    emit(
      terminalJob,
      allBlocksDegraded
          ? s.runLogRunFailedAllDegraded
          : hasWarnings
          ? s.runLogRunCompletedWithWarnings(outputFilePath)
          : s.runLogRunComplete(outputFilePath),
    );
    emit(
      terminalJob,
      s.runLogRepackPerformance(_formatDuration(repackStopwatch.elapsed)),
    );
    final usage = committedResult!.apiUsage;
    try {
      final diagnostics = File('$outputFilePath.diagnostics.json');
      // A successful retry can overwrite the same EPUB. Clear old warning
      // records too, so its sidecar cannot describe the previous run.
      if (degradedDetails.isNotEmpty || await diagnostics.exists()) {
        await writeFileAtomically(
          diagnostics,
          const JsonEncoder.withIndent(
            '  ',
          ).convert({'version': 2, 'degradedBlocks': degradedDetails}),
        );
      }
    } catch (error) {
      AppLogger.warn(
        'Translation diagnostics write failed (${error.runtimeType}).',
        tag: 'translate',
      );
    }
    emit(
      terminalJob,
      s.isChinese
          ? 'API 全流程统计：${usage['requests']} 次请求，${EpubChapterTranslator._apiRequestBreakdown(usage)}；输入 ${usage['promptTokens']} / 输出 ${usage['completionTokens']} tokens；累计请求耗时 ${usage['elapsedMs']}ms（含风格、记忆、正文、复核、书名及重试）。'
          : 'API totals: ${jsonEncode(usage)} (style, memory, body, review, title and retries).',
    );
    if (config.semanticQualityCheck) {
      try {
        await writeFileAtomically(
          File('$outputFilePath.quality.json'),
          const JsonEncoder.withIndent('  ').convert({
            'version': 2,
            'outputPath': outputFilePath,
            'reviewScope': config.semanticReviewScope.name,
            'reservedTokens': _run.semanticReservedTokens,
            'tokenLimit': config.maxSemanticReviewTokens,
            'reviewedBlocks': _run.semanticReviewed.length,
            'skippedLowRiskBlocks': _run.semanticSkipped.length,
            'findings': [
              for (final e in _run.consistencyFindings.entries)
                {'block': e.key.replaceAll('\u0000', ':'), 'checks': e.value},
            ],
            'rendering': {
              'completeSnapshot': true,
              'bilingual': config.bilingual,
              'targetLanguage': config.targetLanguage,
              'sourceLanguages': sourceLanguages,
              'lockedGlossary': config.lockedGlossary,
              'residualQualityCheck': config.residualQualityCheck,
              'chapters': reviewSnapshots,
            },
            'complete':
                _run.semanticUnreviewed.isEmpty && _degradedBlocks.isEmpty,
            'degradedBlocks': _degradedBlocks
                .map((id) => id.replaceAll('\u0000', ':'))
                .toList(),
            'degradedDetails': degradedDetails,
            'requests': _run.semanticRequests,
            'requestLimit': config.maxSemanticReviewRequests,
            'corrections': _run.semanticCorrections,
            'automaticCorrections': _run.automaticCorrections.values.toList(),
            'meaningAssessments': _run.meaningAssessments.values.toList(),
            'autoApplyVerifiedCorrections': config.autoApplyVerifiedCorrections,
            'missingEntityTerms': config.autoApplyVerifiedCorrections
                ? _memory.missingEntityTerms(bookMemory ?? _BookMemory.empty)
                : const <String>[],
            'auditSampleBlocks': _run.semanticAuditSamples.length,
            'draftReusedBlocks': _run.reusedDraftBlocks.length,
            'unreviewedReasons': {
              for (final e in _run.semanticUnreviewedReasons.entries)
                e.key.replaceAll('\u0000', ':'): e.value,
            },
            'unreviewedDetails': {
              for (final e in _run.semanticFailureDetails.entries)
                if (_run.semanticUnreviewed.contains(e.key))
                  e.key.replaceAll('\u0000', ':'): e.value,
            },
            'unreviewed': _run.semanticUnreviewed
                .map((id) => id.replaceAll('\u0000', ':'))
                .toList(),
            'apiUsage': usage,
          }),
        );
        terminalJob = terminalJob.copyWith(
          qualityReportPath: '$outputFilePath.quality.json',
        );
        committedResult = TranslationRunResult(
          job: terminalJob,
          chapters: updatedChapters,
          apiUsage: apiUsage,
          qualityReportPath: '$outputFilePath.quality.json',
        );
        emit(
          terminalJob,
          s.isChinese
              ? '语义复核：${_run.semanticRequests} 次请求，${_run.semanticCorrections.length} 条待确认建议，${_run.semanticUnreviewed.length} 个文本块未完成复核。报告：$outputFilePath.quality.json'
              : 'Semantic review: ${_run.semanticRequests} requests, ${_run.semanticCorrections.length} suggestions awaiting approval, ${_run.semanticUnreviewed.length} unreviewed blocks. Report: $outputFilePath.quality.json',
        );
      } catch (error) {
        emit(
          terminalJob,
          s.isChinese
              ? '译本已保存，但复核报告无法写入；本次复核报告不可用。'
              : 'The EPUB was saved, but the review report could not be written and is unavailable for this run.',
        );
        AppLogger.warn(
          'Quality report write failed (${error.runtimeType}).',
          tag: 'translate',
        );
      }
    }
    // Degraded blocks kept their source text (they were billed but not
    // translated), so they must not be counted as "translated" blocks in
    // the performance report.
    final int genuinelyTranslatedBlocks =
        (apiTranslatedBlocks -
                _apiDegradedBlocks -
                _run.reusedDraftBlocks.length)
            .clamp(0, apiTranslatedBlocks);
    if (_run.reusedDraftBlocks.isNotEmpty) {
      emit(
        terminalJob,
        s.isChinese
            ? '复用已有草稿 ${_run.reusedDraftBlocks.length} 块；这些块仅补做复核，不计为新翻译。'
            : 'Reused ${_run.reusedDraftBlocks.length} existing drafts for review; excluded from newly translated blocks.',
      );
    }
    emit(
      terminalJob,
      s.runLogFinalPerformance(
        _formatDuration(translationStopwatch.elapsed),
        genuinelyTranslatedBlocks,
        _formatBlocksPerMinute(
          genuinelyTranslatedBlocks,
          translationStopwatch.elapsed,
        ),
        _formatDuration(totalApiElapsed),
        _formatDuration(totalMemoryElapsed),
        memoryRequestCount,
        _formatDuration(totalCacheWriteElapsed),
        cacheWriteCount,
        footnoteBatchCount,
        footnoteRequestCount,
      ),
    );
    try {
      await _cacheStore.saveJobState(
        _resumeStateFromJob(
          jobKey: jobKey,
          inputFingerprint: inputFingerprint,
          job: terminalJob,
          status: terminalStatus.name,
        ),
      );
    } catch (error) {
      // The EPUB is already committed; checkpoint metadata is best effort.
      emit(
        terminalJob,
        s.runLogFinalCheckpointFailed('${error.runtimeType}', outputFilePath),
      );
    }
    return committedResult!;
  }
}

extension _EpubZeroBlockRepacker on EpubChapterTranslator {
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
  }) async {
    void throwIfCancelled() {
      if (cancelToken.isCancelled || (isCancelled?.call() ?? false)) {
        throw const TranslationCancelledException();
      }
    }

    final TranslationJob repackingJob = TranslationJob(
      id: jobId,
      inputPath: inputPath,
      outputPath: outputFilePath,
      status: TranslationJobStatus.running,
      phase: TranslationJobPhase.translation,
      progress: 0.98,
      currentChapter: 'Repacking EPUB',
      completedFiles: 0,
      totalFiles: selectedChapterCount,
      completedBlocks: 0,
      totalBlocks: 0,
      styleProfile: confirmedStyleProfile ?? TranslationStyleProfile.empty,
      styleProfileConfirmed:
          !config.styleProfileEnabled || confirmedStyleProfile != null,
      styleProfileEnabled: config.styleProfileEnabled,
    );
    const String repackingLog =
        'No translatable text blocks were selected. Repacking the EPUB without API requests.';
    // A UI-side progress listener must never abort the repack: swallow
    // callback errors the same way the main path's emit() does.
    try {
      onProgress?.call(repackingJob, repackingLog);
    } catch (error) {
      AppLogger.warn(
        'Progress callback failed (${error.runtimeType}); continuing.',
        tag: 'translate',
      );
    }
    AppLogger.debug(repackingLog, tag: 'translate');
    throwIfCancelled();
    await _repacker.writeTranslatedEpub(
      inputPath: inputPath,
      outputFilePath: outputFilePath,
      config: config,
      chapters: chapters,
      cancelToken: cancelToken,
      isCancelled: isCancelled,
      onProgress: (done, total) {
        if (done % 20 != 0 && done != total) return;
        try {
          onProgress?.call(
            repackingJob.copyWith(
              currentChapter: 'Repacking EPUB ($done/$total)',
            ),
            repackingLog,
          );
        } catch (error) {
          AppLogger.warn(
            'Progress callback failed (${error.runtimeType}); continuing.',
            tag: 'translate',
          );
        }
      },
    );

    final TranslationJob completedJob = repackingJob.copyWith(
      status: TranslationJobStatus.completed,
      progress: 1,
      currentChapter: 'EPUB ready',
      completedFiles: selectedChapterCount,
    );
    final String completedLog =
        'Translation complete. Wrote EPUB with no translatable text blocks to $outputFilePath';
    try {
      onProgress?.call(completedJob, completedLog);
    } catch (error) {
      AppLogger.warn(
        'Progress callback failed (${error.runtimeType}); continuing.',
        tag: 'translate',
      );
    }
    AppLogger.debug(completedLog, tag: 'translate');
    return TranslationRunResult(job: completedJob, chapters: chapters);
  }
}
