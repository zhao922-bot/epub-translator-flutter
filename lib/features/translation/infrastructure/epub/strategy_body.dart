part of 'epub_chapter_translator.dart';

extension _StrategyBody on _EpubTranslationStrategy {
  Future<List<String>> translateBlockBatch({
    required Dio dio,
    required TranslationConfig config,
    required TranslationBlockBatch batch,
    String? chapterPath,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    int? fallbackWindow,
    Future<void> Function(String id, String html)? onValidated,
    _ReadReusableBody? readReusable,
    _RememberReusableBody? rememberReusable,
  }) async {
    final parts = _BodyBatchParts();
    final htmlBlocks = parts.htmlBlocks;
    final plainText = parts.plainText;
    final slotRequests = parts.slotRequests;
    final Map<String, String> translatedById = <String, String>{};
    final blocksById = {for (final block in batch.blocks) block.id: block};
    final Future<void> Function(String, String)? onDraftValidated =
        !config.semanticQualityCheck
        ? onValidated
        : _persistDraftsBeforeReview(config)
        ? (id, html) => owner._semanticReviewer.writeDraft(
            config,
            chapterPath ?? '',
            blocksById[id]!,
            batch.context,
            html,
          )
        : null;
    for (final ExtractedBlock block in batch.blocks) {
      if (config.semanticQualityCheck) {
        final draft = await owner._semanticReviewer.readDraft(
          config,
          chapterPath ?? '',
          block,
          batch.context,
        );
        owner._run.throwIfCancelled();
        if (draft != null) {
          translatedById[block.id] = draft;
          continue;
        }
      }
      parts.add(block, config, chapterPath ?? '');
    }

    if (htmlBlocks.isNotEmpty) {
      final List<String> translatedHtml = await translateHtmlBlockBatch(
        dio: dio,
        config: config,
        chapterPath: chapterPath,
        batch: config.tokenSavingMode
            ? _batchSubset(batch, htmlBlocks)
            : TranslationBlockBatch(htmlBlocks, context: batch.context),
        retryDelayOverride: retryDelayOverride,
        cancelToken: cancelToken,
        fallbackWindow: fallbackWindow,
        onValidated: onDraftValidated,
        plainText: plainText,
        readReusable: config.semanticQualityCheck ? null : readReusable,
        rememberReusable: config.semanticQualityCheck ? null : rememberReusable,
      );
      for (int index = 0; index < htmlBlocks.length; index += 1) {
        translatedById[htmlBlocks[index].id] = translatedHtml[index];
      }
    }
    if (slotRequests.isNotEmpty) {
      translatedById.addAll(
        await _translateProtectedSlotBatch(
          dio: dio,
          config: config,
          requests: slotRequests,
          context: batch.context,
          sourceBatch: batch,
          retryDelayOverride: retryDelayOverride,
          cancelToken: cancelToken,
          apiCounted: true,
          onValidated: onDraftValidated,
        ),
      );
    }
    if (config.semanticQualityCheck) {
      await owner._semanticReviewer.review(
        dio: dio,
        config: config,
        batch: batch,
        translations: translatedById,
        chapterPath: chapterPath ?? '',
        cancelToken: cancelToken,
      );
      for (final block in batch.blocks) {
        if (!owner._isDegradedBlock(
              chapterPath: chapterPath ?? '',
              blockId: block.id,
            ) &&
            !owner._run.isUnreviewed(chapterPath ?? '', block.id)) {
          await onValidated?.call(block.id, translatedById[block.id]!);
        }
      }
    }
    return batch.blocks
        .map((ExtractedBlock block) => translatedById[block.id]!)
        .toList(growable: false);
  }

