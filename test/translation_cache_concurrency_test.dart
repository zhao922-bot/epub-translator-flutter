import 'dart:io';
import 'dart:math';

import 'package:epub_translator_flutter/features/translation/domain/translation_pause.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_artifact_cache.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_progress_persistence.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/repositories/epub_translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/translation_cache_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'real_book_fix_regression_test.dart' show Fixture;

class _SlowStore extends TranslationCacheStore {
  _SlowStore([this.disk]) : super(cacheRoot: disk);
  final Directory? disk;
  int pending = 0;
  int peak = 0;
  final attempts = <String, int>{};

  @override
  Future<void> putBlockTranslation(
    String cacheKey,
    String translatedHtml,
  ) async {
    if (disk != null && !translatedHtml.startsWith('<p>')) {
      return super.putBlockTranslation(cacheKey, translatedHtml);
    }
    attempts[cacheKey] = (attempts[cacheKey] ?? 0) + 1;
    final fail = attempts.length == 1 && attempts[cacheKey] == 1;
    peak = max(peak, ++pending);
    try {
      await Future<void>.delayed(Duration.zero);
      if (fail) throw const FileSystemException('First write failed');
      if (disk != null) {
        await super.putBlockTranslation(cacheKey, translatedHtml);
      }
    } finally {
      pending--;
    }
  }
}

void main() {
  test(
    'paid writes share a limit across batches and drain even when paused',
    () async {
      final store = _SlowStore();
      final pause = TranslationPause()..pause();
      addTearDown(pause.resume);
      final results = await pause
          .run(
            () => Future.wait([
              for (int i = 0; i < 40; i++)
                TranslationProgressPersistence.putError(
                  store,
                  'key$i',
                  '<p>正文</p>',
                ),
            ]),
          )
          .timeout(const Duration(seconds: 2));
      expect(store.peak, inInclusiveRange(2, 8));
      expect(store.pending, 0);
      expect(store.attempts, hasLength(40));
      expect(results.whereType<FileSystemException>(), hasLength(1));
      expect(results.where((r) => r == null), hasLength(39));
    },
  );

  test('metadata and translated text obey the same disk limit', () async {
    final store = _SlowStore();
    final metadata = TranslationArtifactCache(store);
    await Future.wait<void>([
      for (int i = 0; i < 20; i++) ...[
        TranslationProgressPersistence.putError(
          store,
          'block$i',
          '<p>$i</p>',
        ).then((_) {}),
        metadata.write('metadata$i', {'index': i}),
      ],
    ]);
    expect(store.attempts, hasLength(40));
    expect(store.peak, inInclusiveRange(2, 8));
    expect(store.pending, 0);
  });

  test(
    'one ordinary response saves four at a time, retries failed storage and resumes from disk',
    () async {
      final f = Fixture();
      await f.init(blocks: 12, chunkSize: 12000);
      addTearDown(f.dispose);
      final store = _SlowStore(Directory('${f.dir.path}/limited'));
      addTearDown(store.waitForMaintenanceForTest);
      final repo = EpubTranslationRepository(cacheStore: store);
      final config = f.config.copyWith(
        maxConcurrent: 1,
        semanticQualityCheck: false,
        tokenSavingMode: false,
        styleProfileEnabled: false,
        useStreamingApi: false,
      );
      final inspected = await repo.startJob(
        inputPath: f.book.path,
        outputDirectory: f.dir.path,
        config: config,
      );
      final selected = inspected.chapters
          .where((c) => c.includeInTranslation)
          .toList();
      expect(selected.single.blocks, hasLength(12));
      expect(inspected.chapterEstimates.first.chunkSize, 12000);
      Future<int> translate() async {
        final result = await repo.translateChapters(
          inputPath: f.book.path,
          outputDirectory: f.dir.path,
          config: config,
          chapters: selected,
        );
        return result.job.cachedBlocks;
      }

      expect(await translate(), 0);
      expect(store.peak, 4);
      expect(store.pending, 0);
      expect(store.attempts, hasLength(12));
      expect(store.attempts.values.where((n) => n == 2), hasLength(1));
      expect(store.attempts.values.where((n) => n == 1), hasLength(11));
      f.requests.clear();
      expect(await translate(), 12);
      expect(
        f.requests.where(
          (r) => ((r['messages'] as List).first as Map)['content']
              .toString()
              .startsWith('You translate EPUB HTML'),
        ),
        isEmpty,
      );
    },
  );
}
