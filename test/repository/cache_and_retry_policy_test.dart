import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_chapter_translator.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/repositories/epub_translation_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'repository_fixtures.dart';

void main() {
  group('batch fallback policy', () {
    DioException dioException({int? statusCode}) {
      return DioException(
        requestOptions: RequestOptions(path: '/chat/completions'),
        response: statusCode == null
            ? null
            : Response<dynamic>(
                requestOptions: RequestOptions(path: '/chat/completions'),
                statusCode: statusCode,
              ),
      );
    }

    test(
      'does not expand auth or rate-limit failures into per-block calls',
      () {
        expect(
          EpubTranslationRepository.shouldFallbackBatchDioExceptionForTest(
            dioException(statusCode: 401),
          ),
          isFalse,
        );
        expect(
          EpubTranslationRepository.shouldFallbackBatchDioExceptionForTest(
            dioException(statusCode: 403),
          ),
          isFalse,
        );
        expect(
          EpubTranslationRepository.shouldFallbackBatchDioExceptionForTest(
            dioException(statusCode: 429),
          ),
          isFalse,
        );
      },
    );

    test('does not expand network failures into per-block calls', () {
      expect(
        EpubTranslationRepository.shouldFallbackBatchDioExceptionForTest(
          dioException(),
        ),
        isFalse,
      );
    });

    test('can fall back when the batch payload is too large', () {
      expect(
        EpubTranslationRepository.shouldFallbackBatchDioExceptionForTest(
          dioException(statusCode: 413),
        ),
        isTrue,
      );
    });
  });

  group('output suffix', () {
    test('replaces characters that are invalid in Windows filenames', () {
      expect(
        EpubTranslationRepository.sanitizeOutputSuffixForTest(' :bad/name? '),
        '_bad_name_',
      );
    });

    test('falls back when suffix is empty after sanitizing', () {
      expect(
        EpubTranslationRepository.sanitizeOutputSuffixForTest('   '),
        '_translated',
      );
    });
  });

  group('cache key correctness', () {
    const ExtractedBlock block = ExtractedBlock(
      id: 'block-1',
      tagName: 'p',
      sourceHtml: '<p>Hello Alice.</p>',
      sourceText: 'Hello Alice.',
    );

    test('block cache key changes when lockedGlossary changes', () {
      final TranslationConfig base = TranslationConfig.defaults().copyWith(
        apiBaseUrl: 'https://api.example.test',
        model: 'example-model',
        targetLanguage: 'Chinese',
        lockedGlossary: '',
      );
      final String withoutGlossary = EpubChapterTranslator.blockCacheKeyForTest(
        config: base,
        block: block,
        chapterPath: 'chapter-1.xhtml',
      );
      final String withGlossary = EpubChapterTranslator.blockCacheKeyForTest(
        config: base.copyWith(lockedGlossary: 'Alice => 艾丽丝'),
        block: block,
        chapterPath: 'chapter-1.xhtml',
      );

      expect(withoutGlossary, isNot(equals(withGlossary)));
      expect(withoutGlossary, hasLength(64));
      expect(withGlossary, hasLength(64));
    });

    test('ordinary block cache key includes the positional block id', () {
      final TranslationConfig config = TranslationConfig.defaults().copyWith(
        apiBaseUrl: 'https://api.example.test',
        model: 'example-model',
        targetLanguage: 'Chinese',
      );
      final String currentKey = EpubChapterTranslator.blockCacheKeyForTest(
        config: config,
        block: block,
        chapterPath: 'chapter-1.xhtml',
      );
      // Block ids are positional within a chapter ("p-3"), so the id pins
      // the key to the block's position: identical source HTML at two
      // positions must not share a cache entry (the neighbor context fed
      // into each prompt differs). Entries keyed without the id hash
      // differently and are simply never hit again.
      final String expectedKey = sha256
          .convert(
            utf8.encode(
              <Object>[
                'v17-structure-repair',
                EpubChapterTranslator.qualityCacheSchemaVersion,
                'https://api.example.test/v1',
                config.model.trim(),
                config.targetLanguage.trim(),
                config.lockedGlossary.trim(),
                // chunkSize joined the key afterwards: batch context changes
                // with it, so cached translations must not be reused across
                // sizes.
                config.chunkSize,
                config.residualQualityCheck,
                config.styleProfileEnabled,
                'none',
                'test-book',
                'chapter-1.xhtml',
                block.id,
                block.sourceHtml,
              ].join('|'),
            ),
          )
          .toString();

      expect(currentKey, expectedKey);
    });

    test('author signature block uses an isolated cache key', () {
      final TranslationConfig config = TranslationConfig.defaults().copyWith(
        apiBaseUrl: 'https://api.example.test',
        model: 'example-model',
        targetLanguage: 'Chinese',
      );
      final String ordinaryKey = EpubChapterTranslator.blockCacheKeyForTest(
        config: config,
        block: block,
        chapterPath: 'chapter-1.xhtml',
      );
      final String signatureKey = EpubChapterTranslator.blockCacheKeyForTest(
        config: config,
        block: block.copyWith(isAuthorSignature: true),
        chapterPath: 'chapter-1.xhtml',
      );

      expect(signatureKey, isNot(ordinaryKey));
    });

    test(
      'block cache key invalidates v9 through v11 footnote structure results',
      () {
        final TranslationConfig config = TranslationConfig.defaults().copyWith(
          apiBaseUrl: 'https://api.example.test',
          model: 'example-model',
          targetLanguage: 'Chinese',
        );
        final String currentKey = EpubChapterTranslator.blockCacheKeyForTest(
          config: config,
          block: block,
          chapterPath: 'chapter-1.xhtml',
        );
        final String v9Key = sha256
            .convert(
              utf8.encode(
                <Object>[
                  'v9-cjk-inline-typography',
                  'https://api.example.test/v1',
                  config.model.trim(),
                  config.targetLanguage.trim(),
                  config.lockedGlossary.trim(),
                  config.residualQualityCheck,
                  config.styleProfileEnabled,
                  'none',
                  'chapter-1.xhtml',
                  block.sourceHtml,
                ].join('|'),
              ),
            )
            .toString();
        final String v10Key = sha256
            .convert(
              utf8.encode(
                <Object>[
                  'v10-footnote-anchor-lock',
                  'https://api.example.test/v1',
                  config.model.trim(),
                  config.targetLanguage.trim(),
                  config.lockedGlossary.trim(),
                  config.residualQualityCheck,
                  config.styleProfileEnabled,
                  'none',
                  'chapter-1.xhtml',
                  block.sourceHtml,
                ].join('|'),
              ),
            )
            .toString();
        final String v11Key = sha256
            .convert(
              utf8.encode(
                <Object>[
                  'v11-conservative-footnote-anchor-lock',
                  'https://api.example.test/v1',
                  config.model.trim(),
                  config.targetLanguage.trim(),
                  config.lockedGlossary.trim(),
                  config.residualQualityCheck,
                  config.styleProfileEnabled,
                  'none',
                  'chapter-1.xhtml',
                  block.sourceHtml,
                ].join('|'),
              ),
            )
            .toString();

        expect(currentKey, isNot(equals(v9Key)));
        expect(currentKey, isNot(equals(v10Key)));
        expect(currentKey, isNot(equals(v11Key)));
      },
    );

    test('job key changes when lockedGlossary changes', () {
      final TranslationConfig base = TranslationConfig.defaults().copyWith(
        apiBaseUrl: 'https://api.example.test',
        model: 'example-model',
        targetLanguage: 'Chinese',
        lockedGlossary: '',
      );
      final List<InspectedChapter> chapters = <InspectedChapter>[
        fixtureChapter(
          path: 'chapter-1.xhtml',
          title: 'Chapter One',
          category: ChapterCategory.content,
          text: 'Hello Alice.',
        ),
      ];
      final String withoutGlossary = EpubChapterTranslator.jobKeyForTest(
        inputFingerprint: 'fingerprint-1',
        config: base,
        chapters: chapters,
      );
      final String withGlossary = EpubChapterTranslator.jobKeyForTest(
        inputFingerprint: 'fingerprint-1',
        config: base.copyWith(lockedGlossary: 'Alice => 艾丽丝'),
        chapters: chapters,
      );

      expect(withoutGlossary, isNot(equals(withGlossary)));
      expect(withoutGlossary, hasLength(64));
      expect(withGlossary, hasLength(64));
    });

    test('block cache key changes when confirmed style profile changes', () {
      final TranslationConfig config = TranslationConfig.defaults().copyWith(
        apiBaseUrl: 'https://api.example.test',
        model: 'example-model',
        targetLanguage: 'Chinese',
        styleProfileEnabled: true,
      );
      const TranslationStyleProfile business = TranslationStyleProfile(
        primaryGenre: 'business nonfiction',
        tone: 'analytical',
        confidence: TranslationStyleConfidence.high,
      );
      const TranslationStyleProfile literary = TranslationStyleProfile(
        primaryGenre: 'literary fiction',
        tone: 'lyrical',
        confidence: TranslationStyleConfidence.high,
      );

      final String businessKey = EpubChapterTranslator.blockCacheKeyForTest(
        config: config,
        block: block,
        chapterPath: 'chapter-1.xhtml',
        confirmedStyleProfile: business,
      );
      final String literaryKey = EpubChapterTranslator.blockCacheKeyForTest(
        config: config,
        block: block,
        chapterPath: 'chapter-1.xhtml',
        confirmedStyleProfile: literary,
      );

      expect(businessKey, isNot(equals(literaryKey)));
      expect(businessKey, hasLength(64));
      expect(literaryKey, hasLength(64));
    });

    test('job key changes when confirmed style profile changes', () {
      final TranslationConfig config = TranslationConfig.defaults().copyWith(
        apiBaseUrl: 'https://api.example.test',
        model: 'example-model',
        targetLanguage: 'Chinese',
        styleProfileEnabled: true,
      );
      final List<InspectedChapter> chapters = <InspectedChapter>[
        fixtureChapter(
          path: 'chapter-1.xhtml',
          title: 'Chapter One',
          category: ChapterCategory.content,
          text: 'Hello Alice.',
        ),
      ];
      const TranslationStyleProfile business = TranslationStyleProfile(
        primaryGenre: 'business nonfiction',
        confidence: TranslationStyleConfidence.high,
      );
      const TranslationStyleProfile literary = TranslationStyleProfile(
        primaryGenre: 'literary fiction',
        confidence: TranslationStyleConfidence.high,
      );

      final String businessKey = EpubChapterTranslator.jobKeyForTest(
        inputFingerprint: 'fingerprint-1',
        config: config,
        chapters: chapters,
        confirmedStyleProfile: business,
      );
      final String literaryKey = EpubChapterTranslator.jobKeyForTest(
        inputFingerprint: 'fingerprint-1',
        config: config,
        chapters: chapters,
        confirmedStyleProfile: literary,
      );

      expect(businessKey, isNot(equals(literaryKey)));
      expect(businessKey, hasLength(64));
      expect(literaryKey, hasLength(64));
    });
  });

  group('batch retry policy', () {
    test('retries a transient batch request before falling back', () async {
      final RetryOnceBatchAdapter adapter = RetryOnceBatchAdapter();
      final Dio dio = Dio(
        BaseOptions(
          baseUrl: 'https://api.example.test/v1',
          headers: <String, String>{
            'Authorization': 'Bearer sk-test',
            'Content-Type': 'application/json',
          },
        ),
      )..httpClientAdapter = adapter;

      final List<String> translated = await EpubTranslationRepository()
          .translateBlockBatchForTest(
            dio: dio,
            config: TranslationConfig.defaults().copyWith(
              apiBaseUrl: 'https://api.example.test',
              apiKey: 'sk-test',
              maxRetries: 2,
              retryDelaySeconds: 1,
            ),
            blocks: const <ExtractedBlock>[
              ExtractedBlock(
                id: 'block-1',
                tagName: 'p',
                sourceHtml: '<p>Source text.</p>',
                sourceText: 'Source text.',
              ),
            ],
          );

      expect(adapter.fetchCount, 2);
      expect(translated, <String>['<p>Translated text.</p>']);
    });

    test(
      'retries temporary throttling within the configured attempt limit',
      () async {
        final RateLimitThenSuccessBatchAdapter adapter =
            RateLimitThenSuccessBatchAdapter(rateLimitResponses: 2);
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;

        final List<String> translated = await EpubTranslationRepository()
            .translateBlockBatchForTest(
              dio: dio,
              config: TranslationConfig.defaults().copyWith(
                apiKey: 'sk-test',
                maxRetries: 3,
                retryDelaySeconds: 1,
              ),
              blocks: const <ExtractedBlock>[
                ExtractedBlock(
                  id: 'block-1',
                  tagName: 'p',
                  sourceHtml: '<p>Source text.</p>',
                  sourceText: 'Source text.',
                ),
              ],
            );

        expect(adapter.fetchCount, 3);
        expect(translated, <String>['<p>Translated after rate limit.</p>']);
      },
    );

    test('an unparseable single-block reply degrades the block instead of '
        'aborting the batch', () async {
      final GatewayHtmlAdapter adapter = GatewayHtmlAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      // Every request (batch and per-block) gets a non-JSON gateway error
      // page: TranslationParseException on every attempt. The block must
      // keep its source HTML (and be reported as degraded) instead of
      // throwing a StateError that aborts the whole book.
      final List<String> translated = await EpubTranslationRepository()
          .translateBlockBatchForTest(
            dio: dio,
            config: TranslationConfig.defaults().copyWith(
              apiBaseUrl: 'https://api.example.test',
              apiKey: 'sk-test',
              maxRetries: 2,
              retryDelaySeconds: 1,
            ),
            blocks: const <ExtractedBlock>[
              ExtractedBlock(
                id: 'block-1',
                tagName: 'p',
                sourceHtml: '<p>Source text.</p>',
                sourceText: 'Source text.',
              ),
            ],
          );

      expect(translated, <String>['<p>Source text.</p>']);
      // Batch attempt (parse fails) + single-block attempt (parse fails,
      // deterministic so no blind retries of the same prompt).
      expect(adapter.fetchCount, 2);
    });
  });
}
