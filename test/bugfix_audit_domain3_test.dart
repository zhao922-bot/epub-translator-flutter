import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/job_resume_state.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/cache_restoration_scanner.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_chapter_translator.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_api_client.dart';
import 'package:epub_translator_flutter/features/translation/domain/planning/translation_batch_planner.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_progress_persistence.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/translation_cache_store.dart';
import 'package:epub_translator_flutter/shared/text/unicode_prefix.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _TestApiClient extends TranslationApiClient {
  const _TestApiClient(this.adapter);

  final HttpClientAdapter adapter;

  @override
  Dio buildDio(TranslationConfig config) =>
      super.buildDio(config)..httpClientAdapter = adapter;
}

class _Domain3ScriptedAdapter implements HttpClientAdapter {
  _Domain3ScriptedAdapter(this.onFetch);

  final ResponseBody Function(
    Map<String, dynamic> request,
    Map<String, dynamic> payload,
    int callIndex,
  )
  onFetch;
  int calls = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final request = Map<String, dynamic>.from(options.data as Map);
    final messages = (request['messages'] as List)
        .cast<Map<dynamic, dynamic>>();
    final rawContent = messages.last['content'] as String;
    final Map<String, dynamic> payload;
    if (!rawContent.trimLeft().startsWith('{')) {
      payload = {'kind': 'bookTitle', 'text': rawContent};
    } else {
      payload = jsonDecode(rawContent) as Map<String, dynamic>;
    }
    final idx = calls++;
    return onFetch(request, payload, idx);
  }
}

