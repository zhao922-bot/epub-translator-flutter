part of 'epub_chapter_translator.dart';

/// Legal JSON with a deterministic shape mismatch: no identical retry, but a
/// smaller protected-slot payload can still use the established bisect path.
class _DeterministicBatchStructureException extends TranslationParseException {
  const _DeterministicBatchStructureException(super.message);
}

/// Only rebuilt-block validation may trigger a whole individual-slot round.
class _ProtectedSlotRenderException extends FormatException {
  const _ProtectedSlotRenderException(super.message);
}

/// Protected anchors use a separate request format with no incremental proof.
class _BodyBatchParts {
  final htmlBlocks = <ExtractedBlock>[];
  final plainText = <String, _PlainBodyText>{};
  final slotRequests = <_ProtectedSlotRequest>[];

  void add(ExtractedBlock block, TranslationConfig config, String chapterPath) {
    final plain = config.tokenSavingMode
        ? _PlainBodyText.fromBlock(block)
        : null;
    if (plain != null) {
      plainText[block.id] = plain;
    } else {
      final template = _EpubTranslationStrategy._tryParseProtectedSlots(
        block.sourceHtml,
      );
      if (template != null && template.hasProtectedAnchors) {
        slotRequests.add(
          _ProtectedSlotRequest(
            id: block.id,
            block: block,
            template: template,
            chapterPath: chapterPath,
          ),
        );
        return;
      }
    }
    htmlBlocks.add(block);
  }
}

/// Owns HTML, protected-slot, and cross-file footnote translation strategies,
/// including response validation, prompt rules, splitting, retries, and fallback.
/// Every request goes through the invocation owner; child work shares the outer
/// queue's HTTP budget without holding a permit for a parent strategy operation.
class _EpubTranslationStrategy {
  _EpubTranslationStrategy(this.owner);

  final EpubChapterTranslator owner;
  late final _TokenSavingBodyStrategy _tokenSavingBody =
      _TokenSavingBodyStrategy(this);

  bool _persistDraftsBeforeReview(TranslationConfig config) =>
      config.tokenSavingMode || config.maxBookTokens > 0;

  int _estimateTokenSavingBlockBudget(ExtractedBlock block) {
    final planner = owner._batchPlanner;
    final baseline = planner.blockBudgetFor(block);
    if (planner.isTinyTextBlock(block)) return baseline;
    final plain = _PlainBodyText.fromBlock(block);
    if (plain == null) return baseline;
    // Match the chapter planner's character budget. The request layer measures
    // the full serialized prompt and output in estimated tokens before send.
    final wireChars = jsonEncode({'id': block.id, 'text': plain.text}).length;
    return min(baseline, max(planner.tinyBlockBudget, wireChars));
  }

  TranslationBlockBatch _batchSubset(
    TranslationBlockBatch source,
    List<ExtractedBlock> blocks,
  ) => TranslationBlockBatch(
    blocks,
    context: source.context,
    sourceOrder: source.sourceOrder,
    sourceIndexById: source.sourceIndexById,
  );

  TranslationBatchContext _bodyRequestContext(
    TranslationConfig config,
    TranslationBlockBatch batch,
    List<ExtractedBlock> blocks, {
    bool compact = false,
  }) {
    if (!config.tokenSavingMode) return batch.context;
    return owner._batchPlanner.selectRequestContext(
      context: batch.context,
      batchBlocks: blocks,
      chapterBlocks: batch.sourceOrder,
      indexById: batch.sourceIndexById,
      lockedGlossary: config.lockedGlossary,
      compact: compact,
    );
  }