  Future<List<String>> translateHtmlBlockBatch({
    required Dio dio,
    required TranslationConfig config,
    required TranslationBlockBatch batch,
    String? chapterPath,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    int? fallbackWindow,
    Future<void> Function(String id, String html)? onValidated,
    required Map<String, _PlainBodyText> plainText,
    _ReadReusableBody? readReusable,
    _RememberReusableBody? rememberReusable,
  }) async {
    if (config.tokenSavingMode && batch.blocks.isNotEmpty) {
      return _tokenSavingBody.translate(
        dio: dio,
        config: config,
        batch: batch,
        plainText: plainText,
        chapterPath: chapterPath,
        retryDelayOverride: retryDelayOverride,
        cancelToken: cancelToken,
        fallbackWindow: fallbackWindow,
        onValidated: onValidated,
        readReusable: readReusable,
        rememberReusable: rememberReusable,
      );
    }
    final Map<String, dynamic> payloadMap = <String, dynamic>{
      if (!batch.context.isEmpty) 'context': batch.context.toJson(),
      'blocks': batch.blocks
          .map(
            (ExtractedBlock block) => <String, String>{
              'id': block.id,
              'html': block.sourceHtml,
            },
          )
          .toList(),
    };
    final String payload = jsonEncode(payloadMap);

    try {
      final _BatchParseOutcome
      parsed = await owner._apiClient.runRetried<_BatchParseOutcome>(
        config: config,
        retryDelayOverride: retryDelayOverride,
        shouldRetry: TranslationApiClient.shouldRetryBatchError,
        cancelToken: cancelToken,
        operation: () async {
          if (cancelToken?.isCancelled ?? false) {
            throw const TranslationCancelledException();
          }
          final TranslationStyleProfile batchStyleProfile =
              _MemorySampling._styleProfileFromBookMemoryJson(
                batch.context.bookMemory,
              );
          final bool batchStyleConfirmed =
              _MemorySampling._styleProfileConfirmedFromBookMemoryJson(
                batch.context.bookMemory,
              );
          final Map<String, dynamic> requestData = <String, dynamic>{
            'model': config.model,
            'temperature': 0.2,
            'messages': <Map<String, String>>[
              <String, String>{
                'role': 'system',
                'content':
                    'You translate EPUB HTML fragments into ${config.targetLanguage}. The user payload may include read-only context before and after the requested blocks plus a compact bookMemory summary of earlier chapters. Use that context only for continuity, pronouns, tone, terminology, and paragraph flow. Reuse canonical bookMemory glossary targets for repeated names and brands; never alternate transliteration with paraphrases. Honor known family relationships; do not guess gender or older/younger status from unqualified English nouns. Choose ambiguous plant, object, historical and medical terms from context, without adding unsupported specificity. Translate only items in "blocks"; never include context items in the response. Return strict JSON only. Preserve every HTML tag, attribute, entity, footnote marker, and inline emphasis. Translate only human-readable text. The response must be a JSON object with a "blocks" array. Each array item must contain the original "id" and the translated HTML in "html". Do not omit any block and keep the same order.${_styleInstructionFragment(config: config, styleProfile: batchStyleProfile, confirmed: batchStyleConfirmed)}${owner._apiClient.lockedGlossaryInstruction(config)}${_idiomaticTranslationInstruction()}',
              },
              <String, String>{'role': 'user', 'content': payload},
            ],
          };
          final Response<dynamic> response = await owner._postChatCompletions(
            dio: dio,
            data: requestData,
            cancelToken: cancelToken,
          );

          // The validator returns the already-parsed payload: decoding the
          // same reply again would double the JSON parse cost per batch.
          final Map<String, dynamic> jsonPayload = _validateBatchReply(
            response.data,
            batch.blocks.map((b) => b.id).toSet(),
          );
          final List<dynamic> blocksJson =
              jsonPayload['blocks'] as List<dynamic>;

          final Map<String, String> translatedById = <String, String>{};
          final Set<String> requestedIds = batch.blocks
              .map((block) => block.id)
              .toSet();
          if (requestedIds.length != batch.blocks.length) {
            throw const FormatException('Requested block ids must be unique.');
          }
          for (final Map<String, dynamic> item
              in blocksJson.cast<Map<String, dynamic>>()) {
            final String id = item['id'] as String;
            final Object? html = item['html'];
            if (id.isEmpty) {
              throw const FormatException(
                'Translated batch item is missing id.',
              );
            }
            // An empty or missing html is a per-block failure, not a batch
            // failure: leave it unrecorded so the per-block loop below
            // routes only this block to the individual retry instead of
            // re-billing every healthy block in the batch.
            if (html is String && html.trim().isNotEmpty) {
              translatedById[id] = html.trim();
            }
          }

          final Map<String, String> okById = <String, String>{};
          // This response was already paid for. Drain independent validated
          // writes even when paused. Keep review callbacks serial, and retain
          // source order for the failed subset sent to individual retries.
          final failures = await const TranslationWorkQueue()
              .map<ExtractedBlock, ExtractedBlock?>(
                batch.blocks,
                concurrency: config.semanticQualityCheck || onValidated == null
                    ? 1
                    : 4,
                waitForResume: false,
                process: (block, _) async {
                  try {
                    final String? translated = translatedById[block.id];
                    if (translated == null || translated.isEmpty) {
                      throw const FormatException(
                        'A translated block is missing from the batch response.',
                      );
                    }
                    final String locked =
                        EpubChapterTranslator._lockAndValidateTranslatedBlock(
                          config: config,
                          block: block,
                          translatedHtml: translated,
                        );
                    okById[block.id] = locked;
                    await onValidated?.call(block.id, locked);
                    return null;
                  } on FormatException {
                    // Both structure and quality failures are local to this item.
                    return block;
                  }
                },
              );
          return _BatchParseOutcome(
            okById: okById,
            failedBlocks: failures.whereType<ExtractedBlock>().toList(),
          );
        },
      );
      if (parsed.failedBlocks.isNotEmpty) {
        final TranslationStyleProfile fallbackStyleProfile =
            _MemorySampling._styleProfileFromBookMemoryJson(
              batch.context.bookMemory,
            );
        final bool fallbackConfirmed =
            _MemorySampling._styleProfileConfirmedFromBookMemoryJson(
              batch.context.bookMemory,
            );
        final List<String> retried = await translateBlocksIndividually(
          dio: dio,
          config: config,
          batch: TranslationBlockBatch(
            parsed.failedBlocks,
            context: batch.context,
          ),
          chapterPath: chapterPath,
          styleProfile: fallbackStyleProfile,
          styleProfileConfirmed: fallbackConfirmed,
          retryDelayOverride: retryDelayOverride,
          fallbackWindow: fallbackWindow,
          cancelToken: cancelToken,
          onValidated: onValidated,
        );
        for (int index = 0; index < parsed.failedBlocks.length; index += 1) {
          parsed.okById[parsed.failedBlocks[index].id] = retried[index];
        }
      }
      return <String>[
        for (final ExtractedBlock block in batch.blocks)
          parsed.okById[block.id]!,
      ];
    } on DioException catch (error) {
      if (EpubChapterTranslator._isCancelError(error)) {
        throw const TranslationCancelledException();
      }
      // Shrink fallback first: a context-overflow 400 (or 413 / send-receive
      // timeout) is payload-size dependent, so per-block requests can still
      // succeed. Only errors that no smaller request could fix stay fatal.
      if (TranslationApiClient.shouldFallbackBatchDioException(error)) {
        final TranslationStyleProfile fallbackStyleProfile =
            _MemorySampling._styleProfileFromBookMemoryJson(
              batch.context.bookMemory,
            );
        final bool fallbackConfirmed =
            _MemorySampling._styleProfileConfirmedFromBookMemoryJson(
              batch.context.bookMemory,
            );
        return translateBlocksIndividually(
          dio: dio,
          config: config,
          batch: batch,
          chapterPath: chapterPath,
          styleProfile: fallbackStyleProfile,
          styleProfileConfirmed: fallbackConfirmed,
          retryDelayOverride: retryDelayOverride,
          cancelToken: cancelToken,
          fallbackWindow: fallbackWindow,
          onValidated: onValidated,
        );
      }
      if (TranslationApiClient.isDeterministicHttpError(error)) {
        throw StateError(
          TranslationApiClient.deterministicHttpErrorMessage(error, config),
        );
      }
      if (TranslationApiClient.isConnectionTimeout(error)) {
        for (final ExtractedBlock block in batch.blocks) {
          owner._markDegradedBlock(
            chapterPath: chapterPath ?? '',
            blockId: block.id,
            apiCounted: true,
            reason: _EpubTranslationStrategy._degradationReason(error, config),
          );
        }
        return batch.blocks
            .map((ExtractedBlock block) => block.sourceHtml)
            .toList(growable: false);
      }
      rethrow;
    } on FormatException catch (_) {
      final TranslationStyleProfile fallbackStyleProfile =
          _MemorySampling._styleProfileFromBookMemoryJson(
            batch.context.bookMemory,
          );
      final bool fallbackConfirmed =
          _MemorySampling._styleProfileConfirmedFromBookMemoryJson(
            batch.context.bookMemory,
          );
      return translateBlocksIndividually(
        dio: dio,
        config: config,
        batch: batch,
        chapterPath: chapterPath,
        styleProfile: fallbackStyleProfile,
        styleProfileConfirmed: fallbackConfirmed,
        retryDelayOverride: retryDelayOverride,
        cancelToken: cancelToken,
        fallbackWindow: fallbackWindow,
        onValidated: onValidated,
      );
    }
  }

