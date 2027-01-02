part of 'epub_chapter_translator.dart';

abstract final class _MemorySampling {
  static const int _initialMemoryFrontMatterLimit = 2;

  static const int _initialMemoryContentLimit = 2;

  static const int _memoryChapterTextLimit = 2400;

  static const int _minimumRepresentativeStyleCharacters = 240;

  static const int _memoryListLimit = 8;

  static const int _memoryGlossaryLimit = 32;

  static const int _recentChapterMemoryLimit = 2;

  /// Samples meaningful front matter plus early/middle/late body chapters.
  ///
  /// Indexes, contents, copyright pages, credits and other structural matter
  /// must not influence the inferred writing style even when an EPUB uses
  /// opaque filenames or generic document titles.
  static List<Map<String, String>> _styleProfileSourceChapters(
    List<InspectedChapter> chapters,
  ) => [
    for (final entry in _styleProfileCandidates(chapters))
      _styleSample(entry.chapter, entry.role),
  ].where((sample) => sample['text']!.isNotEmpty).toList(growable: false);

  static Map<String, String> _styleSample(
    InspectedChapter chapter,
    String role,
  ) => {
    'path': chapter.path,
    'title': chapter.title,
    'category': chapter.category.name,
    'role': role,
    'text': _representativeStyleText(chapter.blocks),
  };

  static Future<List<Map<String, String>>> restoredStyleProfileSourceChapters(
    List<InspectedChapter> chapters, {
    required bool Function() isCancelled,
    void Function(int, int)? onProgress,
  }) async {
    if (isCancelled()) throw const TranslationCancelledException();
    // Selection uses retained chapter metadata/source excerpts. Do not parse
    // all released HTML just to decide which three body chapters to sample.
    final candidates = _styleProfileCandidates(chapters);
    final samples = <Map<String, String>>[];
    for (final entry in candidates) {
      final chapter = await ChapterSourceRestorer.restoreChapter(
        chapter: entry.chapter,
        isCancelled: isCancelled,
        onProgress: onProgress,
      );
      final sample = _styleSample(chapter, entry.role);
      if (sample['text']!.isNotEmpty) samples.add(sample);
      // Only the bounded text survives this iteration, not restored blocks.
    }
    if (isCancelled()) throw const TranslationCancelledException();
    return samples;
  }

  static List<({InspectedChapter chapter, String role})>
  _styleProfileCandidates(List<InspectedChapter> chapters) {
    final List<InspectedChapter> eligible = chapters
        .where((InspectedChapter chapter) => chapter.includeInTranslation)
        .where((InspectedChapter chapter) => chapter.blocks.isNotEmpty)
        .where(
          (InspectedChapter chapter) => !_excludeFromStyleSampling(chapter),
        )
        .toList(growable: false);
    if (eligible.isEmpty) {
      return const [];
    }

    final List<InspectedChapter> selected = <InspectedChapter>[];
    final Map<String, String> rolesByPath = <String, String>{};
    void add(InspectedChapter chapter, String role) {
      if (selected.any((InspectedChapter c) => c.path == chapter.path)) {
        return;
      }
      selected.add(chapter);
      rolesByPath[chapter.path] = role;
    }

    for (final InspectedChapter chapter
        in eligible
            .where(
              (InspectedChapter c) => c.category == ChapterCategory.frontMatter,
            )
            .where(_isMeaningfulFrontMatter)
            .take(2)) {
      add(chapter, 'frontMatter');
    }

    final List<InspectedChapter> contentCandidates = eligible
        .where((InspectedChapter c) => c.category == ChapterCategory.content)
        .toList(growable: false);
    final List<InspectedChapter> substantialContent = contentCandidates
        .where(
          (InspectedChapter chapter) =>
              chapter.blocks.every((block) => block.sourceText.isEmpty)
              ? _normalizedStyleLength([
                      ExtractedBlock(
                        id: '',
                        tagName: '',
                        sourceHtml: '',
                        sourceText: chapter.body,
                      ),
                    ], _minimumRepresentativeStyleCharacters) >=
                    _minimumRepresentativeStyleCharacters
              : _hasRepresentativeStyleText(chapter.blocks),
        )
        .toList(growable: false);
    final int desiredRepresentativeCount = min(3, contentCandidates.length);
    final List<InspectedChapter> content =
        desiredRepresentativeCount > 0 &&
            substantialContent.length >= desiredRepresentativeCount
        ? substantialContent
        : contentCandidates;
    final List<InspectedChapter> representativeContent =
        _representativeContentChapters(content);
    for (int index = 0; index < representativeContent.length; index += 1) {
      final String role = switch (index) {
        0 => 'earlyContent',
        1 when representativeContent.length >= 3 => 'middleContent',
        _ => 'lateContent',
      };
      add(representativeContent[index], role);
    }

    if (selected.length < 2) {
      for (final InspectedChapter chapter in eligible) {
        add(chapter, 'fallback');
        if (selected.length >= 4) {
          break;
        }
      }
    }

    return [
      for (final chapter in selected)
        (chapter: chapter, role: rolesByPath[chapter.path] ?? 'fallback'),
    ];
  }