  TranslationBatchContext _footnoteRequestContext(
    TranslationConfig config,
    TranslationBatchContext context,
    List<FootnoteBlockReference> references, {
    bool compact = false,
  }) {
    if (!config.tokenSavingMode) return context;
    final before = {for (final snippet in context.before) snippet.id: snippet};
    final after = {for (final snippet in context.after) snippet.id: snippet};
    final requested = {
      for (final reference in references)
        (reference.chapter.path, reference.block.id),
    };
    for (final reference in references) {
      final chapter = reference.chapter;
      final index = chapter.blocks.indexWhere(
        (block) => block.id == reference.block.id,
      );
      if (index < 0) continue;
      void add(int neighbour, Map<String, TranslationContextSnippet> snippets) {
        if (neighbour < 0 || neighbour >= chapter.blocks.length) return;
        final block = chapter.blocks[neighbour];
        if (requested.contains((chapter.path, block.id))) return;
        final id = '${chapter.path}#${block.id}';
        snippets.putIfAbsent(
          id,
          () => TranslationContextSnippet(
            id: id,
            text: unicodeSafePrefix(
              block.sourceText,
              owner._batchPlanner.contextTextLimit,
            ),
          ),
        );
      }

      add(index - 1, before);
      add(index + 1, after);
    }
    return owner._batchPlanner.selectRequestContext(
      context: TranslationBatchContext(
        chapterTitle: context.chapterTitle,
        before: before.values.toList(growable: false),
        after: after.values.toList(growable: false),
        bookMemory: context.bookMemory,
      ),
      batchBlocks: [
        for (final reference in references)
          reference.block.copyWith(id: reference.requestId),
      ],
      lockedGlossary: config.lockedGlossary,
      compact: compact,
    );
  }

  String _bodyGlossaryInstruction(
    TranslationConfig config,
    TranslationBatchContext context,
  ) {
    if (!config.tokenSavingMode || !context.usesSelectiveContext) {
      return owner._apiClient.lockedGlossaryInstruction(config);
    }
    return context.lockedGlossary.isNotEmpty ||
            context.lockedGlossaryNotes.isNotEmpty
        ? ' User-locked mappings and notes in context override automatic book glossary terms.'
        : '';
  }

  _BodyRequestSize? _applyBodyBudget(
    TranslationConfig config,
    Map<String, dynamic> data,
    Object outputShape, {
    int? reserveOutput,
  }) {
    if (!config.tokenSavingMode) return null;
    final size = owner
        ._bodyBudget(config)
        .measure(data, outputShape, reserveOutput: reserveOutput);
    if (size.wireOutput <= 0) throw const _LocalBodyLimitException();
    data['max_tokens'] = size.wireOutput;
    data['_folioFerryBudgetedBody'] = true;
    return size;
  }

  void _observeBodyBudget(
    _BodyRequestSize? size,
    Object? response, {
    bool complete = true,
  }) {
    if (size == null) return;
    owner._adaptiveBodyBudget!.observe(
      size,
      response,
      truncated: _TokenSavingBodyStrategy._isTruncated(response),
      complete: complete,
    );
  }