  Future<List<String>> translateBlocksIndividually({
    required Dio dio,
    required TranslationConfig config,
    required TranslationBlockBatch batch,
    String? chapterPath,
    required TranslationStyleProfile styleProfile,
    required bool styleProfileConfirmed,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    bool Function()? isCancelled,
    int? fallbackWindow,
    Future<void> Function(String id, String html)? onValidated,
  }) {
    final int limit = fallbackWindow ?? config.maxConcurrent;
    return const TranslationWorkQueue().map<ExtractedBlock, String>(
      batch.blocks,
      concurrency: limit,
      throwIfCancelled: () {
        if (cancelToken?.isCancelled == true ||
            (isCancelled?.call() ?? false)) {
          throw const TranslationCancelledException();
        }
        owner._run.throwIfCancelled();
      },
      process: (ExtractedBlock block, int index) async {
        try {
          final String translated = await _translateBlock(
            dio: dio,
            config: config,
            block: block,
            context: _bodyRequestContext(config, batch, [block], compact: true),
            chapterPath: chapterPath,
            retryDelayOverride: retryDelayOverride,
            cancelToken: cancelToken,
            styleProfile: styleProfile,
            styleProfileConfirmed: styleProfileConfirmed,
          );
          if (!owner._isDegradedBlock(
            chapterPath: chapterPath ?? '',
            blockId: block.id,
          )) {
            await onValidated?.call(block.id, translated);
          }
          return translated;
        } on TranslationBookBudgetException {
          rethrow;
        } catch (error) {
          if (error is TranslationCancelledException ||
              EpubChapterTranslator._isCancelError(error) ||
              error is StateError) {
            rethrow;
          }
          owner._markDegradedBlock(
            chapterPath: chapterPath ?? '',
            blockId: block.id,
            apiCounted: true,
            reason: _EpubTranslationStrategy._degradationReason(error, config),
          );
          AppLogger.warn(
            'Block ${block.id} kept its source text after repeated '
            'failures (${error.runtimeType}).',
            tag: 'translate',
          );
          return block.sourceHtml;
        }
      },
    );
  }
}
