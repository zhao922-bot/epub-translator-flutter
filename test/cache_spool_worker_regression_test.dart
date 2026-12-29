import 'package:flutter_test/flutter_test.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/cache_restoration_scanner.dart';

void main() {
  CacheRestorationResult emptyResult() => CacheRestorationResult(
    translationsByChapter: {},
    scannedBlocks: 0,
    cachedBlocks: 0,
    unreadableBlocks: 0,
    lastPendingChapterIndex: -1,
  );

  test(
    'small snapshots are isolated, bounded and released on consumption',
    () async {
      final spool = CacheRestorationSpool(memoryLimitBytes: 1024);
      addTearDown(spool.dispose);
      final source = {'p': '原文😀'};
      final saved = spool.save('a', source);
      source['p'] = 'edited';
      await saved;
      final cost = spool.retainedBytes;
      expect(cost, inInclusiveRange(1, 1024));
      final large = '中文🌁' * 1000;
      await spool.save('b', {'p': large});
      expect(spool.retainedBytes, cost);
      final result = emptyResult();
      await spool.loadChapter(result, 'a');
      expect(result.translationFor('a', 'p'), '原文😀');
      expect(spool.retainedBytes, 0);
      await spool.loadChapter(result, 'b');
      expect(result.translationFor('b', 'p'), large);
      await Future.wait([
        for (var i = 0; i < 16; i++) spool.save('c$i', source),
      ]);
      expect(spool.retainedBytes, inInclusiveRange(1, 1024));
      await Future.wait([
        for (var i = 0; i < 16; i++) spool.loadChapter(result, 'c$i'),
      ]);
      expect(result.translationsByChapter.length, 18);
      expect(spool.retainedBytes, 0);
    },
  );

  test(
    'queued save and load preserve order across both storage tiers',
    () async {
      final spool = CacheRestorationSpool(memoryLimitBytes: 1024);
      final result = emptyResult();
      final next = emptyResult();
      final large = '大' * 1000;
      await Future.wait([
        spool.save('a', {'p': 'original'}),
        spool.save('a', {'p': large}),
        spool.loadChapter(result, 'a'),
        spool.save('a', {'p': large}),
        spool.save('a', {'p': 'new'}),
        spool.loadChapter(next, 'a'),
      ]);
      expect(result.translationFor('a', 'p'), large);
      expect(next.translationFor('a', 'p'), 'new');
      expect(spool.retainedBytes, 0);
      final saved = spool.save('a', {'p': 'unused'});
      await spool.dispose();
      await saved;
      expect(spool.retainedBytes, 0);
    },
  );

  test(
    'parallel snapshots and queued replacements preserve each chapter',
    () async {
      final spool = CacheRestorationSpool(memoryLimitBytes: 0);
      try {
        await Future.wait([
          spool.save('a.xhtml', {'p-1': 'first😀'}),
          spool.save('b.xhtml', {'p-1': '另一个章节'}),
          spool.save('a.xhtml', {'p-1': 'last <T> &lt;'}),
        ]);
        final result = CacheRestorationResult(
          translationsByChapter: {},
          scannedBlocks: 2,
          cachedBlocks: 2,
          unreadableBlocks: 0,
          lastPendingChapterIndex: -1,
        );
        await Future.wait([
          spool.loadChapter(result, 'a.xhtml'),
          spool.loadChapter(result, 'b.xhtml'),
        ]);
        expect(result.translationsByChapter, {
          'a.xhtml': {'p-1': 'last <T> &lt;'},
          'b.xhtml': {'p-1': '另一个章节'},
        });
      } finally {
        await spool.dispose();
      }
    },
  );
}