  /// Preserve the shared exception contract: structural replies use
  /// TranslationParseException (no retry), syntax jitter uses FormatException.
  /// Validate before the legacy decoder wraps every syntax failure as final.
  /// Returns the already-parsed payload so callers do not decode the same
  /// reply a second time.
  Map<String, dynamic> _validateBatchReply(
    dynamic response,
    Set<String> ids, {
    Map<String, Set<String>>? slotIds,
  }) {
    final content = owner._apiClient.extractMessageContent(response);
    late final Map<String, dynamic> json;
    try {
      json = owner._apiClient.decodeJsonObject(content);
    } on FormatException catch (error) {
      // A legal JSON scalar/array is a deterministic schema mismatch. Broken
      // JSON beginning with an object/fence is transport/model format jitter.
      // decodeJsonObject() already stripped fences before failing, so the
      // classification must run on the fence-stripped candidate: decoding
      // the raw content here would always fail on fenced replies and
      // misclassify a legal non-object as retryable jitter.
      final stripped = owner._apiClient.decodeJsonValueAfterFenceStrip(content);
      final String trimmed = content.trimLeft();
      if (!stripped.valid &&
          (trimmed.startsWith('{') || trimmed.startsWith('```')) &&
          !error.message.contains('duplicate object key')) {
        throw const FormatException('Retryable JSON syntax jitter.');
      }
      throw TranslationParseException(
        'Deterministic JSON schema failure (${stripped.value.runtimeType}).',
      );
    }
    final blocks = json['blocks'];
    if (blocks is! List || blocks.length != ids.length) {
      throw const _DeterministicBatchStructureException(
        'Response must contain all requested blocks.',
      );
    }
    final seen = <String>{};
    for (final item in blocks) {
      if (item is! Map<String, dynamic> ||
          item['id'] is! String ||
          !ids.contains(item['id']) ||
          !seen.add(item['id'] as String)) {
        throw const _DeterministicBatchStructureException(
          'Response block structure/id mismatch.',
        );
      }
      // ID mapping is validated for the whole batch. Bad HTML payloads are
      // per-item failures handled below, preserving healthy paid results.
      if (slotIds != null) {
        final slots = item['slots'];
        final expected = slotIds[item['id']]!;
        final seenSlots = <String>{};
        if (item.keys.length != 2 ||
            slots is! List ||
            slots.length != expected.length) {
          throw const _DeterministicBatchStructureException(
            'Response slot structure/count mismatch.',
          );
        }
        for (final slot in slots) {
          if (slot is! Map<String, dynamic> ||
              slot.keys.length != 2 ||
              slot['id'] is! String ||
              slot['text'] is! String ||
              !expected.contains(slot['id']) ||
              !seenSlots.add(slot['id'] as String)) {
            throw const _DeterministicBatchStructureException(
              'Response slot structure/id mismatch.',
            );
          }
          // An empty slot translation would render as empty HTML, silently
          // dropping the source text from the finished book. Reject it like
          // the individual-slot path does (TranslationParseException, not a
          // retryable FormatException): the request is then retried on its
          // own and degrades to its source text instead of shipping empty.
          if ((slot['text'] as String).trim().isEmpty) {
            throw const TranslationParseException(
              'Translated slot text is empty.',
            );
          }
        }
      }
    }
    return json;
  }

  // Strategy workers never hold HTTP permits while waiting for child work.
  // Every leaf request acquires the invocation's shared budget via the owner.
  Future<Map<String, String>> _mapTranslations<T>(
    List<T> items, {
    required TranslationConfig config,
    CancelToken? cancelToken,
    required Future<Map<String, String>> Function(T item) process,
  }) async {
    final results = await const TranslationWorkQueue()
        .map<T, Map<String, String>>(
          items,
          concurrency: config.maxConcurrent,
          throwIfCancelled: () {
            owner._run.throwIfCancelled();
            if (cancelToken?.isCancelled == true) {
              throw const TranslationCancelledException();
            }
          },
          process: (item, _) => process(item),
        );
    return <String, String>{for (final result in results) ...result};
  }

  /// Whether [error] is a residual-quality gate rejection. Other transport
  /// failures remain fatal unless they are explicitly handled below.
  static bool _isQualityRejection(Object error) {
    final String message = error.toString();
    return RegExp(
      r'Possible untranslated source-language text remains in block '
      r'|Possible untranslated source-language token '
      r'|Possible untranslated source-language text',
    ).hasMatch(message);
  }

  static bool _shouldDegradeSingle(Object error, TranslationConfig config) {
    if (error is TranslationCancelledException ||
        EpubChapterTranslator._isCancelError(error)) {
      throw const TranslationCancelledException();
    }
    // A context-overflow 400 on an already-atomic request cannot shrink
    // further: degrade to the source text like a 413 instead of failing fast.
    if (TranslationApiClient.isContextOverflowError(error)) {
      return true;
    }
    if (TranslationApiClient.isDeterministicHttpError(error)) {
      throw StateError(
        TranslationApiClient.deterministicHttpErrorMessage(error, config),
      );
    }
    return error is FormatException ||
        TranslationApiClient.isRequestTimeout(error) ||
        (error is DioException && error.response?.statusCode == 413);
  }

