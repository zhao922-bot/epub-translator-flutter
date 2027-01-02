part of 'epub_chapter_translator.dart';

class _BookMemory {
  const _BookMemory({
    this.bookSummary = '',
    this.styleGuide = const <String>[],
    this.glossary = const <Map<String, String>>[],
    this.recentChapters = const <_ChapterMemory>[],
    this.styleProfile = TranslationStyleProfile.empty,
    this.styleProfileConfirmed = false,
  });

  static const _BookMemory empty = _BookMemory();

  factory _BookMemory.fromJson(
    Map<String, Object?> json, {
    bool trustedLocks = false,
  }) {
    final Object? rawStyleProfile = json['styleProfile'];
    final TranslationStyleProfile styleProfile =
        rawStyleProfile is Map<String, Object?>
        ? TranslationStyleProfile.fromJson(rawStyleProfile)
        : rawStyleProfile is Map
        ? TranslationStyleProfile.fromJson(
            rawStyleProfile.map(
              (Object? key, Object? value) =>
                  MapEntry<String, Object?>(key.toString(), value),
            ),
          )
        : TranslationStyleProfile.empty;
    return _BookMemory(
      bookSummary: _stringValue(json['bookSummary']),
      styleGuide: _stringList(
        json['styleGuide'],
        limit: _MemorySampling._memoryListLimit,
      ),
      glossary: _mergeGlossary(
        _glossaryList(json['glossary'], trustedLocks: trustedLocks),
        const [],
      ),
      recentChapters: _chapterMemoryList(
        json['recentChapters'],
        trustedLocks: trustedLocks,
      ),
      styleProfile: styleProfile,
      styleProfileConfirmed:
          trustedLocks && json['styleProfileConfirmed'] == true,
    );
  }

  final String bookSummary;
  final List<String> styleGuide;
  final List<Map<String, String>> glossary;
  final List<_ChapterMemory> recentChapters;
  final TranslationStyleProfile styleProfile;
  final bool styleProfileConfirmed;

  bool get isEmpty =>
      bookSummary.trim().isEmpty &&
      styleGuide.isEmpty &&
      glossary.isEmpty &&
      recentChapters.isEmpty &&
      styleProfile.isEmpty;

  _BookMemory copyWith({
    String? bookSummary,
    List<String>? styleGuide,
    List<Map<String, String>>? glossary,
    List<_ChapterMemory>? recentChapters,
    TranslationStyleProfile? styleProfile,
    bool? styleProfileConfirmed,
    bool clearStyleProfile = false,
  }) {
    return _BookMemory(
      bookSummary: bookSummary ?? this.bookSummary,
      styleGuide: styleGuide ?? this.styleGuide,
      glossary: glossary ?? this.glossary,
      recentChapters: recentChapters ?? this.recentChapters,
      styleProfile: clearStyleProfile
          ? TranslationStyleProfile.empty
          : (styleProfile ?? this.styleProfile),
      styleProfileConfirmed: clearStyleProfile
          ? false
          : (styleProfileConfirmed ?? this.styleProfileConfirmed),
    );
  }

  _BookMemory mergeChapter(_ChapterMemory chapter) {
    if (chapter.isEmpty) {
      return this;
    }
    final List<_ChapterMemory> mergedRecent = <_ChapterMemory>[
      ...recentChapters,
      chapter,
    ];
    final List<_ChapterMemory> limitedRecent =
        mergedRecent.length <= _MemorySampling._recentChapterMemoryLimit
        ? mergedRecent
        : mergedRecent.sublist(
            mergedRecent.length - _MemorySampling._recentChapterMemoryLimit,
          );

    return _BookMemory(
      bookSummary: bookSummary,
      styleGuide: styleGuide,
      glossary: _mergeGlossary(glossary, chapter.glossary),
      recentChapters: List<_ChapterMemory>.unmodifiable(limitedRecent),
      styleProfile: styleProfile,
      styleProfileConfirmed: styleProfileConfirmed,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (bookSummary.trim().isNotEmpty) 'bookSummary': bookSummary.trim(),
      'styleGuide': styleGuide,
      'glossary': glossary,
      'recentChapters': recentChapters
          .map((_ChapterMemory chapter) => chapter.toJson())
          .toList(growable: false),
      if (!styleProfile.isEmpty) 'styleProfile': styleProfile.toJson(),
      if (styleProfileConfirmed) 'styleProfileConfirmed': true,
    };
  }

  static String _stringValue(Object? value) {
    return value is String ? value.trim() : '';
  }

  static List<String> _stringList(Object? value, {required int limit}) {
    if (value is! List<Object?>) {
      return const <String>[];
    }
    return value
        .whereType<String>()
        .map((String item) => item.trim())
        .where((String item) => item.isNotEmpty)
        .take(limit)
        .toList(growable: false);
  }

