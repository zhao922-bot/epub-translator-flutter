part of 'epub_chapter_translator.dart';

/// A companion in the non-evictable jobs directory, saved before progress.
/// Reuses the cache store's atomic checkpoint writer without modifying its
/// third-batch implementation or the public JobResumeState schema. The JSON
/// memory envelope lives in currentChapter on this internal-only checkpoint.
class _BookMemoryCheckpoint {
  _BookMemoryCheckpoint(this.cacheStore, this.jobKey, this.chunkSize);
  static const historySchema =
      '${EpubChapterTranslator.qualityCacheSchemaVersion}:memory-history-v1';
  final TranslationCacheStore cacheStore;
  final String jobKey;
  final int chunkSize;

  /// The durable immutable-chain head and its entry/path watermarks. Advance
  /// these only after the small checkpoint head has been atomically committed.
  String? _timelineHead;
  final Set<String> _persistedPaths = {};
  int _persistedTimelineLength = 0;

  String get key =>
      sha256.convert(utf8.encode('$jobKey:book-memory')).toString();

  Future<
    ({
      _BookMemory memory,
      Set<String> completedChapterPaths,
      List<({String path, _BookMemory memory})> timeline,
      _BookMemory? initialMemory,
      List<_ChapterMemorySample> pendingChapters,
      Set<String> recentFingerprints,
    })?
  >
  load() async {
    try {
      final state = await cacheStore.loadJobState(key);
      if (state == null) {
        AppLogger.info(
          'No compatible memory checkpoint for chunkSize=$chunkSize; older identities are not reused.',
          tag: 'book-memory',
        );
        return null;
      }
      final decoded = jsonDecode(state.currentChapter);
      if (decoded is! Map<String, Object?> ||
          (decoded['schema'] !=
                  EpubChapterTranslator.qualityCacheSchemaVersion &&
              decoded['schema'] != historySchema) ||
          decoded['chunkSize'] != chunkSize ||
          decoded['jobKey'] != jobKey ||
          decoded['memory'] is! Map<String, Object?>) {
        AppLogger.warn(
          'Book memory checkpoint schema/chunkSize mismatch; discarding.',
          tag: 'book-memory',
        );
        return null;
      }
      final memoryJson = decoded['memory'] as Map<String, Object?>;
      // A checkpoint whose envelope is intact but whose memory internals
      // are damaged (wrong types, malformed glossary entries) must be
      // discarded, not silently normalized to empty values: the caller
      // rebuilds the memory via the API instead of translating blind.
      if (!_isIntactMemoryJson(memoryJson)) {
        AppLogger.warn(
          'Book memory checkpoint internals damaged; discarding.',
          tag: 'book-memory',
        );
        return null;
      }
      var rawPaths = decoded['completedChapterPaths'];
      if (rawPaths != null && rawPaths is! List) {
        AppLogger.warn(
          'Book memory checkpoint chapter list damaged; discarding.',
          tag: 'book-memory',
        );
        return null;
      }
      var rawTimeline = decoded['memoryTimeline'];
      final head = decoded['timelineHead'];
      if ((decoded['schema'] == historySchema &&
              decoded['timelineFormat'] != 1) ||
          (decoded['schema'] != historySchema &&
              decoded.containsKey('timelineFormat'))) {
        throw const FormatException(
          'Memory schema and history format mismatch.',
        );
      }
      if (decoded.containsKey('timelineFormat') &&
          decoded['timelineFormat'] != 1) {
        throw const FormatException('Unsupported memory history format.');
      }
      if (decoded['timelineFormat'] == 1 &&
          head == null &&
          decoded['timelineLength'] != 0) {
        throw const FormatException('Missing memory history head.');
      }
      if (decoded['timelineFormat'] == 1 && head == null) {
        rawTimeline = <Object?>[];
        rawPaths = <Object?>[];
      }
      if (head != null) {
        if (head is! String || decoded['timelineFormat'] != 1) {
          throw const FormatException('Invalid memory history head.');
        }
        final chunks = <Map<String, Object?>>[];
        final seen = <String>{};
        String? cursor = head;
        while (cursor != null) {
          if (!seen.add(cursor) || seen.length > 100000) {
            throw const FormatException('Invalid memory history chain.');
          }
          final chunk = await cacheStore.readMemoryChunk(key, cursor);
          if (chunk['entries'] is! List ||
              chunk['paths'] is! List ||
              (chunk['paths'] as List).any((path) => path is! String) ||
              (chunk['previous'] != null && chunk['previous'] is! String)) {
            throw const FormatException('Invalid memory history record.');
          }
          chunks.add(chunk);
          cursor = chunk['previous'] as String?;
        }
        rawTimeline = [
          for (final chunk in chunks.reversed) ...chunk['entries'] as List,
        ];
        rawPaths = [
          for (final chunk in chunks.reversed) ...chunk['paths'] as List,
        ];
        if ((rawTimeline as List).length != decoded['timelineLength']) {
          throw const FormatException('Incomplete memory history.');
        }
      }
      final timeline = _timelineFromJson(rawTimeline);
      if (head != null && timeline.length != (rawTimeline as List).length) {
        throw const FormatException('Damaged memory history snapshot.');
      }
      final initialMemoryJson = decoded['initialMemory'];
      if (initialMemoryJson != null &&
          (initialMemoryJson is! Map<String, Object?> ||
              !_isIntactMemoryJson(initialMemoryJson))) {
        throw const FormatException('Invalid initial memory snapshot.');
      }
      final pendingChapters = _ChapterMemorySample.readPending(
        decoded['pendingChapters'],
      );
      final completedPaths = ((rawPaths as List<Object?>?) ?? [])
          .whereType<String>()
          .toSet();
      if (pendingChapters.any(
        (chapter) => completedPaths.contains(chapter.path),
      )) {
        throw const FormatException(
          'Pending memory includes completed chapters.',
        );
      }
      // Seed the incremental-persist watermark so the first save after a
      // resume does not re-serialize the restored prefix.
      // Legacy envelopes migrate once, on the next successful save.
      _persistedTimelineLength = head == null ? 0 : timeline.length;
      _timelineHead = head as String?;
      _persistedPaths.clear();
      if (head != null) {
        _persistedPaths.addAll(completedPaths);
      }
      return (
        memory: _BookMemory.fromJson(memoryJson, trustedLocks: true),
        completedChapterPaths: completedPaths,
        timeline: timeline,
        initialMemory: initialMemoryJson == null
            ? null
            : _BookMemory.fromJson(
                initialMemoryJson as Map<String, Object?>,
                trustedLocks: true,
              ),
        pendingChapters: pendingChapters,
        recentFingerprints: _ChapterMemoryBatch.readFingerprints(
          decoded['recentFingerprints'],
        ),
      );
    } catch (error) {
      AppLogger.warn(
        'Book memory checkpoint unreadable (${error.runtimeType}); discarding.',
        tag: 'book-memory',
      );
      return null;
    }
  }