  static List<InspectedChapter> _representativeContentChapters(
    List<InspectedChapter> content,
  ) {
    if (content.length <= 3) {
      return content;
    }
    return <InspectedChapter>[
      content.first,
      content[content.length ~/ 2],
      content.last,
    ];
  }

  static bool _excludeFromStyleSampling(InspectedChapter chapter) {
    if (chapter.category == ChapterCategory.ancillary ||
        chapter.category == ChapterCategory.reference ||
        chapter.category == ChapterCategory.backMatter) {
      return true;
    }
    final String normalizedPath = chapter.path
        .replaceAll('\\', '/')
        .toLowerCase();
    final String fileName = normalizedPath.split('/').last;
    final String normalizedTitle = chapter.title.trim().toLowerCase();
    if (RegExp(r'^(nav|navigation)(\.[^.]+)?$').hasMatch(fileName) ||
        RegExp(r'(^|[-_.])(fn|footnotes?)([-_.]|$)').hasMatch(fileName) ||
        <String>{
          'footnote',
          'footnotes',
          'navigation',
          'table of contents',
          'contents',
        }.contains(normalizedTitle)) {
      return true;
    }
    // Match title and basename independently: directory names and words such
    // as discovery/recovery must not turn a body chapter into a cover page.
    // Dart \b treats '_' as a word character, so \bcover\b misses
    // cover_page.xhtml: use an explicit non-alphanumeric boundary instead.
    final excludedWords = RegExp(
      r'(?:^|[^A-Za-z0-9])(?:index|table[\s_-]+of[\s_-]+contents|contents|'
      r'copyright|cover|title[\s_-]+page|acknowledg(?:e?ments?|ement)?|'
      r'illustrations?|about[\s_-]+the[\s_-]+author|bibliography|endnotes?|'
      r'about[\s_-]+the[\s_-]+publisher|book[\s_-]+perk|card[\s_-]+page|'
      r'advertisements?|also[\s_-]+by|books[\s_-]+by)(?:$|[^A-Za-z0-9])',
      caseSensitive: false,
    );
    return excludedWords.hasMatch(fileName) ||
        excludedWords.hasMatch(normalizedTitle) ||
        const [
          '_ind_',
          '_toc_',
          '_cop_',
          '_cvi_',
          '_tp_',
          '_ack_',
          '_ill_',
          '_ata_',
        ].any(normalizedPath.contains);
  }

  static bool _isMeaningfulFrontMatter(InspectedChapter chapter) {
    // Same underscore-aware boundary as _excludeFromStyleSampling: \b
    // misses prologue_page.xhtml because '_' counts as a word character.
    final words = RegExp(
      r'(?:^|[^A-Za-z0-9])(?:preface|foreword|introduction|prologue)(?:$|[^A-Za-z0-9])',
      caseSensitive: false,
    );
    final fileName = chapter.path.replaceAll('\\', '/').split('/').last;
    return words.hasMatch(chapter.title) ||
        words.hasMatch(fileName) ||
        chapter.path.toLowerCase().contains('_prf_');
  }

  static String _representativeStyleText(List<ExtractedBlock> blocks) {
    final List<ExtractedBlock> texts = blocks
        .where(
          (ExtractedBlock block) =>
              _styleNonWhitespace.hasMatch(block.sourceText),
        )
        .toList(growable: false);
    if (texts.isEmpty) {
      return '';
    }
    if (texts.length <= 12) {
      return _boundedStyleText(texts, _memoryChapterTextLimit);
    }

    const int segmentBlocks = 4;
    const int segmentCharacterLimit = _memoryChapterTextLimit ~/ 3;
    final int middleStart = max(0, (texts.length - segmentBlocks) ~/ 2);
    final int endingStart = max(0, texts.length - segmentBlocks);
    final List<ExtractedBlock> opening = texts.take(segmentBlocks).toList();
    final List<ExtractedBlock> middle = texts
        .skip(middleStart)
        .take(segmentBlocks)
        .toList();
    final List<ExtractedBlock> ending = texts
        .skip(endingStart)
        .take(segmentBlocks)
        .toList();

    return <String>[
      '[Opening]\n${_boundedStyleText(opening, segmentCharacterLimit)}',
      '[Middle]\n${_boundedStyleText(middle, segmentCharacterLimit)}',
      '[Ending]\n${_boundedStyleText(ending, segmentCharacterLimit)}',
    ].join('\n');
  }

