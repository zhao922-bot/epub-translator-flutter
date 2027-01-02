import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_chapter_translator.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/repositories/epub_translation_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'repository_fixtures.dart';

void main() {
  group('translation residual detection', () {
    test(
      'accepts a retained author signature through the batch path',
      () async {
        final SequencedHtmlBatchAdapter adapter = SequencedHtmlBatchAdapter(
          const <String>['<p class="sig">Peter Thiel</p>'],
        );
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;

        final List<String> translated = await EpubChapterTranslator()
            .translateBlockBatchForTest(
              dio: dio,
              config: TranslationConfig.defaults().copyWith(
                apiKey: 'sk-test',
                targetLanguage: 'Chinese',
                maxRetries: 1,
              ),
              blocks: const <ExtractedBlock>[
                ExtractedBlock(
                  id: 'p-11',
                  tagName: 'p',
                  sourceHtml: '<p class="sig">Peter Thiel</p>',
                  sourceText: 'Peter Thiel',
                  isAuthorSignature: true,
                ),
              ],
            );

        expect(adapter.fetchCount, 1);
        expect(translated, const <String>['<p class="sig">Peter Thiel</p>']);
      },
    );

    test('accepts a source-owned English work title in the real p-2 shape', () async {
      const String sourceHtml =
          '<p id="p-2">George Gilder, author of <i>The 500-Year Delta: What Happens After What Comes Next</i>, predicts a profound transition.<a id="ch06-en37-ref" href="part0023_split_006.html#ch06-en37"><sup>37</sup></a> Other writers reach a similar conclusion.<a id="ch06-en38-ref" href="part0023_split_006.html#ch06-en38"><sup>38</sup></a></p>';
      const String translatedHtml =
          '<p id="p-2">《五百年跃迁》的作者乔治·吉尔德在<i>The 500-Year Delta: What Happens After What Comes Next</i>中预言了一场深刻转型。<a id="ch06-en37-ref" href="part0023_split_006.html#ch06-en37"><sup>37</sup></a>其他作家也得出了相似结论。<a id="ch06-en38-ref" href="part0023_split_006.html#ch06-en38"><sup>38</sup></a></p>';
      final SequencedHtmlBatchAdapter adapter = SequencedHtmlBatchAdapter(
        const <String>[translatedHtml],
      );
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final List<String>
      translated = await EpubChapterTranslator().translateBlockBatchForTest(
        dio: dio,
        config: TranslationConfig.defaults().copyWith(
          apiKey: 'sk-test',
          targetLanguage: 'Chinese',
          maxRetries: 2,
          retryDelaySeconds: 1,
        ),
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'p-2',
            tagName: 'p',
            sourceHtml: sourceHtml,
            sourceText:
                'George Gilder, author of The 500-Year Delta: What Happens After What Comes Next, predicts a profound transition. 37 Other writers reach a similar conclusion. 38',
          ),
        ],
      );

      expect(adapter.fetchCount, 1);
      expect(translated.single, contains('The 500-Year Delta'));
      expect(
        translated.single,
        contains('href="part0023_split_006.html#ch06-en37"'),
      );
      expect(translated.single, contains('id="ch06-en37-ref"'));
      expect(
        translated.single,
        contains('href="part0023_split_006.html#ch06-en38"'),
      );
      expect(translated.single, contains('id="ch06-en38-ref"'));
    });

    test(
      'retries a CJK-adjacent lowercase English leak before accepting Chinese',
      () async {
        final SequencedHtmlBatchAdapter adapter = SequencedHtmlBatchAdapter(
          const <String>[
            '<p>随着边界消失，entitlement概念随之瓦解。</p>',
            '<p>随着边界消失，权利概念也随之瓦解。</p>',
          ],
          translatedById: const <String, String>{
            'block-2': '<p>这一段首次翻译就通过了。</p>',
          },
        );
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;

        final List<String>
        translated = await EpubChapterTranslator().translateBlockBatchForTest(
          dio: dio,
          config: TranslationConfig.defaults().copyWith(
            apiKey: 'sk-test',
            targetLanguage: 'Chinese',
            maxRetries: 2,
            retryDelaySeconds: 1,
          ),
          blocks: const <ExtractedBlock>[
            ExtractedBlock(
              id: 'block-1',
              tagName: 'p',
              sourceHtml:
                  '<p>As borders disappear, the concept of entitlement falls apart.</p>',
              sourceText:
                  'As borders disappear, the concept of entitlement falls apart.',
            ),
            ExtractedBlock(
              id: 'block-2',
              tagName: 'p',
              sourceHtml:
                  '<p>This paragraph translates correctly on the first attempt.</p>',
              sourceText:
                  'This paragraph translates correctly on the first attempt.',
            ),
          ],
        );

        expect(adapter.fetchCount, 2);
        expect(translated, const <String>[
          '<p>随着边界消失，权利概念也随之瓦解。</p>',
          '<p>这一段首次翻译就通过了。</p>',
        ]);
        expect(translated.first, isNot(contains('entitlement')));
        final Map<String, dynamic> firstPayload =
            jsonDecode(adapter.userContents.first) as Map<String, dynamic>;
        expect(
          (firstPayload['blocks'] as List).map((dynamic block) => block['id']),
          <String>['block-1', 'block-2'],
        );
        expect(
          adapter.userContents.last,
          '<p>As borders disappear, the concept of entitlement falls apart.</p>',
        );
      },
    );

    test(
      'retries an empty single-block response before accepting valid HTML',
      () async {
        final EmptyThenValidHtmlAdapter adapter = EmptyThenValidHtmlAdapter();
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;

        final List<String> translated = await EpubChapterTranslator()
            .translateBlockBatchForTest(
              dio: dio,
              config: TranslationConfig.defaults().copyWith(
                apiKey: 'sk-test',
                targetLanguage: 'Chinese',
                maxRetries: 2,
                retryDelaySeconds: 0,
              ),
              blocks: const <ExtractedBlock>[
                ExtractedBlock(
                  id: 'empty-response-block',
                  tagName: 'p',
                  sourceHtml: '<p>This sentence needs translation.</p>',
                  sourceText: 'This sentence needs translation.',
                ),
              ],
            );

        // The batch is sent once; only the empty block is retried
        // individually (an empty item no longer re-bills the whole batch).
        expect(adapter.fetchCount, 3);
        expect(adapter.userContents, anyElement(contains('[RETRY]')));
        expect(translated, const <String>['<p>这句话已经翻译完成。</p>']);
      },
    );

    test(
      'reports the block id when empty single-block responses are exhausted',
      () async {
        final EmptyThenValidHtmlAdapter adapter = EmptyThenValidHtmlAdapter(
          alwaysEmpty: true,
        );
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;

        await expectLater(
          EpubChapterTranslator().translateBlockBatchForTest(
            dio: dio,
            config: TranslationConfig.defaults().copyWith(
              apiKey: 'sk-test',
              targetLanguage: 'Chinese',
              maxRetries: 2,
              retryDelaySeconds: 0,
            ),
            blocks: const <ExtractedBlock>[
              ExtractedBlock(
                id: 'empty-response-block',
                tagName: 'p',
                sourceHtml: '<p>This sentence needs translation.</p>',
                sourceText: 'This sentence needs translation.',
              ),
            ],
          ),
          throwsA(
            predicate<Object>(
              (Object error) =>
                  error.toString().contains('empty-response-block') &&
                  error.toString().contains('empty'),
            ),
          ),
        );
      },
    );

    test(
      'degrades a block after repeated receive timeouts instead of aborting',
      () async {
        final AlwaysReceiveTimeoutAdapter adapter =
            AlwaysReceiveTimeoutAdapter();
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;
        final EpubChapterTranslator translator = EpubChapterTranslator();

        final List<String> translated = await translator
            .translateBlockBatchForTest(
              dio: dio,
              config: TranslationConfig.defaults().copyWith(
                apiKey: 'sk-test',
                targetLanguage: 'Chinese',
                maxRetries: 4,
                retryDelaySeconds: 0,
              ),
              blocks: const <ExtractedBlock>[
                ExtractedBlock(
                  id: 'timeout-block',
                  tagName: 'p',
                  sourceHtml: '<p>This block timed out.</p>',
                  sourceText: 'This block timed out.',
                ),
              ],
            );

        expect(translated, const <String>['<p>This block timed out.</p>']);
        expect(
          translator.getDegradedBlockIdsForTest(),
          contains(
            EpubChapterTranslator.degradedKeyForTest(blockId: 'timeout-block'),
          ),
        );
        expect(adapter.fetchCount, 3);
      },
    );

    test(
      'degrades a batch after one connection-timeout retry instead of aborting',
      () async {
        final AlwaysConnectionTimeoutAdapter adapter =
            AlwaysConnectionTimeoutAdapter();
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;
        final EpubChapterTranslator translator = EpubChapterTranslator();

        final List<String> translated = await translator
            .translateBlockBatchForTest(
              dio: dio,
              config: TranslationConfig.defaults().copyWith(
                apiKey: 'sk-test',
                targetLanguage: 'Chinese',
                maxRetries: 4,
                retryDelaySeconds: 0,
              ),
              blocks: const <ExtractedBlock>[
                ExtractedBlock(
                  id: 'connection-timeout-block',
                  tagName: 'p',
                  sourceHtml: '<p>The endpoint was unreachable.</p>',
                  sourceText: 'The endpoint was unreachable.',
                ),
              ],
            );

        expect(translated, const <String>[
          '<p>The endpoint was unreachable.</p>',
        ]);
        expect(
          translator.getDegradedBlockIdsForTest(),
          contains(
            EpubChapterTranslator.degradedKeyForTest(
              blockId: 'connection-timeout-block',
            ),
          ),
        );
        expect(adapter.fetchCount, 2);
      },
    );

    test('test translation runs do not retain degraded block state', () async {
      final EpubChapterTranslator translator = EpubChapterTranslator();
      const ExtractedBlock first = ExtractedBlock(
        id: 'p-0',
        tagName: 'p',
        sourceHtml: '<p>First.</p>',
        sourceText: 'First.',
      );
      const ExtractedBlock second = ExtractedBlock(
        id: 'p-0',
        tagName: 'p',
        sourceHtml: '<p>Second.</p>',
        sourceText: 'Second.',
      );
      final AlwaysConnectionTimeoutAdapter timeoutAdapter =
          AlwaysConnectionTimeoutAdapter();
      final Dio timeoutDio = Dio(
        BaseOptions(baseUrl: 'https://api.example.test/v1'),
      )..httpClientAdapter = timeoutAdapter;
      final TranslationConfig config = TranslationConfig.defaults().copyWith(
        apiKey: 'sk-test',
        targetLanguage: 'Chinese',
        maxRetries: 0,
        retryDelaySeconds: 0,
      );

      await translator.translateBlockBatchForTest(
        dio: timeoutDio,
        config: config,
        blocks: const <ExtractedBlock>[first],
      );
      expect(translator.getDegradedBlockIdsForTest(), <String>{
        EpubChapterTranslator.degradedKeyForTest(blockId: 'p-0'),
      });

      final SequencedHtmlBatchAdapter successAdapter =
          SequencedHtmlBatchAdapter(<String>['<p>第二段。</p>']);
      final Dio successDio = Dio(
        BaseOptions(baseUrl: 'https://api.example.test/v1'),
      )..httpClientAdapter = successAdapter;
      await translator.translateBlockBatchForTest(
        dio: successDio,
        config: config,
        blocks: const <ExtractedBlock>[second],
      );

      expect(translator.getDegradedBlockIdsForTest(), isEmpty);
    });

    test(
      'degrades a protected-slot block after repeated receive timeouts',
      () async {
        final AlwaysReceiveTimeoutAdapter adapter =
            AlwaysReceiveTimeoutAdapter();
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;
        final EpubChapterTranslator translator = EpubChapterTranslator();

        final List<String>
        translated = await translator.translateBlockBatchForTest(
          dio: dio,
          config: TranslationConfig.defaults().copyWith(
            apiKey: 'sk-test',
            targetLanguage: 'Chinese',
            maxRetries: 4,
            retryDelaySeconds: 0,
          ),
          blocks: const <ExtractedBlock>[
            ExtractedBlock(
              id: 'timeout-protected-block',
              tagName: 'p',
              sourceHtml:
                  '<p>This block has a note.<a href="#n1"><span>[1]</span></a></p>',
              sourceText: 'This block has a note. [1]',
            ),
          ],
        );

        expect(translated, const <String>[
          '<p>This block has a note.<a href="#n1"><span>[1]</span></a></p>',
        ]);
        expect(
          translator.getDegradedBlockIdsForTest(),
          contains(
            EpubChapterTranslator.degradedKeyForTest(
              blockId: 'timeout-protected-block',
            ),
          ),
        );
        expect(adapter.fetchCount, 1);
      },
    );

    test(
      'degrades a protected-slot batch after one connection-timeout retry',
      () async {
        final AlwaysConnectionTimeoutAdapter adapter =
            AlwaysConnectionTimeoutAdapter();
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;
        final EpubChapterTranslator translator = EpubChapterTranslator();

        final List<String>
        translated = await translator.translateBlockBatchForTest(
          dio: dio,
          config: TranslationConfig.defaults().copyWith(
            apiKey: 'sk-test',
            targetLanguage: 'Chinese',
            maxRetries: 4,
            retryDelaySeconds: 0,
          ),
          blocks: const <ExtractedBlock>[
            ExtractedBlock(
              id: 'connection-timeout-protected-block',
              tagName: 'p',
              sourceHtml:
                  '<p>Endpoint unavailable.<a href="#n1"><span>[1]</span></a></p>',
              sourceText: 'Endpoint unavailable. [1]',
            ),
          ],
        );

        expect(translated, const <String>[
          '<p>Endpoint unavailable.<a href="#n1"><span>[1]</span></a></p>',
        ]);
        expect(
          translator.getDegradedBlockIdsForTest(),
          contains(
            EpubChapterTranslator.degradedKeyForTest(
              blockId: 'connection-timeout-protected-block',
            ),
          ),
        );
        expect(adapter.fetchCount, 2);
      },
    );

    test('retries Chinese-target batches that come back mostly untranslated', () async {
      final ResidualThenTranslatedBatchAdapter adapter =
          ResidualThenTranslatedBatchAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final List<String>
      translated = await EpubTranslationRepository().translateBlockBatchForTest(
        dio: dio,
        config: TranslationConfig.defaults().copyWith(
          apiKey: 'sk-test',
          targetLanguage: 'Chinese',
          maxRetries: 2,
          retryDelaySeconds: 1,
        ),
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'block-1',
            tagName: 'p',
            sourceHtml:
                '<p>This sentence should be translated into Chinese before it is accepted.</p>',
            sourceText:
                'This sentence should be translated into Chinese before it is accepted.',
          ),
          ExtractedBlock(
            id: 'block-2',
            tagName: 'p',
            sourceHtml:
                '<p>This paragraph translates correctly on the first attempt.</p>',
            sourceText:
                'This paragraph translates correctly on the first attempt.',
          ),
        ],
      );

      expect(adapter.fetchCount, 2);
      expect(translated, const <String>[
        '<p>这句话已经翻译完成。</p>',
        '<p>这一段首次翻译就通过了。</p>',
      ]);
      final Map<String, dynamic> firstPayload =
          jsonDecode(adapter.userContents.first) as Map<String, dynamic>;
      expect(
        (firstPayload['blocks'] as List).map((dynamic block) => block['id']),
        <String>['block-1', 'block-2'],
      );
      expect(
        adapter.userContents.last,
        '<p>This sentence should be translated into Chinese before it is accepted.</p>',
      );
    });

    test(
      'does not retry Chinese translations with normal proper nouns',
      () async {
        final ProperNounBatchAdapter adapter = ProperNounBatchAdapter();
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;

        final List<String> translated = await EpubTranslationRepository()
            .translateBlockBatchForTest(
              dio: dio,
              config: TranslationConfig.defaults().copyWith(
                apiKey: 'sk-test',
                targetLanguage: 'Chinese',
                maxRetries: 2,
                retryDelaySeconds: 1,
              ),
              blocks: const <ExtractedBlock>[
                ExtractedBlock(
                  id: 'block-1',
                  tagName: 'p',
                  sourceHtml:
                      '<p>Alice found a clue in the EPUB and API documents.</p>',
                  sourceText:
                      'Alice found a clue in the EPUB and API documents.',
                ),
              ],
            );

        expect(adapter.fetchCount, 1);
        expect(translated, <String>['<p>Alice 在 EPUB 和 API 文档中找到了线索。</p>']);
      },
    );
  });
}