ResponseBody _jsonResponse(Object payload) => ResponseBody.fromString(
  jsonEncode({
    'choices': [
      {
        'finish_reason': 'stop',
        'message': {'content': jsonEncode(payload)},
      },
    ],
  }),
  200,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

Future<File> _writeTwoChapterEpub(Directory dir) async {
  const opf = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Book</dc:title><dc:language>en</dc:language></metadata>
  <manifest>
    <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="c1"/><itemref idref="c2"/></spine>
</package>''';
  const ch1 =
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>C1</title></head><body><p>Alpha lantern glows.</p></body></html>';
  const ch2 =
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>C2</title></head><body><p>Beta harbor rests.</p></body></html>';
  final archive = Archive()
    ..addFile(
      ArchiveFile.noCompress(
        'mimetype',
        20,
        utf8.encode('application/epub+zip'),
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'META-INF/container.xml',
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
      ),
    )
    ..addFile(ArchiveFile.string('OPS/book.opf', opf))
    ..addFile(ArchiveFile.string('OPS/ch1.xhtml', ch1))
    ..addFile(ArchiveFile.string('OPS/ch2.xhtml', ch2));
  final epub = File(p.join(dir.path, 'book.epub'));
  await epub.writeAsBytes(ZipEncoder().encodeBytes(archive));
  return epub;
}

void main() {
  group('Domain 3 bugfix regressions', () {
    test('unicodeSafeSlice never splits surrogate pairs at start or end', () {
      const value = 'A😀B🎉C';
      // 😀 is at code units 1..3, 🎉 is at 4..6.
      expect(unicodeSafeSlice(value, 2, 5), 'B');
      expect(unicodeSafeSlice(value, 1, 5), '😀B');
      expect(unicodeSafeSlice(value, 2, 6), 'B🎉');
    });

    test(
      'locked glossary matcher expands separators and inflections without partial false matches',
      () {
        const planner = TranslationBatchPlanner();
        final matchedBlock = const ExtractedBlock(
          id: 'p-1',
          tagName: 'p',
          sourceHtml: "<p>Walking along north bank's high-roads.</p>",
          sourceText: "Walking along north bank's high-roads.",
        );
        final batch = planner.createBatch(
          [matchedBlock],
          chapterTitle: 'C1',
          chapterBlocks: [matchedBlock],
          tokenSavingMode: true,
          lockedGlossary: 'north-bank => 北岸\nhigh road => 大道\nnorth => 北方',
        );
        final sources = batch.context.lockedGlossary
            .map((e) => e['source'])
            .toList();
        expect(sources, contains('north-bank'));
        expect(sources, contains('high road'));

        final nonMatchBlock = const ExtractedBlock(
          id: 'p-2',
          tagName: 'p',
          sourceHtml: '<p>A northern road exists.</p>',
          sourceText: 'A northern road exists.',
        );
        final batchNoMatch = planner.createBatch(
          [nonMatchBlock],
          chapterTitle: 'C1',
          chapterBlocks: [nonMatchBlock],
          tokenSavingMode: true,
          lockedGlossary: 'north-bank => 北岸\nnorth => 北方',
        );
        expect(batchNoMatch.context.lockedGlossary, isEmpty);
      },
    );

    test(
      'TranslationProgressPersistence enforces monotonic completedBlocks and completedFiles',
      () async {
        final root = await Directory.systemTemp.createTemp('progress_mono_');
        addTearDown(() => root.delete(recursive: true));
        final store = TranslationCacheStore(cacheRoot: root);
        addTearDown(() => store.waitForMaintenanceForTest());

        JobResumeState? lastSaved;
        final persistence = TranslationProgressPersistence(
          cacheStore: store,
          stateFor: (job) => lastSaved = JobResumeState(
            jobKey: 'k1',
            inputFingerprint: 'fp',
            inputPath: job.inputPath,
            outputPath: job.outputPath,
            status: job.status.name,
            completedFiles: job.completedFiles,
            totalFiles: job.totalFiles,
            completedBlocks: job.completedBlocks,
            totalBlocks: job.totalBlocks,
            cachedBlocks: job.cachedBlocks,
            resumedBlocks: job.resumedBlocks,
            currentChapter: job.currentChapter ?? '',
            updatedAtIso8601: DateTime.now().toIso8601String(),
          ),
          onCacheError: (_, _) {},
          onCheckpointError: (_, _) {},
        );

        final higher = const TranslationJob(
          id: 'j1',
          inputPath: 'in.epub',
          outputPath: 'out',
          status: TranslationJobStatus.running,
          progress: 0.6,
          completedFiles: 3,
          totalFiles: 5,
          completedBlocks: 12,
          totalBlocks: 20,
        );
        await persistence.save(higher, force: true);
        expect(lastSaved!.completedBlocks, 12);
        expect(lastSaved!.completedFiles, 3);

        final outOfOrderLower = higher.copyWith(
          completedFiles: 1,
          completedBlocks: 5,
        );
        await persistence.save(outOfOrderLower, force: true);
        expect(lastSaved!.completedBlocks, 12);
        expect(lastSaved!.completedFiles, 3);
      },
    );

    test(
      'plain body response rejects HTML tags while allowing <T> and <标记> placeholders',
      () async {
        final root = await Directory.systemTemp.createTemp('plain_body_tags_');
        addTearDown(() => root.delete(recursive: true));
        final store = TranslationCacheStore(cacheRoot: root);
        addTearDown(() => store.waitForMaintenanceForTest());
        final translator = EpubChapterTranslator(cacheStore: store);
        final config = TranslationConfig.defaults().copyWith(
          tokenSavingMode: true,
          maxRetries: 1,
        );

        final block = const ExtractedBlock(
          id: 'p-1',
          tagName: 'p',
          sourceHtml: '<p>Type &lt;T&gt; with note.</p>',
          sourceText: 'Type <T> with note.',
        );

        final adapter = _Domain3ScriptedAdapter((_, payload, callIndex) {
          if (callIndex == 0 &&
              (payload['blocks'] as List).first['text'] != null) {
            // First attempt injects forbidden HTML tag -> rejected by plain-text check
            return _jsonResponse({
              'blocks': [
                {'id': 'p-1', 'text': '带<b>HTML</b>标签和 <标记> 的 <T>。'},
              ],
            });
          }
          if ((payload['blocks'] as List).first['text'] != null) {
            return _jsonResponse({
              'blocks': [
                {'id': 'p-1', 'text': '包含 <T> 与 <标记> 的纯文本。'},
              ],
            });
          }
          return _jsonResponse({
            'blocks': [
              {'id': 'p-1', 'html': '<p>包含 &lt;T&gt; 与 &lt;标记&gt; 的纯文本。</p>'},
            ],
          });
        });

        final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;
        addTearDown(() => dio.close(force: true));

        final htmls = await translator.translateBlockBatchForTest(
          dio: dio,
          config: config,
          blocks: [block],
          chapterPath: 'ch1.xhtml',
        );
        expect(htmls.single, '<p>包含 &lt;T&gt; 与 &lt;标记&gt; 的纯文本。</p>');
        expect(adapter.calls, greaterThanOrEqualTo(2));
      },
    );

    test(
      'tokenSavingMode restores cached initialBookMemory before scanning and parallelGroup honors per-chapter pending',
      () async {
        final root = await Directory.systemTemp.createTemp('token_saving_mem_');
        addTearDown(() => root.delete(recursive: true));
        final cache = TranslationCacheStore(cacheRoot: root);
        addTearDown(() => cache.waitForMaintenanceForTest());
        final epub = await _writeTwoChapterEpub(root);

        const c1Path = 'OPS/ch1.xhtml';
        const c2Path = 'OPS/ch2.xhtml';
        final ch1 = const InspectedChapter(
          path: c1Path,
          title: 'C1',
          body: 'Alpha lantern glows.',
          originalHtml:
              '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>C1</title></head><body><p>Alpha lantern glows.</p></body></html>',
          blocks: [
            ExtractedBlock(
              id: 'p-1',
              tagName: 'p',
              sourceHtml: '<p>Alpha lantern glows.</p>',
              sourceText: 'Alpha lantern glows.',
            ),
          ],
          category: ChapterCategory.content,
          recommendedForTranslation: true,
          includeInTranslation: true,
        );
        final ch2 = const InspectedChapter(
          path: c2Path,
          title: 'C2',
          body: 'Beta harbor rests.',
          originalHtml:
              '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>C2</title></head><body><p>Beta harbor rests.</p></body></html>',
          blocks: [
            ExtractedBlock(
              id: 'p-1',
              tagName: 'p',
              sourceHtml: '<p>Beta harbor rests.</p>',
              sourceText: 'Beta harbor rests.',
            ),
          ],
          category: ChapterCategory.content,
          recommendedForTranslation: true,
          includeInTranslation: true,
        );

        final config = TranslationConfig.defaults().copyWith(
          apiBaseUrl: 'https://api.example.test/v1',
          apiKey: 'test-key',
          model: 'gpt-test',
          tokenSavingMode: true,
          maxConcurrent: 2,
          styleProfileEnabled: false,
        );

        final requestKinds = <String>[];
        final adapter1 = _Domain3ScriptedAdapter((_, payload, _) {
          final kind = payload['kind'] as String? ?? 'translation';
          requestKinds.add(kind);
          if (kind == 'initialBookMemory') {
            return _jsonResponse({
              'bookSummary': 'Lantern story',
              'styleGuide': ['Concise'],
              'glossary': [
                {'source': 'Alpha lantern', 'target': '阿尔法灯笼'},
              ],
            });
          }
          if (kind == 'chapterMemoryBatch') {
            return _jsonResponse({
              'chapters': [
                {'title': 'C1', 'summary': 'C1 done', 'glossary': []},
              ],
            });
          }
          if (kind == 'bookTitle') {
            return ResponseBody.fromString(
              jsonEncode({
                'choices': [
                  {
                    'finish_reason': 'stop',
                    'message': {'content': '书名'},
                  },
                ],
              }),
              200,
              headers: {
                Headers.contentTypeHeader: [Headers.jsonContentType],
              },
            );
          }
          final blocks = payload['blocks'] as List;
          final id = (blocks.first as Map)['id'] as String;
          final isCh2 =
              payload.toString().contains('Beta') ||
              ((blocks.first as Map)['text'] as String? ?? '').contains('Beta');
          if (isCh2) {
            return _jsonResponse({
              'blocks': [
                {'id': id, 'text': '贝塔港湾静息。'},
              ],
            });
          }
          return _jsonResponse({
            'blocks': [
              {'id': id, 'text': '阿尔法灯笼发光。'},
            ],
          });
        });

        final translator1 = EpubChapterTranslator(
          cacheStore: cache,
          apiClient: _TestApiClient(adapter1),
        );
        final cancelToken = CancelToken();
        await expectLater(
          translator1.translateChapters(
            inputPath: epub.path,
            outputDirectory: root.path,
            config: config,
            chapters: [ch1, ch2],
            cancelToken: cancelToken,
            onProgress: (job, _) {
              if (job.completedFiles >= 1 && !cancelToken.isCancelled) {
                cancelToken.cancel('stop after ch1');
              }
            },
          ),
          throwsA(anything),
        );
        expect(requestKinds, contains('initialBookMemory'));

        // Run 2: new translator instance starts with empty job checkpoint,
        // pre-seed chapter 2 NOT cached and chapter 1 cached, with tokenSavingMode:
        // cached initialBookMemory should be reused without another initialBookMemory API request,
        // AND ch2 in the parallel group must still translate.
        final requestKindsRun2 = <String>[];
        final adapter2 = _Domain3ScriptedAdapter((_, payload, _) {
          final kind = payload['kind'] as String? ?? 'translation';
          requestKindsRun2.add(kind);
          if (kind == 'initialBookMemory') {
            throw StateError('Should have reused cached initialBookMemory!');
          }
          if (kind == 'chapterMemoryBatch') {
            return _jsonResponse({'chapters': []});
          }
          if (kind == 'bookTitle') {
            return ResponseBody.fromString(
              jsonEncode({
                'choices': [
                  {
                    'finish_reason': 'stop',
                    'message': {'content': '书名'},
                  },
                ],
              }),
              200,
              headers: {
                Headers.contentTypeHeader: [Headers.jsonContentType],
              },
            );
          }
          final blocks = payload['blocks'] as List;
          return _jsonResponse({
            'blocks': [
              for (final b in blocks.cast<Map<dynamic, dynamic>>())
                {'id': b['id'], 'text': '贝塔港湾静息。'},
            ],
          });
        });

        final translator2 = EpubChapterTranslator(
          cacheStore: cache,
          apiClient: _TestApiClient(adapter2),
        );
        final result2 = await translator2.translateChapters(
          inputPath: epub.path,
          outputDirectory: root.path,
          config: config,
          chapters: [ch1, ch2],
          cancelToken: CancelToken(),
        );
        expect(result2.job.status, TranslationJobStatus.completed);
        expect(requestKindsRun2, isNot(contains('initialBookMemory')));
      },
    );

    test('CacheRestorationResult tracks pendingChapterIndices per chapter', () {
      const result = CacheRestorationResult(
        translationsByChapter: {},
        scannedBlocks: 4,
        cachedBlocks: 2,
        unreadableBlocks: 0,
        lastPendingChapterIndex: 2,
        pendingChapterIndices: {0, 2},
      );
      expect(result.hasPendingBlocksInChapter(0), isTrue);
      expect(result.hasPendingBlocksInChapter(1), isFalse);
      expect(result.hasPendingBlocksInChapter(2), isTrue);
    });
  });
}