  /// Short cause for the degraded-block run report. A context-overflow 400
  /// degrades like a 413 (see _shouldDegradeSingle), so it gets its own
  /// `HTTP 400: ...` reason instead of a blank — aligned with the main
  /// block path, which reports its HTTP status the same way.
  static String _degradationReason(Object error, TranslationConfig config) {
    if (error is NonTranslationReplyException) {
      return 'Non-translation response rejected (model requested input or declined translation)';
    }
    if (_isQualityRejection(error)) {
      final detail = SensitiveText.redact(
        error is FormatException ? error.message : error.toString(),
        configuredApiKey: config.apiKey,
      ).replaceAll(RegExp(r'\s+'), ' ').trim();
      return 'Residual quality check failed: '
          '${EpubChapterTranslator._truncateUtf16(detail, 240)}';
    }
    if (error is TranslationParseException) {
      final detail = SensitiveText.redact(
        error.message,
        configuredApiKey: config.apiKey,
      ).replaceAll(RegExp(r'\s+'), ' ').trim();
      return 'Invalid translation response format [${error.failure.name}]: '
          '${EpubChapterTranslator._truncateUtf16(detail, 240)}';
    }
    if (TranslationApiClient.isRequestTimeout(error)) {
      return 'Request timed out (${(error as DioException).type.name})';
    }
    if (error is DioException && error.response?.statusCode == 413) {
      return 'HTTP 413: block exceeds server request limit; source retained';
    }
    if (TranslationApiClient.isContextOverflowError(error)) {
      return 'HTTP 400: block exceeds model context limit; source retained';
    }
    if (error is _LocalBodyLimitException) {
      return 'Block exceeds model context limit; source retained';
    }
    if (error is FormatException) {
      return 'Translation structure validation failed';
    }
    return 'Translation request failed';
  }

  static bool _isEmptyTranslationResponse(Object error) {
    return error is FormatException &&
        error.toString().contains(
          'The translation API returned an empty block.',
        );
  }

  /// Bounded plain-text window of a block for per-slot requests: enough for
  /// continuity, pronouns and terminology without re-sending the whole HTML
  /// once per slot.
  ///
  /// The window is centered on the slot's own position in the block (text
  /// before and after it) instead of always taking the first 600
  /// characters, so long-distance context is not systematically dropped
  /// for slots near the end of a long block. When the slot text cannot be
  /// located in the block, it falls back to the leading window.
  static const int _slotContextLimit = 600;

  static bool _shouldRetryIndividualSlotError(Object error) {
    return error is! TranslationCancelledException &&
        !EpubChapterTranslator._isCancelError(error) &&
        error is! TranslationParseException &&
        !TranslationApiClient.isDeterministicHttpError(error) &&
        !(error is DioException && error.response?.statusCode == 413);
  }

  static String _boundedSlotNeighbor(String text) =>
      text.length <= _slotContextLimit
      ? text
      : unicodeSafePrefix(text, _slotContextLimit);

