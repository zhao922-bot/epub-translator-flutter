part of 'epub_chapter_translator.dart';

extension _EpubTranslatorHelpers on EpubChapterTranslator {
  /// Translates the book's metadata title with a single lightweight API call.
  /// Returns null when translation is unnecessary. Failures are handled by the
  /// caller as a non-fatal warning, keeping the original title in the repacker.
  Future<String?> _translateBookTitle({
    required Dio dio,
    required TranslationConfig config,
    required String originalTitle,
    String? translatedBodyTitle,
    String inputFingerprint = '',
    CancelToken? cancelToken,
  }) async {
    if (EpubChapterTranslator.titleAlreadyInTargetLanguage(
      originalTitle,
      config.targetLanguage,
    )) {
      return null;
    }
    if (translatedBodyTitle != null && translatedBodyTitle.trim().isNotEmpty) {
      final clean = EpubChapterTranslator._cleanBookTitle(
        translatedBodyTitle,
        checkHtmlTags: false,
      );
      validateEpubXmlCharacters(clean);
      if (clean != originalTitle.trim()) return clean;
    }
    final key = TranslationArtifactCache.key(config, 'book-title-v3', [
      inputFingerprint,
      originalTitle,
    ]);
    final cached = await _artifactCache.read(key);
    if (cached?['title'] case final String title) {
      try {
        final clean = EpubChapterTranslator._cleanBookTitle(
          title,
          checkHtmlTags: false,
        );
        validateEpubXmlCharacters(clean);
        return clean == originalTitle.trim() ? null : clean;
      } on FormatException {
        /* A corrupt semantic value is a cache miss. */
      }
    }
    final Map<String, dynamic> requestData = <String, dynamic>{
      'model': config.model,
      'temperature': 0.2,
      'messages': <Map<String, String>>[
        <String, String>{
          'role': 'system',
          'content':
              'Translate the book title into ${config.targetLanguage}. Return only the translated title, with no explanation, quotes, or formatting.${_apiClient.lockedGlossaryInstruction(config)}',
        },
        <String, String>{'role': 'user', 'content': originalTitle},
      ],
    };
    final Response<dynamic> response = await _postChatCompletions(
      dio: dio,
      data: requestData,
      cancelToken: cancelToken,
    );
    final String translated = EpubChapterTranslator._cleanBookTitle(
      _apiClient.extractMessageContent(response.data),
      checkHtmlTags: false,
    );
    validateEpubXmlCharacters(translated);
    await _artifactCache.write(key, {'title': translated});
    if (translated == originalTitle.trim()) {
      return null;
    }
    return translated;
  }