  /// Structural integrity check for the memory payload: every present key
  /// must have the expected JSON type, and glossary / recent-chapter
  /// entries must be well-formed objects. Lenient parsing happens later;
  /// this gate decides whether the checkpoint is trustworthy at all.
  static bool _isIntactMemoryJson(Map<String, Object?> memory) {
    if (memory['bookSummary'] != null && memory['bookSummary'] is! String) {
      return false;
    }
    if (memory['styleGuide'] != null && memory['styleGuide'] is! List) {
      return false;
    }
    if (memory['styleProfile'] != null && memory['styleProfile'] is! Map) {
      return false;
    }
    final glossary = memory['glossary'];
    if (glossary != null) {
      if (glossary is! List) return false;
      for (final entry in glossary) {
        if (entry is! Map ||
            entry['source'] is! String ||
            entry['target'] is! String) {
          return false;
        }
      }
    }
    final recentChapters = memory['recentChapters'];
    if (recentChapters != null) {
      if (recentChapters is! List) return false;
      for (final entry in recentChapters) {
        if (entry is! Map) return false;
      }
    }
    return true;
  }

  /// Positional memory history: after each chapter's rolling-memory update,
  /// the snapshot is appended in book order. A retranslated earlier chapter
  /// later looks up the newest entry before its own position instead of
  /// receiving memory that already contains later chapters.
  static List<({String path, _BookMemory memory})> _timelineFromJson(
    Object? raw,
  ) {
    if (raw is! List) return const [];
    final timeline = <({String path, _BookMemory memory})>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final Map<Object?, Object?> map = entry;
      final path = map['path'];
      final memory = map['memory'];
      if (path is! String || path.isEmpty || memory is! Map<String, Object?>) {
        continue;
      }
      if (!_isIntactMemoryJson(memory)) continue;
      timeline.add((
        path: path,
        memory: _BookMemory.fromJson(memory, trustedLocks: true),
      ));
    }
    return timeline;
  }

  Future<void> save(
    _BookMemory memory, {
    Set<String> completedChapterPaths = const {},
    List<({String path, _BookMemory memory})> timeline = const [],
    _BookMemory? initialMemory,
    List<_ChapterMemorySample> pendingChapters = const [],
    Set<String> recentFingerprints = const {},
    String schema = EpubChapterTranslator.qualityCacheSchemaVersion,
  }) async {
    // A rebuilt history starts a new immutable chain. Old heads stay valid
    // until the small checkpoint is atomically replaced.
    final reset =
        timeline.length < _persistedTimelineLength ||
        !_persistedPaths.every(completedChapterPaths.contains);
    final start = reset ? 0 : _persistedTimelineLength;
    final previous = reset ? null : _timelineHead;
    final paths = completedChapterPaths
        .where((value) => reset || !_persistedPaths.contains(value))
        .toList();
    String? chunk;
    String? hash;
    if (timeline.length > start || paths.isNotEmpty) {
      chunk = jsonEncode({
        'previous': previous,
        'entries': [
          for (final entry in timeline.skip(start))
            {'path': entry.path, 'memory': entry.memory.toJson()},
        ],
        'paths': paths,
      });
      hash = sha256.convert(utf8.encode(chunk)).toString();
    }
    final head = hash ?? previous;
    await cacheStore.saveMemoryCheckpoint(
      JobResumeState(
        jobKey: key,
        inputFingerprint: jobKey,
        inputPath: '',
        outputPath: '',
        status: 'book-memory',
        completedFiles: completedChapterPaths.length,
        totalFiles: 0,
        completedBlocks: 0,
        totalBlocks: 0,
        cachedBlocks: 0,
        resumedBlocks: 0,
        currentChapter: jsonEncode({
          // Old binaries must reject the new envelope rather than accepting
          // its latest memory without the positional history it references.
          'schema': schema == EpubChapterTranslator.qualityCacheSchemaVersion
              ? historySchema
              : schema,
          'jobKey': jobKey,
          'chunkSize': chunkSize,
          'memory': memory.toJson(),
          if (initialMemory != null) 'initialMemory': initialMemory.toJson(),
          if (pendingChapters.isNotEmpty)
            'pendingChapters': [
              for (final chapter in pendingChapters) chapter.toCheckpointJson(),
            ],
          if (recentFingerprints.isNotEmpty)
            'recentFingerprints': recentFingerprints.toList(growable: false),
          'timelineFormat': 1,
          'timelineHead': head,
          'timelineLength': timeline.length,
          'glossaryEvictionPolicy': _BookMemory.glossaryEvictionPolicy,
        }),
        updatedAtIso8601: DateTime.now().toIso8601String(),
      ),
      chunkHash: hash,
      chunk: chunk,
    );
    // Failed writes must leave the watermark at the last committed state.
    _timelineHead = head;
    _persistedTimelineLength = timeline.length;
    _persistedPaths
      ..clear()
      ..addAll(completedChapterPaths);
  }
}
