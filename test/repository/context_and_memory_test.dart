import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/repositories/epub_translation_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'repository_fixtures.dart';

void main() {
  group('context-aware batching', () {
    test('adds neighboring context without making it translatable', () async {
      final RecordingBatchAdapter adapter = RecordingBatchAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final List<String> translated = await EpubTranslationRepository()
          .translateBlockBatchForTest(
            dio: dio,
            config: TranslationConfig.defaults().copyWith(apiKey: 'sk-test'),
            blocks: const <ExtractedBlock>[
              ExtractedBlock(
                id: 'p-2',
                tagName: 'p',
                sourceHtml: '<p>She looked back.</p>',
                sourceText: 'She looked back.',
              ),
            ],
            chapterTitle: 'Chapter One',
            contextBefore: const <ExtractedBlock>[
              ExtractedBlock(
                id: 'p-1',
                tagName: 'p',
                sourceHtml: '<p>Alice opened the door.</p>',
                sourceText: 'Alice opened the door.',
              ),
            ],
            contextAfter: const <ExtractedBlock>[
              ExtractedBlock(
                id: 'p-3',
                tagName: 'p',
                sourceHtml: '<p>The hallway was empty.</p>',
                sourceText: 'The hallway was empty.',
              ),
            ],
          );

      final List<dynamic> messages =
          adapter.lastRequestBody!['messages'] as List<dynamic>;
      final Map<String, dynamic> payload =
          jsonDecode(
                (messages.last as Map<String, dynamic>)['content'] as String,
              )
              as Map<String, dynamic>;
      final Map<String, dynamic> context =
          payload['context'] as Map<String, dynamic>;

      expect(context['chapterTitle'], 'Chapter One');
      expect((context['before'] as List<dynamic>).single, <String, String>{
        'id': 'p-1',
        'text': 'Alice opened the door.',
      });
      expect((context['after'] as List<dynamic>).single, <String, String>{
        'id': 'p-3',
        'text': 'The hallway was empty.',
      });
      expect(payload['blocks'], hasLength(1));
      expect(translated, <String>['<p>Translated p-2</p>']);
    });

    test('builds context from neighboring chapter blocks', () {
      final List<Map<String, Object?>> plan =
          EpubTranslationRepository.batchPlanForTest(
            chapterTitle: 'Chapter One',
            chunkSize: 500,
            pendingBlocks: const <ExtractedBlock>[
              ExtractedBlock(
                id: 'p-2',
                tagName: 'p',
                sourceHtml: '<p>She looked back.</p>',
                sourceText: 'She looked back.',
              ),
            ],
            chapterBlocks: const <ExtractedBlock>[
              ExtractedBlock(
                id: 'p-1',
                tagName: 'p',
                sourceHtml: '<p>Alice opened the door.</p>',
                sourceText: 'Alice opened the door.',
              ),
              ExtractedBlock(
                id: 'p-2',
                tagName: 'p',
                sourceHtml: '<p>She looked back.</p>',
                sourceText: 'She looked back.',
              ),
              ExtractedBlock(
                id: 'p-3',
                tagName: 'p',
                sourceHtml: '<p>The hallway was empty.</p>',
                sourceText: 'The hallway was empty.',
              ),
            ],
          );

      expect(plan.single['ids'], <String>['p-2']);
      expect(plan.single['before'], <Map<String, String>>[
        <String, String>{'id': 'p-1', 'text': 'Alice opened the door.'},
      ]);
      expect(plan.single['after'], <Map<String, String>>[
        <String, String>{'id': 'p-3', 'text': 'The hallway was empty.'},
      ]);
    });

    test('includes rolling book memory in the read-only context', () async {
      final RecordingBatchAdapter adapter = RecordingBatchAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      await EpubTranslationRepository().translateBlockBatchForTest(
        dio: dio,
        config: TranslationConfig.defaults().copyWith(apiKey: 'sk-test'),
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'p-4',
            tagName: 'p',
            sourceHtml: '<p>Alice held the key.</p>',
            sourceText: 'Alice held the key.',
          ),
        ],
        chapterTitle: 'Chapter Two',
        bookMemory: const <String, Object?>{
          'bookSummary': 'A mystery about a locked hallway.',
          'styleGuide': <String>['Keep character names consistent.'],
          'glossary': <Object?>[
            <String, String>{'source': 'Alice', 'target': '艾丽丝'},
          ],
          'recentChapters': <Object?>[
            <String, String>{
              'title': 'Chapter One',
              'summary': 'Alice found a brass key.',
            },
          ],
        },
      );

      final List<dynamic> messages =
          adapter.lastRequestBody!['messages'] as List<dynamic>;
      final Map<String, dynamic> payload =
          jsonDecode(
                (messages.last as Map<String, dynamic>)['content'] as String,
              )
              as Map<String, dynamic>;
      final Map<String, dynamic> context =
          payload['context'] as Map<String, dynamic>;
      final Map<String, dynamic> bookMemory =
          context['bookMemory'] as Map<String, dynamic>;

      expect(bookMemory['bookSummary'], 'A mystery about a locked hallway.');
      expect(bookMemory['recentChapters'], hasLength(1));
      expect(payload['blocks'], hasLength(1));
    });
  });

  group('rolling book memory', () {
    test('builds initial memory from front matter and early content', () async {
      final RecordingMemoryAdapter adapter = RecordingMemoryAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final Map<String, Object?> memory = await EpubTranslationRepository()
          .generateInitialBookMemoryForTest(
            dio: dio,
            config: TranslationConfig.defaults().copyWith(apiKey: 'sk-test'),
            chapters: <InspectedChapter>[
              fixtureChapter(
                path: 'toc.xhtml',
                title: 'Table of Contents',
                category: ChapterCategory.frontMatter,
                text: 'Chapter One\nChapter Two',
              ),
              fixtureChapter(
                path: 'preface.xhtml',
                title: 'Preface',
                category: ChapterCategory.frontMatter,
                text: 'This is a quiet mystery.',
              ),
              fixtureChapter(
                path: 'chapter-1.xhtml',
                title: 'Chapter One',
                category: ChapterCategory.content,
                text: 'Alice opened the door.',
              ),
              fixtureChapter(
                path: 'skipped.xhtml',
                title: 'Skipped Chapter',
                category: ChapterCategory.content,
                text: 'This chapter was explicitly unchecked.',
                includeInTranslation: false,
              ),
            ],
          );

      expect(memory['bookSummary'], 'A mystery about a locked hallway.');
      expect(adapter.payloads.single['kind'], 'initialBookMemory');
      expect(
        (adapter.payloads.single['chapters'] as List<dynamic>).map(
          (dynamic item) => (item as Map<String, dynamic>)['title'],
        ),
        <String>['Table of Contents', 'Preface', 'Chapter One'],
      );
    });

    test('rolls chapter memory into recent chapter context', () async {
      final RecordingMemoryAdapter adapter = RecordingMemoryAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final Map<String, Object?> memory = await EpubTranslationRepository()
          .updateBookMemoryAfterChapterForTest(
            dio: dio,
            config: TranslationConfig.defaults().copyWith(apiKey: 'sk-test'),
            currentMemory: const <String, Object?>{
              'bookSummary': 'A mystery about a locked hallway.',
              'styleGuide': <String>['Keep character names consistent.'],
              'glossary': <Object?>[],
              'recentChapters': <Object?>[],
            },
            chapter: fixtureChapter(
              path: 'chapter-1.xhtml',
              title: 'Chapter One',
              category: ChapterCategory.content,
              text: 'Alice opened the door.',
            ),
          );

      expect((memory['recentChapters'] as List<Object?>), hasLength(1));
      expect(
        ((memory['recentChapters'] as List<Object?>).single!
            as Map<String, Object?>)['summary'],
        'Alice found a brass key.',
      );
      expect(adapter.payloads.single['kind'], 'chapterMemory');
      expect(
        (adapter.payloads.single['bookMemory']
            as Map<String, dynamic>)['bookSummary'],
        'A mystery about a locked hallway.',
      );
    });
  });

  group('tiny block batching', () {
    test(
      'packs short note markers together instead of overcharging HTML shell',
      () {
        final List<ExtractedBlock> tinyBlocks = List<ExtractedBlock>.generate(
          4,
          (int index) => ExtractedBlock(
            id: 'note-$index',
            tagName: 'p',
            sourceHtml:
                '<p class="footnote-ref" id="fnref-$index"><a href="#fn-$index">[$index]</a></p>',
            sourceText: '[$index]',
          ),
        );

        final List<Map<String, Object?>> plan =
            EpubTranslationRepository.batchPlanForTest(
              chapterTitle: 'Notes',
              chunkSize: 220,
              pendingBlocks: tinyBlocks,
              chapterBlocks: tinyBlocks,
            );

        expect(plan, hasLength(1));
        expect(plan.single['ids'], <String>[
          'note-0',
          'note-1',
          'note-2',
          'note-3',
        ]);
      },
    );
  });
}