  static String _blockContextSummary(
    ExtractedBlock block, {
    String? slotText,
    int? slotIndex,
    List<String>? slotTexts,
    List<String>? normalizedSlotTexts,
    String? normalizedBlockText,
    int? locatedSlotStart,
  }) {
    const int limit = _slotContextLimit;
    // 性能-#37: the normalized block text is identical for every slot of
    // the block; callers pass the cached copy so K slots do not each pay
    // O(block length) for the normalization.
    final String text =
        normalizedBlockText ??
        block.sourceText.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (text.length <= limit) return text;
    int center = text.length ~/ 2;
    bool located = false;
    if (slotText != null && slotText.trim().isNotEmpty) {
      final String needle = slotText.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (needle.isNotEmpty) {
        // P2-#13: locate the slot's own span by walking slot boundaries in
        // order. Counting raw substring occurrences in the whole block text
        // (P2-#21's old approach) confused a needle that also appears
        // inside another slot's text ("world" inside "Hello world") with
        // the slot's own occurrence and centered the window wrongly.
        final int found =
            locatedSlotStart ??
            _indexOfSlotSpan(
              text,
              needle: needle,
              slotIndex: slotIndex,
              slotTexts: slotTexts,
              normalizedSlotTexts: normalizedSlotTexts,
            );
        if (found >= 0) {
          center = found + needle.length ~/ 2;
          located = true;
        }
      }
    }
    int start;
    if (!located) {
      // Slot position unknown: keep the historical leading window.
      start = 0;
    } else {
      start = center - limit ~/ 2;
      if (start < 0) start = 0;
    }
    int end = start + limit;
    if (end > text.length) {
      end = text.length;
      start = end - limit;
    }
    return unicodeSafeSlice(text, start, end);
  }

  /// Index in [text] where the [slotIndex]-th slot's own normalized text
  /// starts, or -1 when it cannot be located. Slots are scanned in order,
  /// each search starting after the previous slot's span, so the search
  /// stays within slot boundaries: a needle that also occurs inside
  /// another slot's text never counts as the slot's own occurrence
  /// (P2-#13). Duplicate slot texts resolve to their own occurrence, not
  /// the first one (P2-#21). Without slot identity, falls back to the
  /// first substring occurrence.
  ///
  /// 性能-#50: [normalizedSlotTexts] is computed once per block by the
  /// caller; when absent each slot is normalized on the fly (kept for the
  /// test hook and other callers).
  static int _indexOfSlotSpan(
    String text, {
    required String needle,
    required int? slotIndex,
    required List<String>? slotTexts,
    required List<String>? normalizedSlotTexts,
  }) {
    if (slotIndex == null || slotIndex < 0) {
      return text.indexOf(needle);
    }
    final List<String>? normalized =
        normalizedSlotTexts ??
        slotTexts
            ?.map((String s) => s.trim().replaceAll(RegExp(r'\s+'), ' '))
            .toList(growable: false);
    if (normalized == null || slotIndex >= normalized.length) {
      return text.indexOf(needle);
    }
    int fromIndex = 0;
    for (int i = 0; i <= slotIndex; i++) {
      final String slotNeedle = normalized[i];
      if (slotNeedle.isEmpty) {
        continue;
      }
      final int found = text.indexOf(slotNeedle, fromIndex);
      if (found < 0) {
        return -1;
      }
      if (i == slotIndex) {
        return found;
      }
      fromIndex = found + slotNeedle.length;
    }
    return -1;
  }

  /// Matches an HTML tag open inside a protected-slot translation
  /// (`<p>`, `</p>`, `<!DOCTYPE …>`, `<?xml …>`). The `<` must be
  /// immediately followed by a letter, `/`, `!` or `?`: `a < b > c` is
  /// plain text (browsers treat `< ` as text, not markup), so a comparison
  /// must not trip the wrapper detector — otherwise it would burn
  /// maxRetries² paid retries across the nested retry layers.
  static final RegExp _slotWrapperTagPattern = RegExp(r'</?[A-Za-z!?][^>]*>');
  // P2-#8: also matches an unterminated comment (`<!-- note` with no
  // `-->`): the old pattern only caught closed comments, so an unclosed
  // one slipped through the wrapper checks.
  static final RegExp _slotHtmlCommentPattern = RegExp(r'<!--[\s\S]*?(-->|$)');

