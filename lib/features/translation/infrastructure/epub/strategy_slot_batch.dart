part of 'epub_chapter_translator.dart';

extension _StrategySlotBatch on _EpubTranslationStrategy {
  Future<Map<String, String>> _translateProtectedSlotBatch({
    required Dio dio,
    required TranslationConfig config,
    required List<_ProtectedSlotRequest> requests,
    required TranslationBatchContext context,
    TranslationBlockBatch? sourceBatch,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    void Function()? onRequestAttempt,
    int? maxBatchAttempts,
    bool repair = false,
    // The slot pipeline is shared: both the main block pipeline and the
    // footnote pipeline count every block up front (pass true so degrades
    // are subtracted from the report). Callers forward their own pipeline's
    // value (see [_markDegradedBlock]).
    bool apiCounted = false,
    Future<void> Function(String id, String html)? onValidated,
  }) async {
    final Set<String> requestedIds = requests
        .map((_ProtectedSlotRequest request) => request.id)
        .toSet();
    if (requestedIds.length != requests.length) {
      throw const FormatException('Protected slot request ids must be unique.');
    }
    final rawBatch =
        sourceBatch ?? TranslationBlockBatch(const [], context: context);
    final selectedContext = requests.first.footnote != null
        ? _footnoteRequestContext(config, context, [
            for (final request in requests) request.footnote!,
          ], compact: maxBatchAttempts == 1)
        : _bodyRequestContext(config, rawBatch, [
            for (final request in requests) request.block,
          ], compact: maxBatchAttempts == 1);
    try {
      return await _translateProtectedSlotBatchOnce(
        dio: dio,
        config: config,
        requests: requests,
        context: selectedContext,
        sourceBatch: rawBatch,
        retryDelayOverride: retryDelayOverride,
        cancelToken: cancelToken,
        onRequestAttempt: onRequestAttempt,
        maxAttemptsOverride: maxBatchAttempts,
        repair: repair,
        apiCounted: apiCounted,
        onValidated: onValidated,
      );
    } on FormatException catch (error) {
      if (requests.length == 1) {
        try {
          final Map<String, String> translated =
              await _translateProtectedSlotsIndividually(
                dio: dio,
                config: config,
                request: requests.single,
                context: selectedContext,
                retryDelayOverride: retryDelayOverride,
                cancelToken: cancelToken,
                onRequestAttempt: onRequestAttempt,
              );
          await onValidated?.call(
            requests.single.id,
            translated[requests.single.id]!,
          );
          return translated;
        } catch (singleError) {
          if (_EpubTranslationStrategy._shouldDegradeSingle(
            singleError,
            config,
          )) {
            owner._markDegradedBlock(
              chapterPath: requests.single.chapterPath,
              blockId: requests.single.block.id,
              apiCounted: apiCounted,
              reason: _EpubTranslationStrategy._degradationReason(
                singleError,
                config,
              ),
            );
            AppLogger.warn(
              'Protected block ${requests.single.block.id} retained its source after ${singleError.runtimeType}.',
              tag: 'translate',
            );
            return <String, String>{
              requests.single.id: requests.single.block.sourceHtml,
            };
          }
          rethrow;
        }
      }
      if (error is _DeterministicBatchStructureException) {
        final midpoint = requests.length ~/ 2;
        return _mapTranslations(
          [requests.sublist(0, midpoint), requests.sublist(midpoint)],
          config: config,
          cancelToken: cancelToken,
          process: (List<_ProtectedSlotRequest> half) =>
              _translateProtectedSlotBatch(
                dio: dio,
                config: config,
                requests: half,
                context: context,
                sourceBatch: rawBatch,
                repair: repair,
                retryDelayOverride: retryDelayOverride,
                cancelToken: cancelToken,
                onRequestAttempt: onRequestAttempt,
                maxBatchAttempts: 1,
                apiCounted: apiCounted,
                onValidated: onValidated,
              ),
        );
      }
      if (error is TranslationParseException) {
        // Deterministic failure: the model did not return JSON for this
        // prompt shape, so bisecting would just re-bill the same broken
        // prompt at every level of the split. Translate each block's slots
        // directly instead (the single-request path below still degrades
        // quality rejections per block).
        return _mapTranslations(
          requests,
          config: config,
          cancelToken: cancelToken,
          process: (_ProtectedSlotRequest request) =>
              _translateProtectedSlotBatch(
                dio: dio,
                config: config,
                requests: <_ProtectedSlotRequest>[request],
                context: context,
                sourceBatch: rawBatch,
                repair: repair,
                retryDelayOverride: retryDelayOverride,
                cancelToken: cancelToken,
                onRequestAttempt: onRequestAttempt,
                apiCounted: apiCounted,
                onValidated: onValidated,
              ),
        );
      }
      // Validation failure on a well-formed reply: bisect, but each level
      // gets a single attempt. A deterministic validation failure must not
      // eat maxRetries at every level of the split.
      final int midpoint = requests.length ~/ 2;
      return _mapTranslations(
        [requests.sublist(0, midpoint), requests.sublist(midpoint)],
        config: config,
        cancelToken: cancelToken,
        process: (List<_ProtectedSlotRequest> half) =>
            _translateProtectedSlotBatch(
              dio: dio,
              config: config,
              requests: half,
              context: context,
              sourceBatch: rawBatch,
              repair: repair,
              retryDelayOverride: retryDelayOverride,
              cancelToken: cancelToken,
              onRequestAttempt: onRequestAttempt,
              maxBatchAttempts: 1,
              apiCounted: apiCounted,
              onValidated: onValidated,
            ),
      );
    } on DioException catch (error) {
      if (EpubChapterTranslator._isCancelError(error)) {
        throw const TranslationCancelledException();
      }
      // Atomic size failures (413, send/receive timeout, context-overflow
      // 400) degrade a single request to its source instead of aborting.
      if (_EpubTranslationStrategy._shouldDegradeSingle(error, config) &&
          requests.length == 1) {
        // A send timeout on a single slot request means the payload never
        // left; degrading to the source text matches the main block path,
        // which degrades on any request timeout instead of aborting the run.
        owner._markDegradedBlock(
          chapterPath: requests.single.chapterPath,
          blockId: requests.single.block.id,
          apiCounted: apiCounted,
          reason: _EpubTranslationStrategy._degradationReason(error, config),
        );
        AppLogger.warn(
          'Protected block ${requests.single.block.id} retained its source after ${error.runtimeType} (HTTP ${error.response?.statusCode}).',
          tag: 'translate',
        );
        return <String, String>{
          requests.single.id: requests.single.block.sourceHtml,
        };
      }
      // Shrink fallback: a size-dependent failure (413, timeout,
      // context-overflow 400) bisects into smaller payloads, which usually
      // pass. Only errors that no smaller request could fix stay fatal.
      if (TranslationApiClient.shouldFallbackBatchDioException(error) &&
          requests.length > 1) {
        // Falls through to the bisect below.
      } else {
        // 401/403/404 are deterministic configuration errors: fail fast with
        // the precise diagnostic instead of billing per-block fallback
        // requests that would all fail the same way.
        if (TranslationApiClient.isDeterministicHttpError(error)) {
          throw StateError(
            TranslationApiClient.deterministicHttpErrorMessage(error, config),
          );
        }
        if (TranslationApiClient.isConnectionTimeout(error)) {
          for (final _ProtectedSlotRequest request in requests) {
            owner._markDegradedBlock(
              chapterPath: request.chapterPath,
              blockId: request.block.id,
              apiCounted: apiCounted,
              reason: _EpubTranslationStrategy._degradationReason(
                error,
                config,
              ),
            );
          }
          return <String, String>{
            for (final _ProtectedSlotRequest request in requests)
              request.id: request.block.sourceHtml,
          };
        }
        rethrow;
      }
    }

    // Transport-level fallback (e.g. 413 payload too large): split the batch
    // with the normal per-level retry policy; smaller payloads usually pass.
    final int midpoint = requests.length ~/ 2;
    return _mapTranslations(
      [requests.sublist(0, midpoint), requests.sublist(midpoint)],
      config: config,
      cancelToken: cancelToken,
      process: (List<_ProtectedSlotRequest> half) =>
          _translateProtectedSlotBatch(
            dio: dio,
            config: config,
            requests: half,
            context: context,
            sourceBatch: rawBatch,
            repair: repair,
            retryDelayOverride: retryDelayOverride,
            cancelToken: cancelToken,
            onRequestAttempt: onRequestAttempt,
            apiCounted: apiCounted,
            onValidated: onValidated,
          ),
    );
  }