  String _linePreview(String value) {
    final String collapsed = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.length <= 72) {
      return collapsed;
    }
    return '${collapsed.substring(0, 69)}...';
  }

  String _safeErrorText(Object error, TranslationConfig config) {
    return SensitiveText.redact(
      error.toString(),
      configuredApiKey: config.apiKey,
    );
  }

  Future<String> _inputFingerprint(
    String inputPath, {
    String? expectedSourceFingerprint,
    required CancelToken cancelToken,
    required TranslationConfig config,
    required List<InspectedChapter> selection,
    required TranslationStyleProfile? style,
    bool readOnly = false,
  }) async {
    final ids = await _EpubTranslatorPaths.inputFingerprints(
      inputPath,
      expectedSourceFingerprint: expectedSourceFingerprint,
      cancelToken: cancelToken,
      throwIfCancelled: _run.throwIfCancelled,
    );
    // New books use archive content, independent of picker renames. On
    // upgrade, retain a matching legacy checkpoint and its
    // paid rows. Remember that choice without storing additional paths.
    if (_cacheStore.runtimeType != TranslationCacheStore) return ids.content;
    String keyFor(String id) => _jobKey(
      inputFingerprint: id,
      config: config,
      chapters: selection,
      confirmedStyleProfile: style,
    );
    final contentKey = keyFor(ids.content);
    final alias = sha256
        .convert(utf8.encode('legacy-source-v1|$contentKey'))
        .toString();
    final saved = await _artifactCache.read(alias);
    final old = saved?['fingerprint'];
    if (saved?['source'] == ids.content &&
        old is String &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(old)) {
      return old;
    }
    final blocks = selection.fold<int>(0, (sum, c) => sum + c.blocks.length);
    bool matches(JobResumeState? state, String id) =>
        state != null &&
        state.inputFingerprint == id &&
        state.matchesRun(
          key: keyFor(id),
          fingerprint: id,
          files: selection.length,
          blocks: blocks,
        );
    Future<String> remember(String id) async {
      if (!readOnly) {
        await _artifactCache.write(alias, {
          'source': ids.content,
          'fingerprint': id,
        });
      }
      return id;
    }

    try {
      // Prefer a completed migration or a new-format run before considering
      // old paths. No lookup of a source file outside the active selection.
      if (matches(await _cacheStore.loadJobState(contentKey), ids.content)) {
        return ids.content;
      }
      if (matches(
        await _cacheStore.loadJobState(keyFor(ids.legacy)),
        ids.legacy,
      )) {
        return await remember(ids.legacy);
      }
      await for (final state in _cacheStore.priorJobIdentities()) {
        _run.throwIfCancelled();
        final id = _EpubTranslatorPaths.sourceFingerprint(
          ids.contentHash,
          legacyPath: state.inputPath,
        );
        if (matches(state, id)) return await remember(id);
      }
    } on FileSystemException {
      // Optional legacy metadata must not prevent a new-format cache hit.
    } on FormatException {
      // An invalid checkpoint cannot establish a previous cache identity.
    }
    return ids.content;
  }

  String _jobKey({
    required String inputFingerprint,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
  }) => _EpubTranslatorPaths.jobKey(
    apiClient: _apiClient,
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
  }) => _EpubTranslatorPaths.blockCacheKey(
    _apiClient,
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
  }) {
    return JobResumeState(
      jobKey: jobKey,
      inputFingerprint: inputFingerprint,
      inputPath: job.inputPath,
      outputPath: job.outputPath,
      status: status ?? job.status.name,
      completedFiles: job.completedFiles,
      totalFiles: job.totalFiles,
      completedBlocks: job.completedBlocks,
      totalBlocks: job.totalBlocks,
      cachedBlocks: job.cachedBlocks,
      resumedBlocks: job.resumedBlocks,
      currentChapter: job.currentChapter ?? '',
      updatedAtIso8601: DateTime.now().toIso8601String(),
    );
  }

  String _previewBodyFromBlocks(
    List<ExtractedBlock> blocks, {
    required String fallback,
  }) {
    final StringBuffer preview = StringBuffer();
    int keptBlocks = 0;
    int remaining = EpubChapterTranslator._previewBodyMaxChars;
    for (final ExtractedBlock block in blocks) {
      if (keptBlocks >= 12 || remaining <= 0) {
        break;
      }
      final String? text;
      try {
        text = _plainTextFromHtml(block.translatedHtml, maxChars: remaining);
      } on FormatException {
        // A UI excerpt must not abort a completed chapter. Full translation
        // and export retain their independent XML/structure validation.
        continue;
      }
      final String trimmed = text?.trim() ?? '';
      if (trimmed.isEmpty) {
        continue;
      }
      if (keptBlocks > 0) {
        preview.write('\n\n');
      }
      preview.write(trimmed);
      keptBlocks++;
      remaining -= trimmed.length;
    }
    if (keptBlocks == 0) {
      return fallback;
    }
    return preview.toString();
  }

  String? _plainTextFromHtml(String? html, {int? maxChars}) {
    if (html == null || html.trim().isEmpty) {
      return null;
    }
    // 性能-#40: for a bounded preview, truncate a giant block's HTML before
    // parsing so the parse and the whitespace normalization below stay
    // proportional to the preview size, not the block size.
    final String boundedHtml =
        maxChars == null ||
            html.length <=
                maxChars * EpubChapterTranslator._previewHtmlHeadroomFactor
        ? html
        : unicodeSafePrefix(
            html,
            maxChars * EpubChapterTranslator._previewHtmlHeadroomFactor,
          );
    final dom.DocumentFragment fragment = XhtmlHtmlCompatibility.parseFragment(
      boundedHtml,
    );
    String text = (fragment.text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (maxChars != null && text.length > maxChars) {
      text = unicodeSafePrefix(text, maxChars).trimRight();
    }
    return text;
  }

  String _formatDuration(Duration duration) {
    final int milliseconds = duration.inMilliseconds;
    if (milliseconds < 1000) {
      return '${milliseconds}ms';
    }
    if (milliseconds < 60000) {
      return '${(milliseconds / 1000).toStringAsFixed(2)}s';
    }
    final int minutes = duration.inMinutes;
    final int seconds = duration.inSeconds.remainder(60);
    return '${minutes}m ${seconds}s';
  }

  String _formatBlocksPerMinute(int blockCount, Duration elapsed) {
    if (blockCount <= 0 || elapsed.inMilliseconds <= 0) {
      return '0.0';
    }
    final double minutes =
        elapsed.inMilliseconds / Duration.millisecondsPerMinute;
    return (blockCount / minutes).toStringAsFixed(1);
  }
}

