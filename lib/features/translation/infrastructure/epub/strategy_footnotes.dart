part of 'epub_chapter_translator.dart';

extension _StrategyFootnotes on _EpubTranslationStrategy {
  Future<Map<String, String>> _translateFootnoteBatch({
    required Dio dio,
    required TranslationConfig config,
    required FootnoteTranslationBatch batch,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    void Function()? onRequestAttempt,
    Future<void> Function(String id, String html)? onValidated,
  }) async {
    if (!config.semanticQualityCheck) {
      return _translateFootnoteBatchRaw(
        dio: dio,
        config: config,
        batch: batch,
        retryDelayOverride: retryDelayOverride,
        cancelToken: cancelToken,
        onRequestAttempt: onRequestAttempt,
        onValidated: onValidated,
      );
    }
    final translations = <String, String>{};
    final pending = <FootnoteBlockReference>[];
    for (final reference in batch.references) {
      final draft = await owner._semanticReviewer.readDraft(
        config,
        reference.chapter.path,
        reference.block,
        batch.context,
      );
      owner._run.throwIfCancelled();
      if (draft == null) {
        pending.add(reference);
      } else {
        translations[reference.requestId] = draft;
      }
    }
    if (pending.isNotEmpty) {
      final referencesById = {
        for (final reference in pending) reference.requestId: reference,
      };
      translations.addAll(
        await _translateFootnoteBatchRaw(
          dio: dio,
          config: config,
          batch: FootnoteTranslationBatch(pending, context: batch.context),
          retryDelayOverride: retryDelayOverride,
          cancelToken: cancelToken,
          onRequestAttempt: onRequestAttempt,
          onValidated: _persistDraftsBeforeReview(config)
              ? (id, html) {
                  final reference = referencesById[id]!;
                  return owner._semanticReviewer.writeDraft(
                    config,
                    reference.chapter.path,
                    reference.block,
                    batch.context,
                    html,
                  );
                }
              : null,
        ),
      );
    }
    await owner._semanticReviewer.reviewFootnotes(
      dio: dio,
      config: config,
      batch: batch,
      translations: translations,
      cancelToken: cancelToken,
    );
    for (final reference in batch.references) {
      if (!owner._isDegradedBlock(
            chapterPath: reference.chapter.path,
            blockId: reference.block.id,
          ) &&
          !owner._run.isUnreviewed(
            reference.chapter.path,
            reference.block.id,
          )) {
        await onValidated?.call(
          reference.requestId,
          translations[reference.requestId]!,
        );
      }
    }
    return translations;
  }