  static void _validateIndividualSlotTranslation({
    required String sourceText,
    required String translatedText,
    // Batch protected slots may legitimately contain HTML (e.g. a model
    // returning "<script>"): the downstream renderer escapes it (see
    // epub_repository_performance_test's "&lt;script&gt;" assertions).
    // Rejecting HTML tags here would false-positive on that established
    // defense, so the batch path skips tag and HTML comment checks.
    bool checkHtmlTags = true,
  }) {
    final String trimmed = translatedText.trim();
    if (TranslationResponseGuard.isNonTranslationReply(
      sourceText: sourceText,
      translatedText: trimmed,
    )) {
      throw const NonTranslationReplyException();
    }
    if (trimmed.isEmpty) {
      // Deterministic: re-sending the same prompt will not make the model
      // produce content, so throw TranslationParseException (no retry) rather
      // than FormatException (which the retry policy would re-bill).
      throw const TranslationParseException(
        'Individual protected slot translation is empty.',
      );
    }
    if (trimmed.contains('```') ||
        _hasUnexpectedJsonWrapper(
          sourceText: sourceText,
          translatedText: trimmed,
        ) ||
        _hasMarkdownWrapper(trimmed, sourceText: sourceText) ||
        (checkHtmlTags && _slotHtmlCommentPattern.hasMatch(trimmed)) ||
        // See [_slotWrapperTagPattern]: `<` must abut a letter/`/`/`!`/`?`
        // or a comparison like "a < b" is misread as markup.
        (checkHtmlTags && _slotWrapperTagPattern.hasMatch(trimmed)) ||
        _hasTranslationExplanationPrefix(trimmed)) {
      throw const TranslationParseException(
        'Individual protected slot translation contains wrapper content.',
      );
    }
  }

  static bool _hasMarkdownWrapper(String value, {String sourceText = ''}) {
    if (RegExp(r'^`{1,2}[\s\S]+`{1,2}$').hasMatch(value) ||
        RegExp(r'^~~[\s\S]+~~$').hasMatch(value) ||
        RegExp(r'^\*\*[\s\S]+\*\*$').hasMatch(value) ||
        RegExp(r'^__[\s\S]+__$').hasMatch(value) ||
        RegExp(r'^\*[\s\S]+\*$').hasMatch(value) ||
        RegExp(r'^_[\s\S]+_$').hasMatch(value) ||
        RegExp(r'!?\[[^\]\r\n]+\]\([^\)\r\n]+\)').hasMatch(value)) {
      return true;
    }
    final numbered = RegExp(r'^\s*(\d+[.)])\s+');
    final sourceMarkers = sourceText
        .trim()
        .split(RegExp(r'\r?\n'))
        .map((line) => numbered.firstMatch(line)?.group(1))
        .toList();
    final lines = value.split(RegExp(r'\r?\n'));
    for (int index = 0; index < lines.length; index++) {
      final line = lines[index];
      final marker = numbered.firstMatch(line)?.group(1);
      if ((marker != null &&
              (index >= sourceMarkers.length ||
                  sourceMarkers[index] != marker)) ||
          RegExp(r'^\s*(?:#{1,6}|>|[-+*])\s+').hasMatch(line) ||
          RegExp(r'^\s*(?:-{3,}|\*{3,}|_{3,})\s*$').hasMatch(line) ||
          RegExp(r'^\s*\|.*\|\s*$').hasMatch(line)) {
        return true;
      }
    }
    return false;
  }

  static bool _hasTranslationExplanationPrefix(String value) {
    return RegExp(
          r'^(?:(?:好的|当然|可以|没问题)[，,。.!！\s]*)?(?:(?:以下|下面)是)?(?:译文|翻译(?:结果|内容)?)(?:如下)?\s*[:：]',
        ).hasMatch(value) ||
        RegExp(
          r"^(?:(?:sure|certainly|of course|okay|ok)[,!.]?\s*)?(?:here(?:'s| is)\s+)?(?:the\s+)?(?:translation(?: result)?|translated (?:text|html(?: fragment)?))(?:\s+is)?\s*[:：]",
          caseSensitive: false,
        ).hasMatch(value);
  }

