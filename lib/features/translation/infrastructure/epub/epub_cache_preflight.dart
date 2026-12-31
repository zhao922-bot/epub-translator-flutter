part of 'epub_chapter_translator.dart';

/// Estimates reusable body blocks for the current selection without running a
/// translation. New provider-generated memory or adaptive request sizes can
/// change the incremental matches when the actual translation starts.
Future<int> countReusableBlocks({
  required TranslationCacheStore cacheStore,
  required String inputPath,
  required List<InspectedChapter> chapters,
  required TranslationConfig config,
  TranslationStyleProfile? confirmedStyleProfile,
}) async {
  final selected = chapters.where((c) => c.includeInTranslation).toList();
  if (selected.isEmpty) return 0;
  final request = _CachePreflight(
    inputPath,
    selected,
    config,
    confirmedStyleProfile,
  );
  // Custom stores can provide an in-memory view, with no filesystem backing.
  if (cacheStore.runtimeType != TranslationCacheStore) {
    return request.count(cacheStore);
  }
  return request.inWorker(await cacheStore.cacheRootPath());
}

class _CachePreflight {
  const _CachePreflight(this.inputPath, this.chapters, this.config, this.style);
  final String inputPath;
  final List<InspectedChapter> chapters;
  final TranslationConfig config;
  final TranslationStyleProfile? style;

  // Capture only immutable input data, never the live store or its pending I/O.
  Future<int> inWorker(String root) => Isolate.run(
    () => count(TranslationCacheStore(cacheRoot: Directory(root))),
  );

  Future<int> count(TranslationCacheStore store) async {
    final owner = EpubChapterTranslator(cacheStore: store);
    final cache = await _EpubCacheContext.open(
      owner: owner,
      inputPath: inputPath,
      chapters: chapters,
      config: config,
      confirmedStyleProfile: style,
    );
    // Verify source identity above even on first use. Both exact matches
    // and incremental proofs require an actual block on disk. Custom stores
    // may keep their data in memory, and live restoration always verifies.
    if (store.runtimeType == TranslationCacheStore &&
        await store.isBlockCacheEmpty()) {
      return 0;
    }
    var hits = 0;
    // Retain one chapter of HTML at most. No job checkpoint or temporary
    // restoration spool is needed just to count hits.
    for (final chapter in cache.chapters) {
      final result = await cache.scan(chapters: [chapter]);
      hits += result.cachedBlocks;
      if (result.cachedBlocks == chapter.blocks.length) continue;
      final incremental = cache.incrementalFor(chapter);
      if (incremental == null) continue;
      final pending = [
        for (final block in chapter.blocks)
          if (result.translationFor(chapter.path, block.id) == null) block,
      ];
      for (final batch in cache.plan(chapter, pending)) {
        final parts = _BodyBatchParts();
        for (final block in batch.blocks) {
          parts.add(block, config, chapter.path);
        }
        if (parts.htmlBlocks.isEmpty) continue;
        final strategy = owner._strategy;
        final body = strategy._batchSubset(batch, parts.htmlBlocks);
        for (final group in strategy._tokenSavingBody.planGroups(
          config,
          body,
          parts.plainText,
        )) {
          final reused = await incremental.read(group.blocks, group.data);
          if (reused.isEmpty) continue;
          hits += reused.length;
          owner._bodyBudget(config).observe(group.size, null, truncated: false);
        }
      }
    }
    return hits;
  }
}

/// Cache identity and positional memory are shared by the live translator,
/// trial and read-only preflight. The live timeline grows as chapters finish.
class _EpubCacheContext {
  _EpubCacheContext({
    required this.owner,
    required this.config,
    required this.chapters,
    required this.fingerprint,
    required this.style,
    required this.timeline,
    required this.hasCheckpoint,
    this.trial = false,
    required this.initialMemory,
    required this.liveMemory,
    required String inputPath,
    required List<InspectedChapter> selection,
  }) : selectionId = sha256
           .convert(
             utf8.encode(
               jsonEncode([for (final chapter in selection) chapter.path]),
             ),
           )
           .toString(),
       bookScope = _EpubIncrementalCache.bookScopeFor(
         config: config,
         inputPath: inputPath,
         chapters: selection,
       ) {
    for (int i = 0; i < selection.length; i++) {
      positions.putIfAbsent(selection[i].path, () => i);
    }
  }

  final EpubChapterTranslator owner;
  final TranslationConfig config;
  final List<InspectedChapter> chapters;
  final String fingerprint;
  final TranslationStyleProfile? style;
  final List<({String path, _BookMemory memory})> timeline;
  final bool hasCheckpoint;
  final bool trial;
  final _BookMemory? Function() initialMemory;
  final _BookMemory? Function() liveMemory;
  final String selectionId;
  final String? bookScope;
  final positions = <String, int>{};
  final _cursor = MemorySnapshotCursor();
  final _snapshots = Expando<Map<String, Object?>>();
  final _contextIds = Expando<String>();

