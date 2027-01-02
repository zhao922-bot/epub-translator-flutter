import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_chapter_translator.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_repacker.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'repository_fixtures.dart';

void main() {
  test(
    'mixed chapter batch keeps HTML blocks and groups protected slots',
    () async {
      final MixedProtocolAdapter adapter = MixedProtocolAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final List<String>
      translated = await EpubChapterTranslator().translateBlockBatchForTest(
        dio: dio,
        config: TranslationConfig.defaults().copyWith(
          apiKey: 'sk-test',
          targetLanguage: 'Chinese',
          maxRetries: 1,
        ),
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'protected-a',
            tagName: 'p',
            sourceHtml: '<p>First <a href="#n1"><span>[1]</span></a> tail.</p>',
            sourceText: 'First [1] tail.',
          ),
          ExtractedBlock(
            id: 'ordinary',
            tagName: 'p',
            sourceHtml: '<p>Ordinary text.</p>',
            sourceText: 'Ordinary text.',
          ),
          ExtractedBlock(
            id: 'chapter-nav',
            tagName: 'p',
            sourceHtml: '<p><a href="#appendix-a">A</a></p>',
            sourceText: 'A',
          ),
          ExtractedBlock(
            id: 'protected-b',
            tagName: 'p',
            sourceHtml:
                '<p>Second <a href="chapter.xhtml#footnote_ref_2" role="doc-backlink"><span class="footnote_num">*</span></a></p>',
            sourceText: 'Second *',
          ),
        ],
      );

      expect(adapter.payloads, hasLength(2));
      final List<Map<String, dynamic>> htmlBlocks =
          (adapter.payloads.first['blocks'] as List<dynamic>)
              .cast<Map<String, dynamic>>();
      final List<Map<String, dynamic>> slotBlocks =
          (adapter.payloads.last['blocks'] as List<dynamic>)
              .cast<Map<String, dynamic>>();
      expect(
        htmlBlocks.map((Map<String, dynamic> block) => block.keys.toSet()),
        everyElement(<String>{'id', 'html'}),
      );
      expect(
        htmlBlocks.map((Map<String, dynamic> block) => block['id']),
        <String>['ordinary', 'chapter-nav'],
      );
      expect(
        slotBlocks.map((Map<String, dynamic> block) => block['id']),
        <String>['protected-a', 'protected-b'],
      );
      expect(
        slotBlocks.map((Map<String, dynamic> block) => block.keys.toSet()),
        everyElement(<String>{'id', 'slots'}),
      );
      expect(jsonEncode(slotBlocks), isNot(contains('href')));
      expect(translated[0], contains('href="#n1"'));
      expect(translated[1], '<p>普通译文</p>');
      expect(translated[2], contains('href="#appendix-a"'));
      expect(translated[2], contains('普通译文'));
      expect(translated[3], contains('role="doc-backlink"'));
      expect(translated[0], contains('&lt;script&gt;'));
      expect(translated[0], isNot(contains('<script>')));
    },
  );

  test(
    'splits malformed protected slot batches and preserves every result',
    () async {
      final ProtectedSlotSplitAdapter adapter = ProtectedSlotSplitAdapter();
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
                id: 'protected-a',
                tagName: 'p',
                sourceHtml:
                    '<p>First <a href="#n1"><span>[1]</span></a> tail.</p>',
                sourceText: 'First [1] tail.',
              ),
              ExtractedBlock(
                id: 'protected-b',
                tagName: 'p',
                sourceHtml:
                    '<p>Second <a href="#n2"><span>[2]</span></a> ending.</p>',
                sourceText: 'Second [2] ending.',
              ),
            ],
          );

      expect(adapter.requestIds, <List<String>>[
        <String>['protected-a', 'protected-b'],
        <String>['protected-a'],
        <String>['protected-b'],
      ]);
      expect(translated[0], contains('href="#n1"'));
      expect(translated[0], contains('第一段译文'));
      expect(translated[1], contains('href="#n2"'));
      expect(translated[1], contains('第二段译文'));
    },
  );

  test(
    'falls back to individual plain-text slots for one malformed protected block',
    () async {
      final ProtectedSlotPlainFallbackAdapter adapter =
          ProtectedSlotPlainFallbackAdapter();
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
                id: 'protected-a',
                tagName: 'p',
                sourceHtml:
                    '<p>First <a href="#n1"><span>[1]</span></a> tail.</p>',
                sourceText: 'First [1] tail.',
              ),
            ],
          );

      expect(adapter.strictRequestCount, 1);
      expect(adapter.plainInputs, <String>['First', 'tail.']);
      expect(
        adapter.plainSystemPrompts,
        everyElement(contains('Return only the translated text')),
      );
      expect(translated.single, contains('第一段译文'));
      expect(translated.single, contains('结尾译文'));
      expect(translated.single, contains('href="#n1"'));
      expect(translated.single, contains('[1]'));
    },
  );

  test(
    'preserves a work title when a malformed protected batch falls back to slots',
    () async {
      final ProtectedSlotPlainFallbackAdapter adapter =
          ProtectedSlotPlainFallbackAdapter(
            plainResponses: const <String>[
              '《五百年跃迁》的作者',
              'The 500-Year Delta: What Happens After What Comes Next',
              '描述了一场深刻转型。',
              '其他作家也赞同。',
            ],
          );
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final List<String>
      translated = await EpubChapterTranslator().translateBlockBatchForTest(
        dio: dio,
        config: TranslationConfig.defaults().copyWith(
          apiKey: 'sk-test',
          targetLanguage: 'Chinese',
          maxRetries: 1,
        ),
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'p-2',
            tagName: 'p',
            sourceHtml:
                '<p id="p-2">Authors of <i>The 500-Year Delta: What Happens After What Comes Next</i> describe a profound transition.<a id="footnote_ref_37" href="part0023_split_006.html#ch06-en37" role="doc-noteref"><sup>37</sup></a> Other writers agree.<a id="footnote_ref_38" href="part0023_split_006.html#ch06-en38" role="doc-noteref"><sup>38</sup></a></p>',
            sourceText:
                'Authors of The 500-Year Delta: What Happens After What Comes Next describe a profound transition. 37 Other writers agree. 38',
          ),
        ],
      );

      expect(adapter.strictRequestCount, 1);
      expect(adapter.plainInputs, <String>[
        'Authors of',
        'The 500-Year Delta: What Happens After What Comes Next',
        'describe a profound transition.',
        'Other writers agree.',
      ]);
      expect(translated.single, contains('The 500-Year Delta'));
      expect(
        translated.single,
        contains(
          'id="footnote_ref_37" href="part0023_split_006.html#ch06-en37"',
        ),
      );
      expect(
        translated.single,
        contains(
          'id="footnote_ref_38" href="part0023_split_006.html#ch06-en38"',
        ),
      );
    },
  );

  test(
    'degrades a residual-quality block instead of aborting the whole run',
    () async {
      final ResidualDegradeAdapter adapter = ResidualDegradeAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;
      final EpubChapterTranslator translator = EpubChapterTranslator();
      final List<String> translated = await translator
          .translateBlockBatchForTest(
            dio: dio,
            config: TranslationConfig.defaults().copyWith(
              apiKey: 'sk-test',
              targetLanguage: 'Chinese',
              maxRetries: 2,
            ),
            blocks: const <ExtractedBlock>[
              ExtractedBlock(
                id: 'degraded-target',
                tagName: 'p',
                sourceHtml:
                    '<p>The Sovereign Individual remains to be translated.</p>',
                sourceText:
                    'The Sovereign Individual remains to be translated.',
              ),
              ExtractedBlock(
                id: 'good-a',
                tagName: 'p',
                sourceHtml: '<p>Normal paragraph.</p>',
                sourceText: 'Normal paragraph.',
              ),
            ],
          );

      expect(translated, hasLength(2));
      expect(translated[0], contains('untranslated'));
      expect(
        translator.getDegradedBlockIdsForTest(),
        contains(
          EpubChapterTranslator.degradedKeyForTest(blockId: 'degraded-target'),
        ),
      );
      expect(
        translator.getDegradedBlockIdsForTest().contains(
          EpubChapterTranslator.degradedKeyForTest(blockId: 'good-a'),
        ),
        isFalse,
      );
    },
  );

  test(
    'degrades a protected-slot block instead of aborting when residuals persist',
    () async {
      final ProtectedSlotAlwaysResidualAdapter adapter =
          ProtectedSlotAlwaysResidualAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;
      final EpubChapterTranslator translator = EpubChapterTranslator();
      final List<String>
      translated = await translator.translateBlockBatchForTest(
        dio: dio,
        config: TranslationConfig.defaults().copyWith(
          apiKey: 'sk-test',
          targetLanguage: 'Chinese',
          maxRetries: 2,
        ),
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'protected-slot-degrade',
            tagName: 'p',
            sourceHtml:
                '<p>The church had a unique position to preserve peace and '
                'establish rules for an order that transcended fragmented '
                'local sovereignty.<a href="#n1"><span>[1]</span></a> '
                'This was a task that no secular power could have '
                'undertaken on its own.</p>',
            sourceText:
                'The church had a unique position to preserve peace and '
                'establish rules for an order that transcended fragmented '
                'local sovereignty. [1] This was a task that no secular power '
                'could have undertaken on its own.',
          ),
        ],
      );

      expect(translated, hasLength(1));
      expect(
        translator.getDegradedBlockIdsForTest(),
        contains(
          EpubChapterTranslator.degradedKeyForTest(
            blockId: 'protected-slot-degrade',
          ),
        ),
      );
      expect(adapter.strictRequestCount, greaterThan(0));
      expect(adapter.plainRequestCount, greaterThan(0));
    },
  );

  test('degraded block marks are scoped to their chapter when repacking', () {
    InspectedChapter fixtureChapter(String path) {
      return InspectedChapter(
        path: path,
        title: 'Title $path',
        body: 'Source text.',
        originalHtml: '<html><body><p>Source text.</p></body></html>',
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'p-1',
            tagName: 'p',
            sourceHtml: '<p>Source text.</p>',
            sourceText: 'Source text.',
            translatedHtml: '<p>源文本。</p>',
          ),
        ],
        category: ChapterCategory.content,
        recommendedForTranslation: true,
        includeInTranslation: true,
      );
    }

    final EpubRepacker repacker = EpubRepacker();
    final Set<String> degraded = <String>{
      EpubRepacker.degradedKeyForBlock(
        chapterPath: 'OPS/Text/ch-a.xhtml',
        blockId: 'p-1',
      ),
    };

    // Only the chapter that actually degraded gets the marker: the other
    // chapter's identical block id must not leak into it.
    expect(
      repacker.renderTranslatedChapter(
        chapter: fixtureChapter('OPS/Text/ch-a.xhtml'),
        bilingual: false,
        degradedBlockIds: degraded,
      ),
      contains('<!-- UNTRANSLATED -->'),
    );
    expect(
      repacker.renderTranslatedChapter(
        chapter: fixtureChapter('OPS/Text/ch-b.xhtml'),
        bilingual: false,
        degradedBlockIds: degraded,
      ),
      isNot(contains('<!-- UNTRANSLATED -->')),
    );

    // And when both chapters degrade the same block id, both are marked
    // independently instead of collapsing into one entry.
    final Set<String> bothDegraded = <String>{
      EpubRepacker.degradedKeyForBlock(
        chapterPath: 'OPS/Text/ch-a.xhtml',
        blockId: 'p-1',
      ),
      EpubRepacker.degradedKeyForBlock(
        chapterPath: 'OPS/Text/ch-b.xhtml',
        blockId: 'p-1',
      ),
    };
    expect(bothDegraded, hasLength(2));
    expect(
      repacker.renderTranslatedChapter(
        chapter: fixtureChapter('OPS/Text/ch-b.xhtml'),
        bilingual: false,
        degradedBlockIds: bothDegraded,
      ),
      contains('<!-- UNTRANSLATED -->'),
    );
  });

  test(
    'retries a complete individual-slot round after rebuilt HTML fails quality',
    () async {
      final ProtectedSlotQualityRetryAdapter adapter =
          ProtectedSlotQualityRetryAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final List<String>
      translated = await EpubChapterTranslator().translateBlockBatchForTest(
        dio: dio,
        config: TranslationConfig.defaults().copyWith(
          apiKey: 'sk-test',
          targetLanguage: 'Chinese',
          maxRetries: 2,
        ),
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'protected-retry',
            tagName: 'p',
            sourceHtml:
                '<p id="body">Read this sentence right now.<a id="ref-1" href="#note-1"><sup>1</sup></a>Translate this tail too.</p>',
            sourceText:
                'Read this sentence right now. 1 Translate this tail too.',
          ),
        ],
      );

      // A8: the strict response has a deterministic schema error. Individual
      // quality-round retries below are still exercised, without JSON rebills.
      expect(adapter.strictRequestCount, 1);
      expect(adapter.plainInputs, hasLength(4));
      expect(adapter.plainInputs[0], 'Read this sentence right now.');
      expect(adapter.plainInputs[1], 'Translate this tail too.');
      // The retried whole round carries the previous failure reason into
      // the prompt, so the model gets a concrete instruction instead of a
      // blind re-send of the same rejected prompt.
      expect(
        adapter.plainInputs[2],
        startsWith('Read this sentence right now.\n\n[RETRY]'),
      );
      expect(
        adapter.plainInputs[3],
        startsWith('Translate this tail too.\n\n[RETRY]'),
      );
      expect(adapter.plainInputs[2], contains('Possible untranslated'));
      expect(adapter.plainInputs[3], contains('Possible untranslated'));
      expect(translated.single, contains('第一段已经翻译。'));
      expect(translated.single, contains('第二段已经翻译。'));
      expect(translated.single, contains('id="body"'));
      expect(translated.single, contains('id="ref-1" href="#note-1"'));
    },
  );

  test('a transient slot failure does not re-bill earlier slots', () async {
    final ProtectedSlotFlakySecondSlotAdapter adapter =
        ProtectedSlotFlakySecondSlotAdapter();
    final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
      ..httpClientAdapter = adapter;

    final List<String>
    translated = await EpubChapterTranslator().translateBlockBatchForTest(
      dio: dio,
      config: TranslationConfig.defaults().copyWith(
        apiKey: 'sk-test',
        targetLanguage: 'Chinese',
        maxRetries: 2,
      ),
      blocks: const <ExtractedBlock>[
        ExtractedBlock(
          id: 'protected-flaky-slot',
          tagName: 'p',
          sourceHtml:
              '<p id="body">Read this sentence right now.<a id="ref-1" href="#note-1"><sup>1</sup></a>Translate this tail too.</p>',
          sourceText:
              'Read this sentence right now. 1 Translate this tail too.',
        ),
      ],
    );

    // Slot 1 translated cleanly on the first try and must not be
    // re-requested (and re-billed) when slot 2 hits a transient 429.
    expect(adapter.plainRequestCounts['Read this sentence right now.'], 1);
    expect(adapter.plainRequestCounts['Translate this tail too.'], 2);
    expect(translated.single, contains('第一段已经翻译。'));
    expect(translated.single, contains('第二段已经翻译。'));
  });

  test(
    'a non-JSON strict batch reply skips the bisect and falls back per block',
    () async {
      final ProtectedSlotNonJsonBatchAdapter adapter =
          ProtectedSlotNonJsonBatchAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final List<String>
      translated = await EpubChapterTranslator().translateBlockBatchForTest(
        dio: dio,
        config: TranslationConfig.defaults().copyWith(
          apiKey: 'sk-test',
          targetLanguage: 'Chinese',
          maxRetries: 2,
        ),
        blocks: <ExtractedBlock>[
          for (int i = 0; i < 3; i += 1)
            ExtractedBlock(
              id: 'protected-batch-$i',
              tagName: 'p',
              sourceHtml:
                  '<p>Body text $i.<a href="#n$i"><span>[$i]</span></a>Tail $i.</p>',
              sourceText: 'Body text $i. [$i] Tail $i.',
            ),
        ],
      );

      // A deterministic parse failure must not trigger half-batch bisect
      // retries: every strict request is the full batch or a single block.
      expect(adapter.strictBlockCounts, isNotEmpty);
      expect(
        adapter.strictBlockCounts,
        everyElement(anyOf(equals(3), equals(1))),
      );
      expect(translated, hasLength(3));
      for (final String html in translated) {
        expect(html, contains('已经翻译'));
      }
    },
  );

  test(
    'extractMessageContent reports a non-object API response as a parse failure',
    () {
      // A proxy/gateway may answer with a JSON array or a plain string
      // instead of the chat-completions object. That must surface as a
      // deterministic TranslationParseException (never retried as a
      // transient error), not a TypeError from an unchecked cast.
      expect(
        () => const TranslationApiClient().extractMessageContent(<dynamic>[
          'not',
          'a',
          'map',
        ]),
        throwsA(isA<TranslationParseException>()),
      );
      expect(
        () => const TranslationApiClient().extractMessageContent(
          'plain text, not JSON',
        ),
        throwsA(isA<TranslationParseException>()),
      );
      expect(
        const TranslationApiClient().extractMessageContent(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'message': <String, dynamic>{'content': '  你好  '},
            },
          ],
        }),
        '你好',
      );
    },
  );

  test('does not retry HTTP 413 during individual-slot fallback', () async {
    final ProtectedSlotPayloadTooLargeAdapter adapter =
        ProtectedSlotPayloadTooLargeAdapter();
    final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
      ..httpClientAdapter = adapter;

    await expectLater(
      EpubChapterTranslator().translateBlockBatchForTest(
        dio: dio,
        config: TranslationConfig.defaults().copyWith(
          apiKey: 'sk-test',
          targetLanguage: 'Chinese',
          maxRetries: 3,
        ),
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'protected-413',
            tagName: 'p',
            sourceHtml:
                '<p>Translate this sentence.<a href="#note-1"><sup>1</sup></a></p>',
            sourceText: 'Translate this sentence. 1',
          ),
        ],
      ),
      completion(<String>[
        '<p>Translate this sentence.<a href="#note-1"><sup>1</sup></a></p>',
      ]),
    );

    // A8: strict schema failure immediately enters the individual fallback.
    expect(adapter.strictRequestCount, 1);
    expect(adapter.plainRequestCount, 1);
  });

  test('rejects unsafe individual-slot fallback output', () async {
    final ProtectedSlotPlainFallbackAdapter adapter =
        ProtectedSlotPlainFallbackAdapter(
          plainResponses: const <String>['```text\n不安全译文\n```'],
        );
    final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
      ..httpClientAdapter = adapter;

    // The unsafe wrapper is rejected: the block keeps its source
    // HTML and is reported as degraded instead of aborting the
    // whole book.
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
              id: 'protected-a',
              tagName: 'p',
              sourceHtml: '<p>First <a href="#n1"><span>[1]</span></a></p>',
              sourceText: 'First [1]',
            ),
          ],
        );
    expect(translated, <String>[
      '<p>First <a href="#n1"><span>[1]</span></a></p>',
    ]);
  });

  for (final MapEntry<String, String> wrapper in <String, String>{
    'JSON scalar': '"第一段译文"',
    'Markdown emphasis': '**第一段译文**',
    'Markdown inline code': '`第一段译文`',
    'Markdown strikethrough': '~~第一段译文~~',
    'Markdown link': '[第一段译文](https://example.com)',
    'Markdown list': '- 第一段译文',
    'Chinese explanation label': '以下是译文：第一段译文',
    'Chinese courtesy explanation': '好的，以下是译文：第一段译文',
    'English explanation label':
        'Here is the translation: first translated sentence.',
    'English courtesy explanation':
        'Sure, here is the translation: first translated sentence.',
    'HTML comment': '<!-- explanation -->第一段译文',
  }.entries) {
    test('rejects ${wrapper.key} in individual-slot fallback output', () async {
      final ProtectedSlotPlainFallbackAdapter adapter =
          ProtectedSlotPlainFallbackAdapter(
            plainResponses: <String>[wrapper.value],
          );
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      // The unsafe wrapper is rejected: the block keeps its source
      // HTML and is reported as degraded instead of aborting the
      // whole book.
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
                id: 'protected-a',
                tagName: 'p',
                sourceHtml: '<p>First <a href="#n1"><span>[1]</span></a></p>',
                sourceText: 'First [1]',
              ),
            ],
          );
      expect(translated, <String>[
        '<p>First <a href="#n1"><span>[1]</span></a></p>',
      ]);
    });
  }

  test(
    'allows legitimate bracketed prose in individual-slot fallback',
    () async {
      final ProtectedSlotPlainFallbackAdapter adapter =
          ProtectedSlotPlainFallbackAdapter(
            plainResponses: const <String>['[第一段译文]'],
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
                id: 'protected-a',
                tagName: 'p',
                sourceHtml: '<p>First <a href="#n1"><span>[1]</span></a></p>',
                sourceText: 'First [1]',
              ),
            ],
          );

      expect(translated.single, contains('[第一段译文]'));
      expect(translated.single, contains('href="#n1"'));
    },
  );

  test(
    'rejects duplicate protected slot request ids before fallback',
    () async {
      final ProtectedSlotSplitAdapter adapter = ProtectedSlotSplitAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      await expectLater(
        EpubChapterTranslator().translateBlockBatchForTest(
          dio: dio,
          config: TranslationConfig.defaults().copyWith(
            apiKey: 'sk-test',
            targetLanguage: 'Chinese',
            maxRetries: 1,
          ),
          blocks: const <ExtractedBlock>[
            ExtractedBlock(
              id: 'protected-a',
              tagName: 'p',
              sourceHtml:
                  '<p>First <a href="#n1"><span>[1]</span></a> tail.</p>',
              sourceText: 'First [1] tail.',
            ),
            ExtractedBlock(
              id: 'protected-a',
              tagName: 'p',
              sourceHtml:
                  '<p>Second <a href="#n2"><span>[2]</span></a> ending.</p>',
              sourceText: 'Second [2] ending.',
            ),
          ],
        ),
        throwsA(isA<FormatException>()),
      );
      expect(adapter.requestIds, isEmpty);
    },
  );
}
