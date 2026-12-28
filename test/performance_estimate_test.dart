import 'dart:math';

import 'package:epub_translator_flutter/features/translation/application/dashboard_estimate_memoizer.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_run_estimate.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_batch_planner.dart';
import 'package:epub_translator_flutter/shared/text/unicode_prefix.dart';
import 'package:flutter_test/flutter_test.dart';

import 'translation_batch_planner_test.dart' show CountingBlocks, block;

InspectedChapter _chapter(String path, List<ExtractedBlock> blocks) =>
    InspectedChapter(
      path: path,
      title: 'Story',
      category: ChapterCategory.content,
      body: '',
      originalHtml: '<html/>',
      blocks: blocks,
      includeInTranslation: true,
      recommendedForTranslation: true,
    );

Object _totals(TranslationRunEstimate e) => (
  e.selectedChapters,
  e.totalBlocks,
  e.estimatedInputTokens,
  e.estimatedSourceChars,
  e.estimatedApiBatches,
);

void main() {
  test(
    'changing the selection never reads the paragraphs of prepared chapters again',
    () {
      final blocks = CountingBlocks(
        List.generate(300, (i) => block('p$i', 'Text $i. 中日한글。')),
      );
      final source = [
        _chapter('a.xhtml', blocks),
        _chapter('b.xhtml', [block('b')]),
      ];
      final memo = DashboardEstimateMemoizer();
      TranslationRunEstimate estimate(
        List<InspectedChapter> chapters, {
        int size = 3000,
      }) => memo.build(
        sourceChapters: chapters,
        stateChapters: source,
        config: TranslationConfig.defaults().copyWith(chunkSize: size),
        job: null,
        elapsed: null,
      )!;
      final all = estimate(source);
      expect(blocks.reads, greaterThan(0));
      blocks.reads = 0;
      final fewer = estimate([
        source.first,
        source.last.copyWith(includeInTranslation: false),
      ]);
      expect(fewer.totalBlocks, 300);
      expect(
        _totals(
          estimate([
            source.first.copyWith(includeInTranslation: true),
            source.last,
          ]),
        ),
        _totals(all),
      );
      expect(
        blocks.reads,
        lessThanOrEqualTo(2),
        reason: 'Only the release guard may inspect the first paragraph.',
      );
      final changed = [
        source.first.copyWith(
          title: 'new title',
          blocks: [block('a', 'Completely changed')],
        ),
        source.last,
      ];
      expect(
        _totals(estimate(changed)),
        _totals(TranslationRunEstimate.staticPart(changed, chunkSize: 3000)),
      );
      expect(
        _totals(estimate(source, size: 120)),
        _totals(TranslationRunEstimate.staticPart(source, chunkSize: 120)),
      );
      memo.reset();
      expect(memo.staticCache, isNull);
      blocks.reads = 0;
      estimate(source);
      expect(blocks.reads, greaterThan(0));
    },
  );

  test(
    'worker summaries seed excluded chapters and invalidate on size changes',
    () {
      final blocks = CountingBlocks(
        List.generate(50, (i) => block('b$i', 'Chapter $i')),
      );
      final source = [
        _chapter('a.xhtml', blocks),
        _chapter('b.xhtml', [block('other')]),
      ];
      final prepared = [
        for (final chapter in source) ChapterEstimate.measure(chapter, 3000),
      ];
      final memo = DashboardEstimateMemoizer();
      TranslationRunEstimate estimate(int size, bool include) => memo.build(
        sourceChapters: [
          source.first.copyWith(includeInTranslation: include),
          source.last,
        ],
        stateChapters: const [],
        config: TranslationConfig.defaults().copyWith(chunkSize: size),
        job: null,
        elapsed: null,
        initialEstimates: include ? const [] : prepared,
      )!;
      blocks.reads = 0;
      expect(estimate(3000, false).totalBlocks, 1);
      expect(estimate(3000, true).totalBlocks, 51);
      expect(blocks.reads, lessThanOrEqualTo(1));
      final resized = estimate(500, true);
      expect(blocks.reads, greaterThan(1));
      expect(
        _totals(resized),
        _totals(TranslationRunEstimate.staticPart(source, chunkSize: 500)),
      );
    },
  );

  test(
    'removing the chapter between notes merges only contiguous footnote runs',
    () {
      final a = _chapter(
        'notes-1.xhtml',
        List.generate(5, (i) => block('a$i')),
      );
      final b = _chapter('middle.xhtml', [block('m')]);
      final c = _chapter(
        'notes-2.xhtml',
        List.generate(6, (i) => block('c$i')),
      );
      final memo = DashboardEstimateMemoizer();
      TranslationRunEstimate estimate(bool middle) => memo.build(
        sourceChapters: [
          a,
          b.copyWith(includeInTranslation: middle),
          c,
        ],
        stateChapters: const [],
        config: TranslationConfig.defaults(),
        job: null,
        elapsed: null,
      )!;
      expect(estimate(true).estimatedApiBatches, 3);
      expect(estimate(false).estimatedApiBatches, 1);
      expect(estimate(true).estimatedApiBatches, 3);
    },
  );

  test(
    'UTF-16 token weights and context whitespace match the original rules',
    () {
      final cjk = RegExp(
        r'[\u2e00-\u2fff\u3000-\u30ff\u3100-\u312f\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af\uf900-\ufaff\uff00-\uffef]',
      );
      const planner = TranslationBatchPlanner(contextTextLimit: 33);
      final whitespace = RegExp(r'\s+');
      void compare(String text) {
        final n = cjk.allMatches(text).length;
        final tokens = max(1, (n / 1.75 + (text.length - n) / 4).ceil());
        expect(TranslationRunEstimate.estimateInputTokens(text), tokens);
        final normalized = text.replaceAll(whitespace, ' ').trim();
        expect(
          planner.trimContextText(text),
          normalized.length <= 33
              ? normalized
              : '${unicodeSafePrefix(normalized, 30)}...',
        );
      }

      for (final v in [
        '',
        '  a b  ',
        'a  b',
        'ä ö',
        '带有 空格的中文',
        '\u00a0\u3000中\t日\r\n韓',
        '\ufeffHello',
        '${'a' * 29}🫧${'b' * 8}',
      ]) {
        compare(v);
      }
      for (var start = 0; start < 65536; start += 32) {
        final s = String.fromCharCodes(List.generate(32, (i) => start + i));
        compare(s * 2);
      }
    },
  );
}