  static List<Map<String, String>> _glossaryList(
    Object? value, {
    bool trustedLocks = false,
  }) {
    if (value is! List<Object?>) {
      return const <Map<String, String>>[];
    }
    return value
        .whereType<Map<Object?, Object?>>()
        .map((Map<Object?, Object?> item) {
          final String source = _stringValue(item['source']);
          final String target = _stringValue(item['target']);
          if (source.isEmpty || target.isEmpty) {
            return null;
          }
          // A model-declared locked:true is never trusted: only
          // user-supplied locks (withLockedGlossary) and restored
          // checkpoints (trustedLocks) may mark an entry locked. Otherwise
          // a model lock could freeze a stale model term against the user's
          // explicit lock.
          return <String, String>{
            'source': source,
            'target': target,
            if (trustedLocks &&
                (item['locked'] == true || item['locked'] == 'true'))
              'locked': 'true',
            if (trustedLocks && item['canonical'] == 'true')
              'canonical': 'true',
            if (int.tryParse('${item['lastUsed']}') != null)
              'lastUsed': '${item['lastUsed']}',
          };
        })
        .whereType<Map<String, String>>()
        .toList(growable: false);
  }

  static List<_ChapterMemory> _chapterMemoryList(
    Object? value, {
    bool trustedLocks = false,
  }) {
    if (value is! List<Object?>) {
      return const <_ChapterMemory>[];
    }
    return value
        .whereType<Map<Object?, Object?>>()
        .map(
          (Map<Object?, Object?> item) => _ChapterMemory.fromJson(
            item.map(
              (Object? key, Object? value) =>
                  MapEntry<String, Object?>(key.toString(), value),
            ),
            trustedLocks: trustedLocks,
          ),
        )
        .where((_ChapterMemory chapter) => !chapter.isEmpty)
        .take(_MemorySampling._recentChapterMemoryLimit)
        .toList(growable: false);
  }

  static List<Map<String, String>> _mergeGlossary(
    List<Map<String, String>> existing,
    List<Map<String, String>> incoming,
  ) {
    // Logical monotonic timestamps are deterministic and survive checkpoints;
    // an incoming mention is a use, not merely a newly inserted mapping.
    final merged = <String, Map<String, String>>{};
    int clock = 0;
    for (final entry in existing) {
      clock = max(clock, int.tryParse(entry['lastUsed'] ?? '') ?? 0);
    }
    for (final entry in existing) {
      merged[entry['source']!.toLowerCase()] = {
        ...entry,
        'lastUsed': entry['lastUsed'] ?? '${++clock}',
      };
    }
    for (final entry in incoming) {
      final key = entry['source']!.toLowerCase();
      final previous = merged[key];
      final bool previousStable =
          previous?['locked'] == 'true' || previous?['canonical'] == 'true';
      final bool incomingLocked = entry['locked'] == 'true';
      merged[key] = {
        ...entry,
        // Recurring entity spellings survive chapter-summary drift. Ordinary
        // contextual terms may still evolve; explicit user locks always win.
        if (previousStable && !incomingLocked) ...previous!,
        'lastUsed': '${++clock}',
      };
    }
    while (true) {
      final canonical = merged.entries
          .where(
            (e) =>
                e.value['locked'] != 'true' && e.value['canonical'] == 'true',
          )
          .toList();
      // Keep the bounded source-derived entity registry separate from the
      // rolling contextual terms. New chapter vocabulary cannot evict a
      // secondary character. The registry itself is capped at 64 aliases.
      final candidates = canonical.length > 64
          ? canonical
          : merged.length - canonical.length >
                _MemorySampling._memoryGlossaryLimit
          ? merged.entries
                .where(
                  (e) =>
                      e.value['locked'] != 'true' &&
                      e.value['canonical'] != 'true',
                )
                .toList()
          : <MapEntry<String, Map<String, String>>>[];
      // Locked entries are exempt even when the user locks more than 32 terms.
      if (candidates.isEmpty) break;
      candidates.sort((a, b) {
        final age = int.parse(
          a.value['lastUsed']!,
        ).compareTo(int.parse(b.value['lastUsed']!));
        return age != 0 ? age : a.key.compareTo(b.key);
      });
      final evicted = candidates.first;
      merged.remove(evicted.key);
      AppLogger.warn(
        'Rolling glossary LRU evicted: ${evicted.value['source']}',
        tag: 'book-memory',
      );
    }
    return merged.values.toList(growable: false);
  }

  /// LRU by last incoming mention, with lexical ties; user locks never expire.
  static const String glossaryEvictionPolicy =
      'lru-with-bounded-source-entities-v2';

  _BookMemory withLockedGlossary(String mappings) {
    final parsed = parseLockedGlossary(mappings);
    final locked = <Map<String, String>>[];
    for (final entry in parsed.entries) {
      for (final variant in expandLockedGlossaryVariants(entry.source)) {
        locked.add({
          'source': variant,
          'target': entry.target,
          'locked': 'true',
        });
      }
    }
    return copyWith(glossary: _mergeGlossary(glossary, locked));
  }
}
