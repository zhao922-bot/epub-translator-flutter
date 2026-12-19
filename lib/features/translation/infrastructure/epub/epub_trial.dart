part of 'epub_chapter_translator.dart';

/// One-based, inclusive block numbers, as shown in the range picker.
class TrialRange {
  const TrialRange({
    required this.chapterPath,
    required this.first,
    required this.last,
  });

  final String chapterPath;
  final int first;
  final int last;
  int get count => last - first + 1;

  static List<TrialRange> firstThree(List<InspectedChapter> chapters) {
    final ranges = <TrialRange>[];
    var remaining = 3;
    for (final chapter in chapters) {
      if (!chapter.includeInTranslation || chapter.blocks.isEmpty) continue;
      final count = min(remaining, chapter.blocks.length);
      ranges.add(TrialRange(chapterPath: chapter.path, first: 1, last: count));
      remaining -= count;
      if (remaining == 0) break;
    }
    return ranges;
  }
}

typedef TrialPair = ({
  String chapter,
  int number,
  String source,
  String translation,
  bool degraded,
  bool unreviewed,
});

typedef TrialResult = ({
  List<TrialPair> pairs,
  int cached,
  Map<String, Object> apiUsage,
  bool cacheWriteFailed,
});

/// Run just the body pipeline. This invocation has no output path, job state,
/// memory writes, title translation or whole-book generation requests.
extension EpubTrialTranslation on EpubChapterTranslator {
  Future<TrialResult> translateTrial({
    required String inputPath,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    required CancelToken cancelToken,
    TranslationStyleProfile? confirmedStyleProfile,
    TrialRange? range,
    void Function(int completed, int total)? onProgress,
  }) async {
    final run = TranslationRunContext(
      concurrency: config.maxConcurrent,
      cancelToken: cancelToken,
    );
    run.throwIfCancelled();
    final ranges = range == null ? TrialRange.firstThree(chapters) : [range];
    if (ranges.isEmpty) throw ArgumentError('No selected blocks.');
    for (final selection in ranges) {
      final chapter = chapters
          .where((c) => c.path == selection.chapterPath)
          .singleOrNull;
      if (chapter == null ||
          selection.first < 1 ||
          selection.first > selection.last ||
          selection.last > chapter.blocks.length) {
        throw RangeError('Invalid trial range.');
      }
    }
    if (config.styleProfileEnabled && confirmedStyleProfile == null) {
      throw StateError(
        AppStrings(config.uiLanguage).logConfirmStyleBeforeTranslate,
      );
    }
    if (config.apiBaseUrl.trim().isEmpty ||
        config.apiKey.trim().isEmpty ||
        config.model.trim().isEmpty) {
      throw const FormatException(
        'API base URL, API key, and model are required.',
      );
    }
    final owner = _invocation(run).._rateLimitConfig = config;
    final total = ranges.fold<int>(
      0,
      (sum, selection) => sum + selection.count,
    );
    onProgress?.call(0, total);
    TranslationBookBudget? budget;
    Dio? dio;
    try {
      final paths = ranges.map((r) => r.chapterPath).toSet();
      final cache = await _EpubCacheContext.open(
        owner: owner,
        inputPath: inputPath,
        config: config,
        confirmedStyleProfile: config.styleProfileEnabled
            ? confirmedStyleProfile
            : null,
        // Include an unchecked custom chapter only in this invocation.
        chapters: [
          for (final c in chapters)
            paths.contains(c.path) && !c.includeInTranslation
                ? c.copyWith(includeInTranslation: true)
                : c,
        ],
        trialPaths: paths,
      );
      // Slice only after the full source order was restored and verified.
      // Also limit neighboring request snippets to the trial itself.
      final samples = <InspectedChapter>[
        for (var i = 0; i < ranges.length; i++)
          cache.chapters[i].copyWith(
            blocks: cache.chapters[i].blocks.sublist(
              ranges[i].first - 1,
              ranges[i].last,
            ),
          ),
      ];
      run.throwIfCancelled();
      budget = await owner._openBookBudget(config, chapters);
      dio = _apiClient.buildDio(config);
      _apiClient.useBookBudget(
        dio,
        budget,
        syncCancellation: run.syncCancellation,
      );
      final result = await owner._translateSamples(
        dio: dio,
        config: config,
        cache: cache,
        samples: samples,
        ranges: ranges,
        onProgress: (completed) => onProgress?.call(completed, total),
      );
      run.throwIfCancelled();
      budget.throwIfAccountingFailed();
      return (
        pairs: result.pairs,
        cached: result.cached,
        cacheWriteFailed: result.cacheWriteFailed,
        apiUsage: _apiClient.metricsFor(dio).toJson(),
      );
    } catch (_) {
      run.throwIfCancelled();
      rethrow;
    } finally {
      run.dispose();
      try {
        dio?.close(force: true);
      } finally {
        await budget?.close();
      }
    }
  }