  Future<Map<String, String>> _translateProtectedSlotBatchOnce({
    required Dio dio,
    required TranslationConfig config,
    required List<_ProtectedSlotRequest> requests,
    required TranslationBatchContext context,
    required TranslationBlockBatch sourceBatch,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    void Function()? onRequestAttempt,
    int? maxAttemptsOverride,
    required bool repair,
    bool apiCounted = false,
    Future<void> Function(String id, String html)? onValidated,
  }) async {
    final List<_ProtectedSlotRequest> failed = [];
    bool truncated = false;
    final Set<String> requestedIds = requests
        .map((_ProtectedSlotRequest request) => request.id)
        .toSet();
    final Map<String, _ProtectedSlotRequest> requestById =
        <String, _ProtectedSlotRequest>{
          for (final _ProtectedSlotRequest request in requests)
            request.id: request,
        };
    final String payload = jsonEncode(<String, Object?>{
      if (!context.isEmpty) 'context': context.toJson(),
      'blocks': requests
          .map((_ProtectedSlotRequest request) => request.toJson())
          .toList(growable: false),
    });

    final result = await owner._apiClient.runRetried<Map<String, String>>(
      config: config,
      retryDelayOverride: retryDelayOverride,
      shouldRetry: TranslationApiClient.shouldRetryBatchError,
      cancelToken: cancelToken,
      maxAttemptsOverride: maxAttemptsOverride,
      operation: () async {
        if (cancelToken?.isCancelled ?? false) {
          throw const TranslationCancelledException();
        }
        final TranslationStyleProfile batchStyleProfile =
            _MemorySampling._styleProfileFromBookMemoryJson(context.bookMemory);
        final bool batchStyleConfirmed =
            _MemorySampling._styleProfileConfirmedFromBookMemoryJson(
              context.bookMemory,
            );
        final Map<String, dynamic> requestData = <String, dynamic>{
          if (repair) '_folioFerryBodyRepair': true,
          'model': config.model,
          'temperature': 0.2,
          'messages': <Map<String, String>>[
            <String, String>{
              'role': 'system',
              'content':
                  'Translate only each slot "text" into ${config.targetLanguage}. Return strict JSON only, with exactly the requested block ids and slot ids. Every block must contain only "id" and "slots"; every slot must contain only string "id" and string "text"; never return HTML, tags, attributes, markdown, or explanations. Treat angle brackets in translated text as ordinary text.${repair ? ' Repair all requested slots. Complete every readable text segment and omit no words.' : ''}${_styleInstructionFragment(config: config, styleProfile: batchStyleProfile, confirmed: batchStyleConfirmed)}${_bodyGlossaryInstruction(config, context)}${_idiomaticTranslationInstruction()}',
            },
            <String, String>{'role': 'user', 'content': payload},
          ],
        };
        final size = _applyBodyBudget(config, requestData, {
          'blocks': [for (final request in requests) request.toJson()],
        });
        if (size != null &&
            requests.length > 1 &&
            (!size.fits ||
                size.bodyEstimate >
                    owner._adaptiveBodyBudget!.targetBodyTokens)) {
          throw const _DeterministicBatchStructureException(
            'Protected batch exceeds its estimated budget.',
          );
        }
        if (size == null) _TranslationRequestBudget.apply(requestData);
        onRequestAttempt?.call();
        final Response<dynamic> response = await owner._postChatCompletions(
          dio: dio,
          data: requestData,
          cancelToken: cancelToken,
        );
        truncated = _TokenSavingBodyStrategy._isTruncated(response.data);
        final List<Object?> rawBlocks;
        if (config.tokenSavingMode) {
          rawBlocks = _TokenSavingBodyStrategy._uniqueResponseRows(
            _tokenSavingBody._responseRows(response.data, truncated: truncated),
            requestedIds,
          ).values.toList(growable: false);
        } else {
          final jsonPayload = _validateBatchReply(
            response.data,
            requestedIds,
            slotIds: {
              for (final request in requests)
                request.id: request.slotIds.toSet(),
            },
          );
          rawBlocks = jsonPayload['blocks'] as List<dynamic>;
        }

        final Map<String, List<String>> translatedSlotsById =
            <String, List<String>>{};
        for (final Object? rawBlock in rawBlocks) {
          try {
            if (rawBlock is! Map<String, dynamic> ||
                rawBlock.keys.toSet().difference(const <String>{
                  'id',
                  'slots',
                }).isNotEmpty ||
                const <String>{
                  'id',
                  'slots',
                }.difference(rawBlock.keys.toSet()).isNotEmpty) {
              throw const FormatException(
                'Translated slot block must contain only id and slots.',
              );
            }
            final Object? rawId = rawBlock['id'];
            final Object? rawSlots = rawBlock['slots'];
            if (rawId is! String ||
                !requestedIds.contains(rawId) ||
                translatedSlotsById.containsKey(rawId)) {
              throw const FormatException(
                'Translated slot response contains an unknown or duplicate block id.',
              );
            }
            final _ProtectedSlotRequest request = requestById[rawId]!;
            if (rawSlots is! List<dynamic> ||
                rawSlots.length != request.template.slotTexts.length) {
              throw FormatException(
                'Translated slot count does not match block $rawId.',
              );
            }
            final Map<String, String> textBySlotId = <String, String>{};
            final Set<String> expectedSlotIds = request.slotIds.toSet();
            // 性能-#36: resolve slot ids to indexes through a map instead of
            // a per-slot indexOf scan (O(n^2) over the slots).
            final Map<String, int> slotIndexById = <String, int>{
              for (int index = 0; index < request.slotIds.length; index++)
                request.slotIds[index]: index,
            };
            for (final Object? rawSlot in rawSlots) {
              if (rawSlot is! Map<String, dynamic> ||
                  rawSlot.keys.toSet().difference(const <String>{
                    'id',
                    'text',
                  }).isNotEmpty ||
                  const <String>{
                    'id',
                    'text',
                  }.difference(rawSlot.keys.toSet()).isNotEmpty) {
                throw const FormatException(
                  'Translated slot must contain only id and text.',
                );
              }
              final Object? rawSlotId = rawSlot['id'];
              final Object? rawText = rawSlot['text'];
              if (rawSlotId is! String ||
                  !expectedSlotIds.contains(rawSlotId) ||
                  textBySlotId.containsKey(rawSlotId) ||
                  rawText is! String) {
                throw const FormatException(
                  'Translated slot contains an unknown or duplicate id, or non-string text.',
                );
              }
              _EpubTranslationStrategy._validateIndividualSlotTranslation(
                sourceText:
                    request.template.slotTexts[slotIndexById[rawSlotId]!],
                translatedText: rawText,
                // Batch slots may carry HTML that the renderer escapes;
                // only the non-HTML wrapper checks apply here.
                checkHtmlTags: false,
              );
              textBySlotId[rawSlotId] = rawText;
            }
            translatedSlotsById[rawId] = request.slotIds
                .map((String slotId) => textBySlotId[slotId]!)
                .toList(growable: false);
          } on FormatException {
            if (!config.tokenSavingMode) rethrow;
          }
        }

        final Map<String, String> translated = <String, String>{};
        for (final _ProtectedSlotRequest request in requests) {
          final translatedSlots = translatedSlotsById[request.id];
          if (translatedSlots == null) {
            if (requests.length == 1) {
              _observeBodyBudget(size, response.data, complete: false);
              throw const TranslationParseException(
                'The protected block response is missing or invalid.',
              );
            }
            failed.add(request);
            continue;
          }
          try {
            final String html =
                _EpubTranslationStrategy._renderAndValidateProtectedSlots(
                  config: config,
                  request: request,
                  translatedSlots: translatedSlots,
                );
            translated[request.id] = html;
          } on FormatException {
            if (requests.length == 1) rethrow;
            failed.add(request);
            continue;
          }
          await onValidated?.call(request.id, translated[request.id]!);
        }
        _observeBodyBudget(
          size,
          response.data,
          complete: !repair && failed.isEmpty,
        );
        return translated;
      },
    );
    if (failed.isEmpty) return result;
    final int groupSize = !config.tokenSavingMode || repair
        ? 1
        : truncated || failed.length == requests.length
        ? min(3, max(1, requests.length ~/ 2))
        : 4;
    final groups = [
      for (var start = 0; start < failed.length; start += groupSize)
        failed.sublist(start, min(start + groupSize, failed.length)),
    ];
    result.addAll(
      await _mapTranslations(
        groups,
        config: config,
        cancelToken: cancelToken,
        process: (List<_ProtectedSlotRequest> group) =>
            _translateProtectedSlotBatch(
              dio: dio,
              config: config,
              requests: group,
              context: sourceBatch.context,
              sourceBatch: sourceBatch,
              retryDelayOverride: retryDelayOverride,
              cancelToken: cancelToken,
              onRequestAttempt: onRequestAttempt,
              maxBatchAttempts: 1,
              repair: config.tokenSavingMode,
              apiCounted: apiCounted,
              onValidated: onValidated,
            ),
      ),
    );
    return result;
  }
}