  static bool _hasRepresentativeStyleText(List<ExtractedBlock> blocks) {
    // The opening four nonempty blocks occur in either sampling layout.
    // Stop as soon as their normalized prefix meets the threshold. For thin
    // openings retain the historical middle/ending and label length rules.
    const threshold = _minimumRepresentativeStyleCharacters;
    final nonempty = blocks.where(
      (block) => _styleNonWhitespace.hasMatch(block.sourceText),
    );
    if (_normalizedStyleLength(nonempty.take(4), threshold) >= threshold) {
      return true;
    }
    final texts = nonempty.toList(growable: false);
    if (texts.length <= 12) {
      return _normalizedStyleLength(texts, threshold) >= threshold;
    }
    int length = '[Opening]\n\n[Middle]\n\n[Ending]\n'.length;
    for (final start in [0, (texts.length - 4) ~/ 2, texts.length - 4]) {
      length += _normalizedStyleLength(
        texts.skip(start).take(4),
        threshold - length,
      );
      if (length >= threshold) return true;
    }
    return false;
  }

  static int _normalizedStyleLength(
    Iterable<ExtractedBlock> blocks,
    int stopAt,
  ) {
    final whitespace = RegExp(r'\s');
    int length = 0;
    bool pendingSpace = false;
    for (final block in blocks) {
      final text = block.sourceText;
      final (start, end) = _styleTextBounds(text);
      for (int index = start; index < end; index++) {
        if (whitespace.hasMatch(text[index])) {
          pendingSpace = length > 0;
          continue;
        }
        if (pendingSpace) length++;
        pendingSpace = false;
        length++;
        if (length >= stopAt) return stopAt;
      }
      pendingSpace = length > 0;
    }
    return length;
  }

  static String _boundedStyleText(Iterable<ExtractedBlock> blocks, int limit) {
    final buffer = StringBuffer();
    final whitespace = RegExp(r'\s');
    bool pendingSpace = false;
    for (final block in blocks) {
      final text = block.sourceText;
      final (start, end) = _styleTextBounds(text);
      for (int index = start; index < end; index++) {
        final character = text[index];
        if (whitespace.hasMatch(character)) {
          pendingSpace = buffer.isNotEmpty;
          continue;
        }
        if (pendingSpace) buffer.write(' ');
        pendingSpace = false;
        buffer.write(character);
        // Read one extra normalized character to preserve the old <= limit
        // boundary (an exactly-full sample must not acquire an ellipsis).
        if (buffer.length > limit) {
          return '${unicodeSafePrefix(buffer.toString(), limit - 3)}...';
        }
      }
      pendingSpace = buffer.isNotEmpty;
    }
    return buffer.toString();
  }

  // String.trim additionally removes NEXT LINE (U+0085), unlike RegExp \s.
  // Preserve block-edge trimming without allocating whole-block substrings.
  static final RegExp _styleTrimWhitespace = RegExp(r'[\s\u0085]');

  static final RegExp _styleNonWhitespace = RegExp(r'[^\s\u0085]');

  static (int, int) _styleTextBounds(String text) {
    int start = 0;
    int end = text.length;
    while (start < end && _styleTrimWhitespace.hasMatch(text[start])) {
      start++;
    }
    while (end > start && _styleTrimWhitespace.hasMatch(text[end - 1])) {
      end--;
    }
    return (start, end);
  }