  Future<Map<String, String>> _translateFootnoteBatchRaw({
    required Dio dio,
    required TranslationConfig config,
    required FootnoteTranslationBatch batch,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    void Function()? onRequestAttempt,
    Future<void> Function(String id, String html)? onValidated,
  }) async {
    final Set<String> requestedIds = batch.references
        .map((FootnoteBlockReference reference) => reference.requestId)
        .toSet();
    if (requestedIds.length != batch.references.length) {
      throw const FormatException(
        'Cross-file footnote request ids must be unique.',
      );
    }

    final List<FootnoteBlockReference> htmlReferences =
        <FootnoteBlockReference>[];
    final List<_ProtectedSlotRequest> slotRequests = <_ProtectedSlotRequest>[];
    for (final FootnoteBlockReference reference in batch.references) {
      final ProtectedAnchorTextSlots? template =
          _EpubTranslationStrategy._tryParseProtectedSlots(
            reference.block.sourceHtml,
          );
      if (template != null && template.hasProtectedAnchors) {
        slotRequests.add(
          _ProtectedSlotRequest(
            id: reference.requestId,
            block: reference.block,
            template: template,
            chapterPath: reference.chapter.path,
            footnote: reference,
          ),
        );
        continue;
      }
      htmlReferences.add(reference);
    }

    final Map<String, String> translatedById = <String, String>{};
    if (htmlReferences.isNotEmpty) {
      try {
        translatedById.addAll(
          await _translateFootnoteHtmlBatch(
            dio: dio,
            config: config,
            references: htmlReferences,
            context: batch.context,
            retryDelayOverride: retryDelayOverride,
            cancelToken: cancelToken,
            onRequestAttempt: onRequestAttempt,
            onValidated: onValidated,
          ),
        );
      } on DioException catch (error) {
        if (EpubChapterTranslator._isCancelError(error)) {
          throw const TranslationCancelledException();
        }
        // Shrink fallback first: a context-overflow 400 (or 413 /
        // send-receive timeout) is payload-size dependent, so per-reference
        // requests can still succeed. Only errors that no smaller request
        // could fix stay fatal. Matches the main block path (:344) and the
        // protected-slot path (:1248).
        //
        // A lone oversized payload takes the direct fast path: one reference
        // cannot shrink further, so re-sending it would only burn a doomed
        // request.
        final bool loneOversizedPayload =
            htmlReferences.length == 1 &&
            (error.response?.statusCode == 413 ||
                TranslationApiClient.isContextOverflowError(error));
        if (!loneOversizedPayload &&
            TranslationApiClient.shouldFallbackBatchDioException(error)) {
          // Send and receive timeouts degrade alike: a receive timeout on a
          // large batch can be payload related, and a send timeout means
          // the payload never left — retrying each reference on its own
          // (one that still fails degrades to its source HTML) matches
          // the main block path, which degrades on any request timeout.
          // A context-overflow 400 or 413 is likewise payload-size
          // dependent: smaller per-reference requests can still succeed.
          // Retry each reference independently; one that still fails
          // degrades to its source HTML and is reported with the run.
          translatedById.addAll(
            await _mapTranslations(
              htmlReferences,
              config: config,
              cancelToken: cancelToken,
              process: (FootnoteBlockReference reference) async {
                try {
                  return await _translateFootnoteHtmlBatch(
                    dio: dio,
                    config: config,
                    references: <FootnoteBlockReference>[reference],
                    context: batch.context,
                    retryDelayOverride: retryDelayOverride,
                    cancelToken: cancelToken,
                    onRequestAttempt: onRequestAttempt,
                    onValidated: onValidated,
                  );
                } catch (singleError) {
                  if (!_EpubTranslationStrategy._shouldDegradeSingle(
                    singleError,
                    config,
                  )) {
                    rethrow;
                  }
                  owner._markDegradedBlock(
                    chapterPath: reference.chapter.path,
                    blockId: reference.block.id,
                    apiCounted: true,
                    reason: _EpubTranslationStrategy._degradationReason(
                      singleError,
                      config,
                    ),
                  );
                  AppLogger.warn(
                    'Footnote ${reference.requestId} retained its source after ${singleError.runtimeType}.',
                    tag: 'translate',
                  );
                  return {reference.requestId: reference.block.sourceHtml};
                }
              },
            ),
          );
        } else {
          // 401/403/404 and non-overflow 400s are deterministic
          // configuration errors: fail fast with the precise localized
          // diagnostic instead of burning per-reference fallback requests
          // that would all fail the same way.
          if (!loneOversizedPayload &&
              TranslationApiClient.isDeterministicHttpError(error)) {
            throw StateError(
              TranslationApiClient.deterministicHttpErrorMessage(error, config),
            );
          }
          if (TranslationApiClient.isConnectionTimeout(error) ||
              loneOversizedPayload) {
            // A connection timeout is endpoint-wide rather than
            // payload-size related. The batch already retried once, so
            // retain its source blocks instead of multiplying the outage
            // into per-block calls.
            for (final FootnoteBlockReference reference in htmlReferences) {
              owner._markDegradedBlock(
                chapterPath: reference.chapter.path,
                blockId: reference.block.id,
                apiCounted: true,
                reason: _EpubTranslationStrategy._degradationReason(
                  error,
                  config,
                ),
              );
              translatedById[reference.requestId] = reference.block.sourceHtml;
              AppLogger.warn(
                'Footnote ${reference.requestId} retained its source (HTTP ${error.response?.statusCode}, ${error.type}).',
                tag: 'translate',
              );
            }
          } else {
            rethrow;
          }
        }
      } on FormatException catch (error) {
        // A malformed model reply is usually deterministic for the same
        // prompt, so the whole batch is not re-sent. Retry each reference
        // on its own; one that still comes back malformed degrades to its
        // source HTML and is reported with the run instead of aborting the
        // whole book.
        if (htmlReferences.length > 1) {
          // Deterministic schema errors immediately lower payload complexity.
          // Binary splitting preserves the existing verified split contract,
          // with no identical whole-batch retry.
          final middle = htmlReferences.length ~/ 2;
          translatedById.addAll(
            await _mapTranslations(
              [
                htmlReferences.sublist(0, middle),
                htmlReferences.sublist(middle),
              ],
              config: config,
              cancelToken: cancelToken,
              process: (List<FootnoteBlockReference> part) =>
                  (_persistDraftsBeforeReview(config)
                  ? _translateFootnoteBatchRaw
                  : _translateFootnoteBatch)(
                    dio: dio,
                    config: config,
                    batch: FootnoteTranslationBatch(
                      part,
                      context: batch.context,
                    ),
                    retryDelayOverride: retryDelayOverride,
                    cancelToken: cancelToken,
                    onRequestAttempt: onRequestAttempt,
                    onValidated: onValidated,
                  ),
            ),
          );
        } else {
          // Single reference: retryable format failures exhausted runRetried;
          // deterministic TranslationParseException failures skipped retries.
          // Neither path benefits from another identical request cycle, so
          // degrade directly to the source HTML.
          final FootnoteBlockReference reference = htmlReferences.single;
          owner._markDegradedBlock(
            chapterPath: reference.chapter.path,
            blockId: reference.block.id,
            apiCounted: true,
            reason: _EpubTranslationStrategy._degradationReason(error, config),
          );
          translatedById[reference.requestId] = reference.block.sourceHtml;
          AppLogger.warn(
            'Footnote ${reference.requestId} retained its source after FormatException.',
            tag: 'translate',
          );
        }
      }
    }
    if (slotRequests.isNotEmpty) {
      translatedById.addAll(
        await _translateProtectedSlotBatch(
          dio: dio,
          config: config,
          requests: slotRequests,
          context: batch.context,
          apiCounted: true,
          retryDelayOverride: retryDelayOverride,
          cancelToken: cancelToken,
          onRequestAttempt: onRequestAttempt,
          onValidated: onValidated,
        ),
      );
    }
    return <String, String>{
      for (final FootnoteBlockReference reference in batch.references)
        reference.requestId: translatedById[reference.requestId]!,
    };
  }

