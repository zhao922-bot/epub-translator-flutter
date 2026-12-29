import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_chapter_translator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ExtractedBlock block = ExtractedBlock(
    id: 'b1',
    tagName: 'p',
    sourceHtml: '<p>Hello world</p>',
    sourceText: 'Hello world',
  );

  String keyFor(TranslationConfig config) =>
      EpubChapterTranslator.blockCacheKeyForTest(
        config: config,
        block: block,
        chapterPath: 'OEBPS/ch1.xhtml',
      );

  group('block cache key', () {
    test(
      'matches stored keys from before prefix reuse, with and without a style',
      () {
        const block = ExtractedBlock(
          id: 'td-14',
          tagName: 'td',
          sourceHtml: '<td t:type="footnote"><code>茶✨</code>|世界</td>',
          sourceText: '茶✨|世界',
        );
        final config = TranslationConfig.defaults().copyWith(
          apiBaseUrl: 'https://example.org/v1/chat/completions/',
          model: ' custom-model ',
          lockedGlossary: ' An => 安\n' * 120,
          targetLanguage: ' zh-CN ',
          semanticQualityCheck: true,
          maxOutputTokens: 3200,
          tokenSavingMode: true,
          styleProfileEnabled: true,
          autoApplyVerifiedCorrections: true,
          semanticReviewScope: SemanticReviewScope.all,
          chunkSize: 3100,
          residualQualityCheck: true,
        );

        String key(TranslationStyleProfile? style) =>
            EpubChapterTranslator.blockCacheKeyForTest(
              config: config,
              block: block,
              chapterPath: '章节1.xhtml',
              inputFingerprint: 'book:1',
              confirmedStyleProfile: style,
            );
        expect(
          key(null),
          '1ff6367e88d650f3eb9d51100919028757efa0de4cb0a08cc4fdb59d10ab01f2',
        );
        expect(
          key(const TranslationStyleProfile(primaryGenre: '历史', tone: '简约')),
          'a1d7e9e97866b48645916f6ce4d2491b7c73747d7411e94dff6dc72fcfb2f747',
        );
      },
    );
    test('chunkSize participates in the key', () {
      final String small = keyFor(
        TranslationConfig.defaults().copyWith(chunkSize: 3000),
      );
      final String large = keyFor(
        TranslationConfig.defaults().copyWith(chunkSize: 6000),
      );
      expect(
        small,
        isNot(large),
        reason:
            'batch context changes with chunkSize, so cached translations must not be reused across sizes',
      );
    });

    test('identical configs produce identical keys', () {
      expect(
        keyFor(TranslationConfig.defaults().copyWith(chunkSize: 3000)),
        keyFor(TranslationConfig.defaults().copyWith(chunkSize: 3000)),
      );
    });

    test('other settings still participate in the key', () {
      final String a = keyFor(
        TranslationConfig.defaults().copyWith(model: 'model-a'),
      );
      final String b = keyFor(
        TranslationConfig.defaults().copyWith(model: 'model-b'),
      );
      expect(a, isNot(b));
    });

    test('identical source HTML at different positions gets different keys', () {
      // Block ids are positional within a chapter ("p-3"), and neighbor
      // context feeds the prompt for each position. Two blocks with the
      // same source HTML at different positions must not share a cache
      // entry, or the second would reuse a translation shaped by the wrong
      // context.
      const ExtractedBlock first = ExtractedBlock(
        id: 'p-1',
        tagName: 'p',
        sourceHtml: '<p>Hello world</p>',
        sourceText: 'Hello world',
      );
      const ExtractedBlock second = ExtractedBlock(
        id: 'p-2',
        tagName: 'p',
        sourceHtml: '<p>Hello world</p>',
        sourceText: 'Hello world',
      );
      final TranslationConfig config = TranslationConfig.defaults();
      final String firstKey = EpubChapterTranslator.blockCacheKeyForTest(
        config: config,
        block: first,
        chapterPath: 'OEBPS/ch1.xhtml',
      );
      final String secondKey = EpubChapterTranslator.blockCacheKeyForTest(
        config: config,
        block: second,
        chapterPath: 'OEBPS/ch1.xhtml',
      );
      expect(
        firstKey,
        isNot(secondKey),
        reason:
            'same source HTML at p-1 and p-2 must not collide in the block cache',
      );
    });
  });
}