  static TranslationStyleProfile _parseStyleProfileResponse(
    Map<String, Object?> jsonPayload,
  ) {
    Object? candidate = jsonPayload['styleProfile'];
    if (candidate is! Map) {
      candidate = jsonPayload;
    }
    final Map<String, Object?> styleJson = <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in candidate.entries)
        entry.key.toString(): entry.value,
    };
    // Common alternate key names from model drift.
    styleJson.putIfAbsent(
      'primaryGenre',
      () => styleJson['genre'] ?? styleJson['primary_genre'],
    );
    styleJson.putIfAbsent(
      'secondaryGenres',
      () => styleJson['secondary'] ?? styleJson['tags'],
    );
    styleJson.putIfAbsent(
      'translationConstraints',
      () => styleJson['constraints'] ?? styleJson['do'],
    );
    final TranslationStyleProfile profile = TranslationStyleProfile.fromJson(
      styleJson,
    );
    if (!profile.isEmpty) {
      return profile;
    }
    // Last-resort: if model only returned a genre-like string field.
    final String genre = TranslationStyleProfile.fromJson(<String, Object?>{
      'primaryGenre': styleJson['primaryGenre'],
    }).primaryGenre;
    if (genre.isEmpty) {
      return TranslationStyleProfile.empty;
    }
    return TranslationStyleProfile(
      primaryGenre: genre,
      confidence: TranslationStyleConfidenceParsing.parse(
        styleJson['confidence'],
      ),
    );
  }

  static List<Map<String, String>> _initialMemorySourceChapters(
    List<InspectedChapter> chapters,
  ) {
    final List<InspectedChapter> eligibleChapters = chapters
        .where(
          (InspectedChapter chapter) =>
              chapter.includeInTranslation &&
              !FootnoteBatchPlanner.isStandaloneFootnoteChapter(chapter),
        )
        .toList(growable: false);
    final List<InspectedChapter> selected = <InspectedChapter>[];

    void addChapter(InspectedChapter chapter) {
      if (selected.any(
        (InspectedChapter selectedChapter) =>
            selectedChapter.path == chapter.path,
      )) {
        return;
      }
      selected.add(chapter);
    }

    for (final InspectedChapter chapter
        in eligibleChapters
            .where(
              (InspectedChapter chapter) =>
                  chapter.category == ChapterCategory.frontMatter,
            )
            .take(_initialMemoryFrontMatterLimit)) {
      addChapter(chapter);
    }
    for (final InspectedChapter chapter
        in eligibleChapters
            .where(
              (InspectedChapter chapter) =>
                  chapter.category == ChapterCategory.content,
            )
            .take(_initialMemoryContentLimit)) {
      addChapter(chapter);
    }
    if (selected.isEmpty) {
      for (final InspectedChapter chapter in eligibleChapters.take(
        _initialMemoryFrontMatterLimit + _initialMemoryContentLimit,
      )) {
        addChapter(chapter);
      }
    }

    return selected
        .map(
          (InspectedChapter chapter) => <String, String>{
            'title': chapter.title,
            'category': chapter.category.name,
            'text': _chapterMemoryText(chapter),
          },
        )
        .where((Map<String, String> chapter) => chapter['text']!.isNotEmpty)
        .toList(growable: false);
  }

  static String _chapterMemoryText(
    InspectedChapter chapter, {
    bool preferTranslated = false,
    Set<String> degradedBlockIds = const <String>{},
    int limit = _memoryChapterTextLimit,
  }) {
    final StringBuffer excerpt = StringBuffer();
    final RegExp whitespace = RegExp(r'\s');
    bool pendingSpace = false;
    // Only parse blocks needed for this excerpt. Collapse whitespace while
    // copying into a bounded buffer, rather than joining the entire chapter
    // and allocating another whole-chapter string to normalize it.
    for (final ExtractedBlock block in chapter.blocks) {
      if (degradedBlockIds.contains(
        EpubRepacker.degradedKeyForBlock(
          chapterPath: chapter.path,
          blockId: block.id,
        ),
      )) {
        continue;
      }
      final String? translatedHtml = block.translatedHtml;
      final String text =
          preferTranslated &&
              translatedHtml != null &&
              translatedHtml.trim().isNotEmpty
          ? _plainTextFromHtmlFragment(translatedHtml)
          : block.sourceText;
      for (int index = 0; index < text.length; index += 1) {
        final String character = text[index];
        if (whitespace.hasMatch(character)) {
          pendingSpace = excerpt.isNotEmpty;
          continue;
        }
        if (pendingSpace) {
          excerpt.write(' ');
          pendingSpace = false;
        }
        if (excerpt.length < limit) {
          excerpt.write(character);
        }
        if (excerpt.length >= limit) {
          final text = excerpt.toString();
          return '${unicodeSafePrefix(text, limit - 3)}...';
        }
      }
      // The old newline between nonempty blocks collapses to one space.
      pendingSpace = excerpt.isNotEmpty;
    }
    return excerpt.toString();
  }

  static String _plainTextFromHtmlFragment(String value) {
    return XhtmlHtmlCompatibility.parseFragment(value).text ?? '';
  }

  static TranslationStyleProfile _styleProfileFromBookMemoryJson(
    Map<String, Object?>? bookMemory,
  ) {
    if (bookMemory == null) {
      return TranslationStyleProfile.empty;
    }
    final Object? raw = bookMemory['styleProfile'];
    if (raw is Map<String, Object?>) {
      return TranslationStyleProfile.fromJson(raw);
    }
    if (raw is Map) {
      return TranslationStyleProfile.fromJson(
        raw.map(
          (Object? key, Object? value) =>
              MapEntry<String, Object?>(key.toString(), value),
        ),
      );
    }
    return TranslationStyleProfile.empty;
  }

  static bool _styleProfileConfirmedFromBookMemoryJson(
    Map<String, Object?>? bookMemory,
  ) {
    if (bookMemory == null) {
      return false;
    }
    final Object? raw = bookMemory['styleProfileConfirmed'];
    return raw == true;
  }
}