  bool get hasInitialMemory => hasCheckpoint || initialMemory() != null;

  static Future<_EpubCacheContext> open({
    required EpubChapterTranslator owner,
    required String inputPath,
    required List<InspectedChapter> chapters,
    required TranslationConfig config,
    TranslationStyleProfile? confirmedStyleProfile,
    Set<String>? trialPaths,
  }) async {
    final selection = chapters.where((c) => c.includeInTranslation).toList();
    final restored = await ChapterSourceRestorer.restore(
      chapters: trialPaths == null
          ? selection
          : [
              for (final chapter in selection)
                if (trialPaths.contains(chapter.path)) chapter,
            ],
      isCancelled: () {
        owner._run.syncCancellation();
        return owner._run.cancelToken.isCancelled;
      },
    );
    final prepared = prepare(restored, config);
    final style = config.styleProfileEnabled ? confirmedStyleProfile : null;
    final fingerprint = await owner._inputFingerprint(
      inputPath,
      config: config,
      selection: selection,
      style: style,
      readOnly: true,
      expectedSourceFingerprint: sourceIdentityForChapters(selection)?.sha256,
      cancelToken: owner._run.cancelToken,
    );
    owner._run.cacheSourceIdentity = fingerprint;
    // Ordinary primary keys do not depend on rolling memory. Avoid loading a
    // whole book's history and building source hints for a simple count.
    final needsMemory = config.tokenSavingMode || trialPaths != null;
    final checkpoint = needsMemory
        ? await _BookMemoryCheckpoint(
            owner._cacheStore,
            owner._jobKey(
              inputFingerprint: fingerprint,
              config: config,
              chapters: selection,
              confirmedStyleProfile: style,
            ),
            config.chunkSize,
          ).load()
        : null;
    if (needsMemory || config.semanticQualityCheck) {
      indexSources(owner, prepared, config);
    }
    // A partial trial cannot reconstruct a whole-book initial memory key.
    final seed =
        config.tokenSavingMode &&
            checkpoint == null &&
            restored.length == selection.length
        ? await cachedSeed(owner, config, restored, style)
        : null;
    final live = checkpoint?.memory ?? seed ?? styleMemory(style);
    return _EpubCacheContext(
      owner: owner,
      config: config,
      inputPath: inputPath,
      chapters: prepared,
      selection: selection,
      fingerprint: fingerprint,
      style: style,
      timeline: checkpoint?.timeline ?? const [],
      hasCheckpoint: checkpoint != null,
      trial: trialPaths != null,
      initialMemory: () => checkpoint?.initialMemory ?? seed,
      liveMemory: () => live,
    );
  }

  static List<InspectedChapter> prepare(
    List<InspectedChapter> chapters,
    TranslationConfig config,
  ) => [
    for (final chapter in chapters)
      if (chapter.includeInTranslation)
        EpubChapterTranslator._prepareChapterForTarget(
          chapter,
          targetLanguage: config.targetLanguage,
        ),
  ];

  static void indexSources(
    EpubChapterTranslator owner,
    List<InspectedChapter> chapters,
    TranslationConfig config,
  ) {
    final run = owner._run;
    run.sourceHints = BookSourceIndex.build(
      chapters,
      trackMemorySignals: config.tokenSavingMode,
    );
    if (!config.semanticQualityCheck) return;
    for (final chapter in chapters) {
      final seen = <String>{};
      for (var index = 0; index < chapter.blocks.length; index++) {
        final block = chapter.blocks[index];
        run.semanticEvidence.add(
          block.sourceText,
          before: index > 0 ? chapter.blocks[index - 1].sourceText : '',
          after: index + 1 < chapter.blocks.length
              ? chapter.blocks[index + 1].sourceText
              : '',
        );
        // Audit a bounded sample of distinct substantial paragraphs even
        // without a deterministic risk flag. Repeated boilerplate is free.
        if (seen.length < 4096 &&
            block.sourceText.length >= 120 &&
            seen.add(block.sourceText) &&
            seen.length % 8 == 0) {
          run.semanticAuditSamples.add(
            EpubRepacker.degradedKeyForBlock(
              chapterPath: chapter.path,
              blockId: block.id,
            ),
          );
        }
      }
    }
  }

  static _BookMemory? styleMemory(TranslationStyleProfile? style) =>
      style == null
      ? null
      : _BookMemory.empty.copyWith(
          styleProfile: style,
          styleProfileConfirmed: true,
        );