  Future<Map<String, String>> _translateFootnoteHtmlBatch({
    required Dio dio,
    required TranslationConfig config,
    required List<FootnoteBlockReference> references,
    required TranslationBatchContext context,
    bool compact = false,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    void Function()? onRequestAttempt,
    Future<void> Function(String id, String html)? onValidated,
  }) async {
    final List<FootnoteBlockReference> failed = [];
    final selectedContext = _footnoteRequestContext(
      config,
      context,
      references,
      compact: compact,
    );
    final Set<String> requestedIds = references
        .map((FootnoteBlockReference reference) => reference.requestId)
        .toSet();
    final Map<String, dynamic> payloadMap = <String, dynamic>{
      if (!selectedContext.isEmpty) 'context': selectedContext.toJson(),
      'blocks': references
          .map(
            (FootnoteBlockReference reference) => <String, String>{
              'id': reference.requestId,
              'html': reference.block.sourceHtml,
            },
          )
          .toList(),
    };
    final String payload = jsonEncode(payloadMap);

    final translated = await owner._apiClient.runRetried<Map<String, String>>(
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
              selectedContext.bookMemory,
            );
        final bool batchStyleConfirmed =
            _MemorySampling._styleProfileConfirmedFromBookMemoryJson(
              selectedContext.bookMemory,
            );
        final Map<String, dynamic> requestData = <String, dynamic>{
          'model': config.model,
          'temperature': 0.2,
          'messages': <Map<String, String>>[
            <String, String>{
              'role': 'system',
              'content':
                  'You translate EPUB HTML fragments into ${config.targetLanguage}. The user payload may include a compact read-only bookMemory summary. Use that context only for terminology and style. Translate only items in "blocks". Return strict JSON only. Preserve every HTML tag, attribute, entity, footnote marker, link target, and inline emphasis. Translate only human-readable text. The response must be a JSON object with a "blocks" array. Each array item must contain exactly one original request "id" and the translated HTML in "html". Return every requested id exactly once.${_styleInstructionFragment(config: config, styleProfile: batchStyleProfile, confirmed: batchStyleConfirmed)}${_bodyGlossaryInstruction(config, selectedContext)}${_idiomaticTranslationInstruction()}',
            },
            <String, String>{'role': 'user', 'content': payload},
          ],
        };
        final size = _applyBodyBudget(config, requestData, {
          'blocks': payloadMap['blocks'],
        });
        if (size != null && references.length > 1 && !size.fits) {
          throw const _LocalBodyLimitException();
        }
        if (size == null) _TranslationRequestBudget.apply(requestData);
        Future<Response<dynamic>> send() {
          onRequestAttempt?.call();
          return owner._postChatCompletions(
            dio: dio,
            data: requestData,
            cancelToken: cancelToken,
          );
        }

        var response = await send();
        if (size != null &&
            references.length == 1 &&
            _TokenSavingBodyStrategy._isTruncated(response.data) &&
            size.wireOutput < size.maximumOutput) {
          _observeBodyBudget(size, response.data);
          requestData['max_tokens'] = min(
            size.maximumOutput,
            max(
              size.wireOutput * 2,
              _AdaptiveBodyBudget.isReasoningOnly(response.data) ? 4096 : 256,
            ),
          );
          response = await send();
        }
        final List<Object?> rawBlocks;
        if (config.tokenSavingMode) {
          rawBlocks = _TokenSavingBodyStrategy._uniqueResponseRows(
            _tokenSavingBody._responseRows(
              response.data,
              truncated: _TokenSavingBodyStrategy._isTruncated(response.data),
            ),
            requestedIds,
          ).values.toList(growable: false);
        } else {
          rawBlocks =
              _validateBatchReply(response.data, requestedIds)['blocks']
                  as List<dynamic>;
        }

        final Map<String, String> rawTranslatedById = <String, String>{};
        for (final Map<String, dynamic> item
            in rawBlocks.cast<Map<String, dynamic>>()) {
          final String rawId = item['id'] as String;
          final Object? rawHtml = item.length == 2 || !config.tokenSavingMode
              ? item['html']
              : null;
          if (rawId.isEmpty) {
            throw const FormatException(
              'Translated footnote batch item is missing id.',
            );
          }
          // An empty or missing html is a per-reference failure: leave it
          // unrecorded so the per-reference loop below retries only this
          // footnote instead of re-billing the whole batch.
          if (rawHtml is String && rawHtml.trim().isNotEmpty) {
            rawTranslatedById[rawId] = rawHtml.trim();
          }
        }

        final Map<String, String> translatedById = <String, String>{};
        for (final FootnoteBlockReference reference in references) {
          try {
            final String? translated = rawTranslatedById[reference.requestId];
            if (translated == null) {
              throw FormatException(
                'Translated footnote ${reference.requestId} is missing from the batch response.',
              );
            }
            final String locked =
                EpubChapterTranslator._lockAndValidateTranslatedBlock(
                  config: config,
                  block: reference.block,
                  translatedHtml: translated,
                );
            translatedById[reference.requestId] = locked;
          } on FormatException {
            if (references.length == 1) {
              if (!config.tokenSavingMode) rethrow;
              _observeBodyBudget(size, response.data, complete: false);
              throw const TranslationParseException(
                'The footnote response is missing or invalid.',
              );
            }
            failed.add(reference);
            continue;
          }
          await onValidated?.call(
            reference.requestId,
            translatedById[reference.requestId]!,
          );
        }
        _observeBodyBudget(size, response.data, complete: failed.isEmpty);
        return translatedById;
      },
    );
    translated.addAll(
      await _mapTranslations(
        failed,
        config: config,
        cancelToken: cancelToken,
        process: (FootnoteBlockReference reference) async {
          try {
            return await _translateFootnoteHtmlBatch(
              dio: dio,
              config: config,
              references: [reference],
              context: context,
              compact: true,
              retryDelayOverride: retryDelayOverride,
              cancelToken: cancelToken,
              onRequestAttempt: onRequestAttempt,
              onValidated: onValidated,
            );
          } catch (error) {
            if (!_EpubTranslationStrategy._shouldDegradeSingle(error, config)) {
              rethrow;
            }
            owner._markDegradedBlock(
              chapterPath: reference.chapter.path,
              blockId: reference.block.id,
              apiCounted: true,
              reason: _EpubTranslationStrategy._degradationReason(
                error,
                config,
              ),
            );
            return {reference.requestId: reference.block.sourceHtml};
          }
        },
      ),
    );
    return translated;
  }
}
