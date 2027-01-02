part of 'epub_chapter_translator.dart';

extension _StrategySingleBlock on _EpubTranslationStrategy {
  Future<String> _translateBlock({
    required Dio dio,
    required TranslationConfig config,
    required ExtractedBlock block,
    required TranslationBatchContext context,
    String? chapterPath,
    Duration? retryDelayOverride,
    CancelToken? cancelToken,
    TranslationStyleProfile styleProfile = TranslationStyleProfile.empty,
    bool styleProfileConfirmed = false,
  }) async {
    Object? lastError;
    String? lastLocked;
    int? retryOutput;
    final attempts = ChatRequestAttempts(config.maxRetries);
    while (true) {
      try {
        if (cancelToken?.isCancelled ?? false) {
          throw const TranslationCancelledException();
        }
        String userContent = block.sourceHtml;
        if (attempts.used > 1 && lastError != null) {
          // Tell the model why the previous attempt was rejected so a clean
          // retry has a concrete instruction instead of repeating the same
          // (often untranslated) output. Keep the reason lossy/safe — never
          // embed the raw exception or API key here.
          final String reason = config.tokenSavingMode
              ? (_EpubTranslationStrategy._isQualityRejection(lastError)
                    ? 'untranslated source text remains'
                    : 'incomplete or invalid HTML')
              : owner
                    ._safeErrorText(lastError, config)
                    .replaceAll(RegExp(r'\s+'), ' ')
                    .trim();
          final String retryInstruction =
              _EpubTranslationStrategy._isEmptyTranslationResponse(lastError)
              ? 'The previous response was empty. Return a complete HTML '
                    'fragment with every human-readable text node translated '
                    'into ${config.targetLanguage}.'
              : 'Translate every human-readable text node into '
                    '${config.targetLanguage}.';
          userContent =
              '$userContent\n\n'
              '[RETRY] The previous translation was rejected for this reason: '
              '$reason. $retryInstruction Only titles, proper names, and '
              'reference data (such as author names, journal names, volume, '
              'issue, year, and page numbers in a bibliography entry) may '
              'stay in the original language. Return the complete HTML '
              'fragment with all tags, attributes, and inline emphasis '
              'preserved.';
        }
        final Map<String, dynamic> requestData = <String, dynamic>{
          'model': config.model,
          'temperature': 0.2,
          'messages': <Map<String, String>>[
            <String, String>{
              'role': 'system',
              'content':
                  'You translate EPUB HTML fragments into ${config.targetLanguage}. Preserve every HTML tag, attribute, inline emphasis, entity, and link target. Translate only human-readable text nodes. Return only the translated HTML fragment with no markdown fences and no explanation.${_styleInstructionFragment(config: config, styleProfile: styleProfile, confirmed: styleProfileConfirmed)}${_bodyGlossaryInstruction(config, context)}${_idiomaticTranslationInstruction()}',
            },
            if (!context.isEmpty)
              EpubChapterTranslator._fallbackContextMessage(context),
            <String, String>{'role': 'user', 'content': userContent},
          ],
        };
        final size = _applyBodyBudget(
          config,
          requestData,
          block.sourceHtml,
          reserveOutput: retryOutput,
        );
        final Response<dynamic> response = await attempts.run(
          () => owner._postChatCompletions(
            dio: dio,
            data: requestData,
            cancelToken: cancelToken,
          ),
        );

        _observeBodyBudget(size, response.data);
        if (size != null &&
            _TokenSavingBodyStrategy._isTruncated(response.data) &&
            retryOutput == null &&
            size.wireOutput < size.maximumOutput &&
            attempts.takeNext()) {
          retryOutput = min(
            size.maximumOutput,
            max(
              _AdaptiveBodyBudget.isReasoningOnly(response.data) ? 4096 : 256,
              size.wireOutput * 2,
            ),
          );
          lastError = const TranslationParseException(
            'Previous response was truncated.',
          );
          continue;
        }

        // Single-parse entry: _cleanResponseDom parses the reply once and
        // hands the DOM to the structure lock, instead of the old string
        // cleaner (which parsed the reply twice) plus another parse inside
        // the lock. rejectEmptyResponse keeps the empty-reply contract.
        final _ResponseHtml replyDom = EpubChapterTranslator._cleanResponseDom(
          owner._apiClient.extractMessageContent(response.data),
          sourceText: block.sourceText,
          rejectEmptyResponse: true,
        );
        final String locked =
            EpubChapterTranslator._lockAndValidateTranslatedBlockDom(
              config: config,
              block: block,
              replyDom: replyDom,
              // Capture the locked reply before quality validation below:
              // a residual-quality rejection must degrade to this usable
              // locked HTML, not to the raw source.
              onLocked: (String html, String text) {
                // A later verbatim echo must not replace an earlier partial
                // translation. Non-translation replies are rejected before
                // this callback, even when residual checks are disabled.
                if (text.replaceAll(RegExp(r'\s+'), ' ').trim() !=
                    block.sourceText.replaceAll(RegExp(r'\s+'), ' ').trim()) {
                  lastLocked = html;
                }
              },
            );
        return locked;
      } on TranslationBookBudgetException {
        rethrow;
      } catch (error) {
        if (EpubChapterTranslator._isCancelError(error) ||
            error is TranslationCancelledException) {
          throw const TranslationCancelledException();
        }
        // An atomic context-overflow request must degrade before the generic
        // deterministic HTTP 400 check can abort the run.
        if (TranslationApiClient.isContextOverflowError(error)) {
          lastError = error;
          break;
        }
        // 401/403/404 are deterministic configuration errors: fail fast with
        // the precise diagnostic instead of burning maxRetries attempts.
        if (TranslationApiClient.isDeterministicHttpError(error)) {
          throw StateError(
            TranslationApiClient.deterministicHttpErrorMessage(error, config),
          );
        }
        lastError = error;
        // A parse failure is deterministic for the same prompt (re-sending
        // the block would just bill the same request again), and a 413 or a
        // context-overflow 400 on a single block means even one block is too
        // large to ever succeed: break out and let the normal failure path
        // degrade/throw instead of wasting retries.
        final bool payloadTooLarge =
            error is DioException &&
            (error.response?.statusCode == 413 ||
                TranslationApiClient.isContextOverflowError(error));
        final attempt = attempts.used;
        if (error is TranslationParseException ||
            payloadTooLarge ||
            attempt >=
                TranslationApiClient.maxAttemptsForError(config, error) ||
            !attempts.takeNext()) {
          break;
        }
        await TranslationApiClient.delayUnlessCancelled(
          retryDelayOverride ??
              TranslationApiClient.retryDelayForError(config, error, attempt),
          cancelToken: cancelToken,
        );
      }
    }
    // A residual-quality rejection that survives every retry must NOT abort
    // the whole book. The model is not reliably deterministic: one unstable
    // batch reply that leaves a source-language run can fail all retries even
    // when the same block translates correctly on another call. Degrade that
    // one block to its last usable translation (or the source HTML when no
    // reply ever came back), record it for the run report, and keep going.
    // Degrade to the last usable translation. Prefer the structure-locked
    // variant so a quality rejection does not let tag/attribute drift from
    // the raw model reply leak into the EPUB.
    String degradeFallback() {
      final String? usable = lastLocked;
      owner._markDegradedBlock(
        chapterPath: chapterPath ?? '',
        blockId: block.id,
        apiCounted: true,
        reason: _EpubTranslationStrategy._degradationReason(lastError!, config),
        retainedPartialTranslation: usable != null,
      );
      return usable ?? block.sourceHtml;
    }

    if (lastError is NonTranslationReplyException ||
        (lastError is FormatException &&
            _EpubTranslationStrategy._isQualityRejection(lastError))) {
      return degradeFallback();
    }
    if (lastError is FormatException &&
        _EpubTranslationStrategy._isEmptyTranslationResponse(lastError)) {
      throw StateError(
        'Translation failed after ${attempts.used} attempts for block '
        '${block.id}: the translation API returned empty content.',
      );
    }
    if (TranslationApiClient.isRequestTimeout(lastError)) {
      return degradeFallback();
    }
    if (lastError is TranslationParseException ||
        lastError is _LocalBodyLimitException) {
      // A single block whose reply never parsed (e.g. a non-JSON gateway
      // response) is deterministic for this prompt but not systemic: re-
      // sending would just re-bill the same broken prompt. Degrade this
      // block instead of aborting the whole book — consistent with the
      // footnote path, which also degrades per item on parse failures. A
      // systematically broken gateway degrades every block, and the run is
      // then marked failed via allBlocksDegraded, so nothing is silently
      // shipped in the source language.
      AppLogger.warn(
        'Block ${block.id} uses fallback content: the translation API '
        'returned an unparseable response (${lastError.runtimeType}).',
        tag: 'translate',
      );
      return degradeFallback();
    }
    if (lastError is DioException &&
        (lastError.response?.statusCode == 413 ||
            TranslationApiClient.isContextOverflowError(lastError))) {
      owner._markDegradedBlock(
        chapterPath: chapterPath ?? '',
        blockId: block.id,
        apiCounted: true,
        reason:
            'HTTP ${lastError.response?.statusCode}: block exceeds server request limit; source retained',
      );
      AppLogger.warn(
        'Block ${block.id} exceeds the server request limit (HTTP ${lastError.response?.statusCode}); source retained.',
        tag: 'translate',
      );
      return block.sourceHtml;
    }
    if (lastError is DioException && lastError.error is HandshakeException) {
      final String host = Uri.parse(
        owner._apiClient.normalizedBaseUrl(config.apiBaseUrl),
      ).host;
      throw StateError(
        'TLS handshake failed while connecting to $host. The API endpoint may be blocked on this network, require a proxy/VPN, or be interrupted by certificate inspection.',
      );
    }
    throw StateError(
      'Translation failed after ${attempts.used} attempts: $lastError',
    );
  }
}
