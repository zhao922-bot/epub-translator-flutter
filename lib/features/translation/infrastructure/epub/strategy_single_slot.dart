part of 'epub_chapter_translator.dart';

extension _StrategySingleSlot on _EpubTranslationStrategy {
  Future<Map<String, String>> _translateProtectedSlotsIndividually({
    required Dio dio,
    required TranslationConfig config,
    required _ProtectedSlotRequest request,
    required TranslationBatchContext context,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    void Function()? onRequestAttempt,
  }) async {
    // A manual retry loop instead of runRetried so that (a) a whole-round
    // retry carries the previous failure reason into the prompt — like
    // _translateBlock's [RETRY] instruction, a blind re-send of the same
    // prompt usually reproduces the same rejection — and (b) a repeated
    // *identical* render/quality failure stops re-billing the whole round:
    // the model is deterministically reproducing the rejected shape, so
    // further rounds would just burn tokens. The caller then degrades the
    // block instead of aborting the book.
    final Set<String> seenFailureSignatures = <String>{};
    String? retryReason;
    for (int attempt = 1; ; attempt += 1) {
      try {
        if (cancelToken?.isCancelled ?? false) {
          throw const TranslationCancelledException();
        }
        return await _translateProtectedSlotsIndividuallyOnce(
          dio: dio,
          config: config,
          request: request,
          context: context,
          retryDelayOverride: retryDelayOverride,
          cancelToken: cancelToken,
          onRequestAttempt: onRequestAttempt,
          retryReason: retryReason,
        );
      } on TranslationBookBudgetException {
        rethrow;
      } catch (error, stackTrace) {
        if (error is TranslationCancelledException ||
            EpubChapterTranslator._isCancelError(error)) {
          throw const TranslationCancelledException();
        }
        // Transport retries belong exclusively to the per-slot retry layer.
        final bool retryable = error is _ProtectedSlotRenderException;
        final int maxAttempts = TranslationApiClient.maxAttemptsForError(
          config,
          error,
        );
        final String signature = owner
            ._safeErrorText(error, config)
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        final bool repeatedDeterministic =
            error is FormatException &&
            error is! TranslationParseException &&
            !seenFailureSignatures.add(signature);
        if (!retryable || repeatedDeterministic || attempt >= maxAttempts) {
          Error.throwWithStackTrace(error, stackTrace);
        }
        retryReason = signature;
        await TranslationApiClient.delayUnlessCancelled(
          retryDelayOverride ??
              TranslationApiClient.retryDelayForError(config, error, attempt),
          cancelToken: cancelToken,
        );
      }
    }
  }

  Future<Map<String, String>> _translateProtectedSlotsIndividuallyOnce({
    required Dio dio,
    required TranslationConfig config,
    required _ProtectedSlotRequest request,
    required TranslationBatchContext context,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    void Function()? onRequestAttempt,
    String? retryReason,
  }) async {
    // 性能-#37: normalize the block's source text once; every per-slot
    // request below would otherwise renormalize the whole block (O(K×M)).
    final String normalizedBlockText = request.block.sourceText
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ');
    // 性能-#50: normalize each slot text once per block. Per-slot context
    // location reuses these instead of each slot renormalizing all
    // previous slots (K(K-1)/2 total).
    final List<String> normalizedSlotTexts = request.template.slotTexts
        .map((String s) => s.trim().replaceAll(RegExp(r'\s+'), ' '))
        .toList(growable: false);
    // Cache spans in order before concurrent requests/retries start. A missing
    // span keeps later slots on the historical leading-window fallback.
    int fromIndex = 0;
    final List<int> slotStarts = <int>[];
    for (final String needle in normalizedSlotTexts) {
      if (needle.isEmpty || fromIndex < 0) {
        slotStarts.add(-1);
        continue;
      }
      final int found = normalizedBlockText.indexOf(needle, fromIndex);
      slotStarts.add(found);
      fromIndex = found < 0 ? -1 : found + needle.length;
    }
    final List<String>
    translatedSlots = await const TranslationWorkQueue().map<String, String>(
      request.template.slotTexts,
      concurrency: config.maxConcurrent,
      throwIfCancelled: () {
        owner._run.throwIfCancelled();
        if (cancelToken?.isCancelled == true) {
          throw const TranslationCancelledException();
        }
      },
      process: (String sourceText, int index) {
        // Retry at the slot level: a transient failure on slot k must not
        // re-bill the slots that already translated cleanly. A render/quality
        // failure of the rebuilt block still retries the whole round via the
        // loop in [_translateProtectedSlotsIndividually].
        return owner._apiClient.runRetried<String>(
          config: config,
          retryDelayOverride: retryDelayOverride,
          shouldRetry: _EpubTranslationStrategy._shouldRetryIndividualSlotError,
          cancelToken: cancelToken,
          operation: () => _translateProtectedSlotTextOnce(
            dio: dio,
            config: config,
            sourceText: sourceText,
            request: request,
            slotIndex: index,
            normalizedBlockText: normalizedBlockText,
            normalizedSlotTexts: normalizedSlotTexts,
            locatedSlotStart: slotStarts[index],
            context: context,
            cancelToken: cancelToken,
            onRequestAttempt: onRequestAttempt,
            retryReason: retryReason,
          ),
        );
      },
    );
    try {
      return <String, String>{
        request.id: _EpubTranslationStrategy._renderAndValidateProtectedSlots(
          config: config,
          request: request,
          translatedSlots: translatedSlots,
        ),
      };
    } on FormatException catch (error) {
      throw _ProtectedSlotRenderException(error.message);
    }
  }