  static bool _hasUnexpectedJsonWrapper({
    required String sourceText,
    required String translatedText,
  }) {
    if (!RegExp(
      r'^[\[{"\d\-]|^(?:true|false|null)$',
    ).hasMatch(translatedText)) {
      return false;
    }
    try {
      final Object? decoded = jsonDecode(translatedText);
      if (decoded is String) {
        final String source = sourceText.trim();
        // P2-#13: the confirmed false positive was a curly-quoted source whose
        // translation normalized the quotes to ASCII; quote-wrapped sources in
        // any recognized style must not be misjudged as JSON wrappers.
        if (source.length >= 2 && _isQuoteWrapped(source)) return false;
        return true;
      }
      if (decoded is Map || decoded is List) return true;
      // Numbers and booleans are ordinary text when the source is also a
      // scalar, rather than evidence of a JSON protocol response.
      if (decoded is num || decoded is bool) {
        try {
          final Object? source = jsonDecode(sourceText.trim());
          return !((decoded is num && source is num) ||
              (decoded is bool && source is bool));
        } on FormatException {
          return true;
        }
      }
      return decoded == null && sourceText.trim() != 'null';
    } on FormatException {
      return false;
    }
  }

  static bool _isQuoteWrapped(String s) =>
      (s.startsWith('"') && s.endsWith('"')) ||
      (s.startsWith('\u201C') && s.endsWith('\u201D')) ||
      (s.startsWith("'") && s.endsWith("'")) ||
      (s.startsWith('\u2018') && s.endsWith('\u2019'));

  static String _renderAndValidateProtectedSlots({
    required TranslationConfig config,
    required _ProtectedSlotRequest request,
    required List<String> translatedSlots,
  }) {
    // renderElement keeps the rebuilt block in DOM form: wrapping it with
    // fromRoot avoids parsing the rendered string a second time.
    final dom.Element renderedRoot = request.template.renderElement(
      translatedSlots,
    );
    EpubChapterTranslator._validateTranslatedBlockQuality(
      config: config,
      block: request.block,
      sourceDom: _ResponseHtml.parse(request.block.sourceHtml, null),
      translatedDom: _ResponseHtml.fromRoot(renderedRoot, null),
    );
    return renderedRoot.outerHtml;
  }

  /// Parses [sourceHtml] for protected-anchor slot translation, returning
  /// null when the fragment does not meet [ProtectedAnchorTextSlots.parse]'s
  /// single-root requirement. [ProtectedAnchorTextSlots.containsProtectedAnchors]
  /// is intentionally looser than [parse] (it also covers ordinary
  /// multi-root HTML), so a block can pass the check yet fail the parse;
  /// falling back to the plain HTML path keeps one odd block from failing
  /// its whole batch.
  static ProtectedAnchorTextSlots? _tryParseProtectedSlots(String sourceHtml) {
    try {
      return ProtectedAnchorTextSlots.parse(sourceHtml);
    } on FormatException {
      return null;
    }
  }
}

class _ProtectedSlotRequest {
  _ProtectedSlotRequest({
    required this.id,
    required this.block,
    required this.template,
    required this.chapterPath,
    this.footnote,
  });

  final String id;
  final ExtractedBlock block;
  final ProtectedAnchorTextSlots template;

  /// Scopes degraded-block tracking: block ids restart per chapter, so the
  /// bare id would collide across chapters.
  final String chapterPath;
  final FootnoteBlockReference? footnote;

  late final List<String> slotIds = List<String>.generate(
    template.slotTexts.length,
    (int index) => 's$index',
    growable: false,
  );

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'slots': <Map<String, String>>[
        for (int index = 0; index < template.slotTexts.length; index += 1)
          <String, String>{'id': 's$index', 'text': template.slotTexts[index]},
      ],
    };
  }
}

/// Outcome of parsing one translated batch: blocks that parsed cleanly and
/// passed quality, plus the blocks that failed and need an individual retry.
class _BatchParseOutcome {
  const _BatchParseOutcome({required this.okById, required this.failedBlocks});

  final Map<String, String> okById;
  final List<ExtractedBlock> failedBlocks;
}