  static Future<_BookMemory?> cachedSeed(
    EpubChapterTranslator owner,
    TranslationConfig config,
    List<InspectedChapter> chapters,
    TranslationStyleProfile? style,
  ) async {
    if (!config.tokenSavingMode) return null;
    final cached = await owner._memory.readCachedInitialBookMemory(
      config: config,
      chapters: chapters,
      includeStyleProfile: style == null,
    );
    owner._run.throwIfCancelled();
    if (cached == null) return null;
    return (style == null
            ? cached
            : cached.copyWith(styleProfile: style, styleProfileConfirmed: true))
        .withLockedGlossary(config.lockedGlossary);
  }

  Map<String, Object?> _serialize(_BookMemory memory) =>
      _snapshots[memory] ??= memory.toJson();

  /// Select the latest snapshot strictly before this chapter. A restored
  /// rolling memory may already include later chapters, so never use it as
  /// the first chapter's fallback when the timeline is populated.
  Map<String, Object?>? snapshotFor(InspectedChapter chapter) =>
      EpubChapterTranslator.selectMemorySnapshotForTest(
        timeline: timeline,
        positionByPath: positions,
        chapterPath: chapter.path,
        cursor: _cursor,
        serialize: (memory) => config.tokenSavingMode
            ? _serialize(memory as _BookMemory)
            : (memory as _BookMemory).toJson(),
        fallback: () {
          final initial = initialMemory();
          if (config.tokenSavingMode && initial != null) {
            return _serialize(initial);
          }
          return EpubChapterTranslator.memorySnapshotFallbackForTest(
            hasRestoredMemory: hasCheckpoint,
            timelineIsEmpty: timeline.isEmpty,
            liveMemory: liveMemory()?.toJson(),
          );
        },
      );

  String contextFor(InspectedChapter chapter) {
    if (!config.tokenSavingMode) return selectionId;
    // An unseeded trial cannot predict the initial memory of a full run.
    if (trial && !hasInitialMemory) {
      return '$selectionId:trial-without-memory-v1';
    }
    final snapshot = snapshotFor(chapter);
    if (snapshot == null) return '$selectionId:unavailable';
    return _contextIds[snapshot] ??=
        '$selectionId:${sha256.convert(utf8.encode(jsonEncode(snapshot)))}';
  }

  String keyFor(InspectedChapter chapter, ExtractedBlock block) =>
      owner._blockCacheKey(
        config,
        block,
        chapterPath: chapter.path,
        inputFingerprint: fingerprint,
        contextIdentity: contextFor(chapter),
        confirmedStyleProfile: style,
      );

  Future<CacheRestorationResult> scan({
    required List<InspectedChapter> chapters,
    CacheRestorationSpool? spool,
    CacheRestorationProgressCallback? onProgress,
    bool persistMigrations = false,
  }) =>
      CacheRestorationScanner(
        readTranslation: owner._cacheStore.getBlockTranslation,
        filePrefetch: owner._cacheStore.runtimeType == TranslationCacheStore,
        configuredApiKey: config.apiKey,
      ).scan(
        chapters: chapters,
        persistChapter: spool?.save,
        cacheKeyFor: keyFor,
        throwIfCancelled: owner._run.throwIfCancelled,
        onProgress: onProgress,
        acceptCached: (chapter, block, html) async {
          if (TranslationResponseGuard.isNonTranslationReply(
            sourceText: block.sourceText,
            translatedText: _ResponseHtml.parse(html).plainText,
          )) {
            return false;
          }
          return !config.semanticQualityCheck ||
              await owner._semanticReviewer.restore(
                config,
                chapter.path,
                block,
                html,
                persistMigrations: persistMigrations,
              );
        },
      );

  List<TranslationBlockBatch> plan(
    InspectedChapter chapter,
    List<ExtractedBlock> pendingBlocks,
  ) => owner._batchPlanner.plan(
    pendingBlocks: pendingBlocks,
    chunkSize: config.tokenSavingMode
        ? owner._bodyBudget(config).plannedChunkSize
        : config.chunkSize,
    chapterBlocks: chapter.blocks,
    chapterTitle: chapter.title,
    estimateBlockBudget: config.tokenSavingMode
        ? owner._strategy._estimateTokenSavingBlockBudget
        : null,
    bookMemory: snapshotFor(chapter),
  );

  _EpubIncrementalCache? incrementalFor(
    InspectedChapter chapter, {
    String Function(ExtractedBlock)? cacheKeyFor,
  }) {
    final scope = bookScope;
    if (scope == null ||
        FootnoteBatchPlanner.isStandaloneFootnoteChapter(chapter)) {
      return null;
    }
    return _EpubIncrementalCache(
      artifacts: owner._artifactCache,
      apiClient: owner._apiClient,
      config: config,
      bookScope: scope,
      chapter: chapter,
      cacheKeyFor: cacheKeyFor ?? (block) => keyFor(chapter, block),
      throwIfCancelled: owner._run.throwIfCancelled,
    );
  }
}