  Future<String> _translateProtectedSlotTextOnce({
    required Dio dio,
    required TranslationConfig config,
    required String sourceText,
    required _ProtectedSlotRequest request,
    required int slotIndex,
    required TranslationBatchContext context,
    CancelToken? cancelToken,
    void Function()? onRequestAttempt,
    String? retryReason,
    String? normalizedBlockText,
    List<String>? normalizedSlotTexts,
    int? locatedSlotStart,
  }) async {
    final String trimmedSource = sourceText.trim();
    if (cancelToken?.isCancelled ?? false) {
      throw const TranslationCancelledException();
    }
    // Tell the model why the previous whole-round attempt was rejected so
    // the retry has a concrete instruction instead of reproducing the same
    // rejected shape. The reason is lossy/safe — never the raw exception.
    final String userText = retryReason == null
        ? trimmedSource
        : '$trimmedSource\n\n[RETRY] The previous translation was rejected '
              'for this reason: $retryReason. Translate the text again into '
              '${config.targetLanguage}, returning only the translated text '
              'with no JSON, HTML, Markdown formatting, labels, or '
              'explanation.';
    final TranslationStyleProfile batchStyleProfile =
        _MemorySampling._styleProfileFromBookMemoryJson(context.bookMemory);
    final bool batchStyleConfirmed =
        _MemorySampling._styleProfileConfirmedFromBookMemoryJson(
          context.bookMemory,
        );
    final Map<String, Object?> slotContext = <String, Object?>{
      // Never the full source HTML: every slot request would re-send the
      // whole block, multiplying input tokens by the slot count and risking
      // the input window on small slots. A bounded plain-text summary is
      // enough for continuity, pronouns and terminology.
      'blockSummary': _EpubTranslationStrategy._blockContextSummary(
        request.block,
        slotText: request.template.slotTexts[slotIndex],
        // P2-#21: the slot id (s0, s1, ...) encodes the index; duplicate
        // slot texts resolve to their own occurrence, not the first one.
        slotIndex: slotIndex,
        slotTexts: request.template.slotTexts,
        // 性能-#37: cached normalized block text (see
        // [_translateProtectedSlotsIndividuallyOnce]).
        normalizedBlockText: normalizedBlockText,
        // 性能-#50: cached normalized slot texts (same).
        normalizedSlotTexts: normalizedSlotTexts,
        locatedSlotStart: locatedSlotStart,
      ),
      'currentSlotId': request.slotIds[slotIndex],
      'previousText': slotIndex > 0
          ? _EpubTranslationStrategy._boundedSlotNeighbor(
              request.template.slotTexts[slotIndex - 1],
            )
          : null,
      'nextText': slotIndex + 1 < request.template.slotTexts.length
          ? _EpubTranslationStrategy._boundedSlotNeighbor(
              request.template.slotTexts[slotIndex + 1],
            )
          : null,
    };
    final Map<String, dynamic> requestData = <String, dynamic>{
      'model': config.model,
      'temperature': 0.2,
      'messages': <Map<String, String>>[
        <String, String>{
          'role': 'system',
          'content':
              'Translate the user text into ${config.targetLanguage}. Return only the translated text, with no JSON, HTML, Markdown formatting, labels, or explanation.${_styleInstructionFragment(config: config, styleProfile: batchStyleProfile, confirmed: batchStyleConfirmed)}${_bodyGlossaryInstruction(config, context)}${_idiomaticTranslationInstruction()}',
        },
        if (!context.isEmpty)
          EpubChapterTranslator._fallbackContextMessage(context),
        <String, String>{
          'role': 'system',
          'content':
              'Read-only plain-text summary of the source block. Use only '
              'for continuity, pronouns, terminology and sentence flow; '
              'translate only the current slot supplied in the user message, '
              'never this context.\n'
              '${jsonEncode(slotContext)}',
        },
        <String, String>{'role': 'user', 'content': userText},
      ],
    };
    final size = _applyBodyBudget(config, requestData, trimmedSource);
    onRequestAttempt?.call();
    final Response<dynamic> response = await owner._postChatCompletions(
      dio: dio,
      data: requestData,
      cancelToken: cancelToken,
    );
    _observeBodyBudget(size, response.data);
    final String translated = owner._apiClient.extractMessageContent(
      response.data,
    );
    _EpubTranslationStrategy._validateIndividualSlotTranslation(
      sourceText: trimmedSource,
      translatedText: translated,
    );
    return translated.trim();
  }
}