String _cleanBookTitleImpl(String raw, {bool checkHtmlTags = true}) {
  String value = raw.trim();
  // Peel nested presentation wrappers without changing the title itself.
  while (true) {
    final String previous = value;
    final fence = RegExp(
      r'^```[^\r\n`]*\r?\n([\s\S]*?)\r?\n```$',
    ).firstMatch(value);
    if (fence != null) value = fence.group(1)!.trim();
    value = value
        .replaceFirst(
          RegExp(
            r'^(?:(?:好的|当然|可以|没问题)[，,。.!！\s]*)?(?:(?:以下|下面)是)?(?:译文|翻译(?:结果|内容)?)(?:如下)?\s*[:：]',
          ),
          '',
        )
        .replaceFirst(
          RegExp(
            r"^(?:(?:sure|certainly|of course|okay|ok)[,!.]?\s*)?(?:here(?:'s| is)\s+)?(?:the\s+)?(?:translation(?: result)?|translated (?:text|html(?: fragment)?))(?:\s+is)?\s*[:：]",
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    value = value
        .replaceFirst(RegExp(r'^(?:#{1,6}|>|[-+*]|\d+[.)])\s+'), '')
        .trim();
    for (final String marker in <String>['**', '__', '~~', '*', '_']) {
      if (value.length >= marker.length * 2 &&
          value.startsWith(marker) &&
          value.endsWith(marker)) {
        value = value
            .substring(marker.length, value.length - marker.length)
            .trim();
        break;
      }
    }
    for (final pair in <(String, String)>[
      ('"', '"'),
      ("'", "'"),
      ('「', '」'),
      ('『', '』'),
      ('“', '”'),
      ('‘', '’'),
      ('＂', '＂'),
      ('«', '»'),
    ]) {
      if (value.length >= 2 &&
          value.startsWith(pair.$1) &&
          value.endsWith(pair.$2)) {
        value = value.substring(1, value.length - 1).trim();
        break;
      }
    }
    if (value == previous) break;
  }
  if (value.isEmpty) {
    throw const FormatException('Empty translated book title');
  }
  // A paired presentation tag is still a wrapper, even when literal angle
  // brackets (such as a generic type parameter) are allowed in XML text.
  // P2-#15: the relaxed path must still reject HTML comments and markup
  // that does not span the whole title (for example "<b>中文书名</b>：副标题"
  // or an unclosed "<b>"); only a lone literal such as "<T>" stays allowed.
  if (!checkHtmlTags &&
      (RegExp(
            r'^<([A-Za-z][\w:-]*)\b[^>]*>[\s\S]*</\1\s*>$',
            caseSensitive: false,
          ).hasMatch(value) ||
          _EpubTranslationStrategy._slotHtmlCommentPattern.hasMatch(value) ||
          _hasNonLiteralTagImpl(value))) {
    throw const TranslationParseException(
      'Translated book title contains an HTML wrapper.',
    );
  }
  _EpubTranslationStrategy._validateIndividualSlotTranslation(
    sourceText: value,
    translatedText: value,
    checkHtmlTags: checkHtmlTags,
  );
  return value;
}

/// P2-#15: whether [value] contains tag-shaped markup other than a lone
/// single-letter literal like `<T>` (no attributes and no closing tag,
/// plausibly a generic type parameter). P2-#8: the literal must not be a
/// real HTML element — `<B>`/`<I>` (or their lowercase forms) are genuine
/// HTML tags and stay rejected, unlike `<t>`. Catches unclosed tags
/// (`<b>中文书名`) and embedded markup (`<b>中文书名</b>：副标题`) that the
/// full-wrapper check misses. A `<` not abutting a letter (as in `a < b`)
/// is plain text, not a tag.
bool _hasNonLiteralTagImpl(String value) {
  final RegExp tagPattern = RegExp(r'<(/?)([A-Za-z][\w:-]*)(\s[^<>]*)?/?>');
  for (final RegExpMatch match in tagPattern.allMatches(value)) {
    final RegExpMatch? literal = RegExp(
      r'^<([A-Za-z])>$',
    ).firstMatch(match.group(0)!);
    if (literal != null &&
        !EpubChapterTranslator._singleLetterHtmlElements.contains(
          literal.group(1)!.toLowerCase(),
        )) {
      continue;
    }
    return true;
  }
  return false;
}

String _apiRequestBreakdownImpl(Map<String, Object> usage) {
  const labels = {
    'styleProfile': '风格',
    'initialBookMemory': '初始记忆',
    'chapterMemory': '章节记忆',
    'chapterMemoryBatch': '批量章节记忆',
    'bodyRepair': '正文补译',
    'translation': '正文',
    'semanticReview': '语义复核',
    'semanticSourceAnalysis': '原文释义',
    'semanticDraftAnalysis': '独立译文释义',
    'semanticEquivalence': '含义等价核对',
    'semanticReviewRepair': '有限审校修复',
    'semanticVerification': '修正验证',
    'bookTitle': '书名',
    'probe': '连接测试',
  };
  final byKind = usage['byKind'] as Map;
  return byKind.isEmpty
      ? '全部缓存命中'
      : byKind.entries
            .map((e) => '${labels[e.key] ?? e.key} ${e.value} 次')
            .join('，');
}

String _truncateUtf16Impl(String value, int limit) {
  if (value.length <= limit) return value;
  // Do not leave a dangling high surrogate at the truncation boundary.
  int end = limit;
  if (end > 0 &&
      value.codeUnitAt(end - 1) >= 0xd800 &&
      value.codeUnitAt(end - 1) <= 0xdbff) {
    end -= 1;
  }
  return value.substring(0, end);
}

/// Keep valid JSON and prioritize terminology over rolling summaries.
/// Each section has its own serialized budget, so fallback requests remain

Map<String, String> _fallbackContextMessageImpl(
  TranslationBatchContext context,
) {
  Object? bounded(Object? value, int budget) {
    if (value is String) {
      String text = _truncateUtf16Impl(value, budget);
      while (jsonEncode(text).length > budget && text.isNotEmpty) {
        text = _truncateUtf16Impl(text, text.length ~/ 2);
      }
      return text;
    }
    if (value is List) {
      final List<Object?> result = <Object?>[];
      for (final Object? item in value) {
        final int remaining = budget - jsonEncode(result).length - 1;
        if (remaining < 32) break;
        final Object? clipped = bounded(item, remaining);
        if (jsonEncode(<Object?>[...result, clipped]).length > budget) break;
        result.add(clipped);
      }
      return result;
    }
    if (value is Map) {
      final Map<String, Object?> result = <String, Object?>{};
      for (final MapEntry<dynamic, dynamic> entry in value.entries) {
        final String key = entry.key.toString();
        final int remaining =
            budget - jsonEncode(result).length - jsonEncode(key).length - 2;
        if (remaining < 32) break;
        final Object? clipped = bounded(entry.value, remaining);
        if (jsonEncode(<String, Object?>{...result, key: clipped}).length >
            budget) {
          break;
        }
        result[key] = clipped;
      }
      return result;
    }
    return value;
  }

  final Map<String, Object?> memory =
      context.bookMemory ?? const <String, Object?>{};
  return <String, String>{
    'role': 'system',
    'content':
        'Read-only reference context follows. Use it for terminology, '
        'continuity, and pronouns. Do not translate or return this context; '
        'translate only the HTML fragment or text in the user message.\n'
        '${jsonEncode(<String, Object?>{
          'chapterTitle': bounded(context.chapterTitle, 512),
          'before': bounded(context.before.map((s) => s.toJson()).toList(), 2048),
          'after': bounded(context.after.map((s) => s.toJson()).toList(), 2048),
          if (context.lockedGlossary.isNotEmpty) 'lockedGlossary': bounded(context.lockedGlossary, 4096),
          if (context.lockedGlossaryNotes.isNotEmpty) 'lockedGlossaryNotes': bounded(context.lockedGlossaryNotes, 2048),
          'bookMemory': <String, Object?>{if (memory.containsKey('glossary')) 'glossary': bounded(memory['glossary'], 8192), if (memory.containsKey('bookSummary')) 'bookSummary': bounded(memory['bookSummary'], 1024), if (memory.containsKey('recentChapters')) 'recentChapters': bounded(memory['recentChapters'], 2048), if (memory.containsKey('styleGuide')) 'styleGuide': bounded(memory['styleGuide'], 512)},
        })}',
  };
}

Map<String, int> _countBlocksByChapterImpl(Iterable<String> scopedKeys) {
  final counts = <String, int>{};
  for (final key in scopedKeys) {
    final separator = key.indexOf('\u0000');
    if (separator < 0) continue;
    final chapterPath = key.substring(0, separator);
    counts.update(chapterPath, (count) => count + 1, ifAbsent: () => 1);
  }
  return counts;
}

/// Mutable selection state for
/// [EpubChapterTranslator.selectMemorySnapshotForTest] (性能-#38).
@visibleForTesting
class MemorySnapshotCursor {
  int index = 0;
  Object? winner;
  int lastPosition = -1;
}

class _TimedBatchResult {
  const _TimedBatchResult({
    required this.batch,
    required this.translatedBlocks,
    required this.batchNumber,
    required this.elapsed,
  });

  final TranslationBlockBatch batch;
  final List<String> translatedBlocks;
  final int batchNumber;
  final Duration elapsed;
}