  Future<({List<TrialPair> pairs, int cached, bool cacheWriteFailed})>
  _translateSamples({
    required Dio dio,
    required TranslationConfig config,
    required _EpubCacheContext cache,
    required List<InspectedChapter> samples,
    required List<TrialRange> ranges,
    required void Function(int) onProgress,
  }) async {
    final restored = await cache.scan(chapters: samples);
    final pairs = <TrialPair>[];
    var cached = restored.cachedBlocks;
    var completed = cached;
    var cacheWriteFailed = false;
    if (cached > 0) onProgress(completed);
    for (var i = 0; i < samples.length; i++) {
      final chapter = samples[i];
      final translations = <String, String>{
        ...?restored.translationsByChapter[chapter.path],
      };
      final pending = chapter.blocks
          .where((b) => !translations.containsKey(b.id))
          .toList();
      final incremental = cache.incrementalFor(cache.chapters[i]);
      await const TranslationWorkQueue().map<TranslationBlockBatch, void>(
        cache.plan(chapter, pending),
        concurrency: config.maxConcurrent,
        throwIfCancelled: _run.throwIfCancelled,
        process: (batch, _) async {
          final byId = {for (final block in batch.blocks) block.id: block};
          final written = <String, String>{};
          Future<void> remember(String id, String html) async {
            if (written[id] == html ||
                _isDegradedBlock(chapterPath: chapter.path, blockId: id) ||
                _run.isUnreviewed(chapter.path, id)) {
              return;
            }
            final error = await TranslationProgressPersistence.putError(
              _cacheStore,
              cache.keyFor(chapter, byId[id]!),
              html,
            );
            if (error == null) {
              written[id] = html;
            } else {
              cacheWriteFailed = true;
            }
          }

          final translated = await _strategy.translateBlockBatch(
            dio: dio,
            config: config,
            batch: batch,
            chapterPath: chapter.path,
            cancelToken: _run.cancelToken,
            onValidated: remember,
            readReusable: incremental == null
                ? null
                : (blocks, request) async {
                    final hits = await incremental.read(blocks, request);
                    cached += hits.length;
                    return hits;
                  },
            rememberReusable: incremental?.remember,
          );
          for (var j = 0; j < batch.blocks.length; j++) {
            final id = batch.blocks[j].id;
            translations[id] = translated[j];
            await remember(id, translated[j]);
          }
          _run.throwIfCancelled();
          completed += batch.blocks.length;
          onProgress(completed);
        },
      );
      // The preview always follows spine and block order, even when requests
      // finish out of order. Block IDs can repeat across chapters.
      for (var j = 0; j < chapter.blocks.length; j++) {
        final block = chapter.blocks[j];
        pairs.add((
          chapter: chapter.title.isEmpty ? chapter.path : chapter.title,
          number: ranges[i].first + j,
          source: block.sourceText,
          translation: _ResponseHtml.parse(translations[block.id]!).plainText,
          degraded: _isDegradedBlock(
            chapterPath: chapter.path,
            blockId: block.id,
          ),
          unreviewed: _run.isUnreviewed(chapter.path, block.id),
        ));
      }
    }
    return (pairs: pairs, cached: cached, cacheWriteFailed: cacheWriteFailed);
  }
}
