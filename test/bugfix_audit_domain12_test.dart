import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/cache_scan_worker.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/sse_stream_decoder.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_api_client.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_book_budget.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub_isolate_worker.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/translation_cache_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Uint8List _minimalZip64WithMarkerDisks() {
  final name = utf8.encode('mimetype');
  final payload = utf8.encode('application/epub+zip');
  final localSize = 30 + name.length + payload.length;
  final cdOffset = localSize;
  final cdSize = 46 + name.length;
  final zip64EocdOffset = cdOffset + cdSize;
  final locatorOffset = zip64EocdOffset + 56;
  final eocdOffset = locatorOffset + 20;
  final bytes = Uint8List(eocdOffset + 22);
  final data = ByteData.sublistView(bytes);

  void u16(int at, int v) => data.setUint16(at, v, Endian.little);
  void u32(int at, int v) => data.setUint32(at, v, Endian.little);
  void u64(int at, int v) => data.setUint64(at, v, Endian.little);

  // Local file header
  u32(0, 0x04034b50);
  u16(4, 20);
  u32(18, payload.length);
  u32(22, payload.length);
  u16(26, name.length);
  bytes.setRange(30, 30 + name.length, name);
  bytes.setRange(30 + name.length, localSize, payload);

  // Central directory header
  u32(cdOffset, 0x02014b50);
  u16(cdOffset + 4, 20);
  u16(cdOffset + 6, 20);
  u32(cdOffset + 20, payload.length);
  u32(cdOffset + 24, payload.length);
  u16(cdOffset + 28, name.length);
  u32(cdOffset + 42, 0);
  bytes.setRange(cdOffset + 46, cdOffset + cdSize, name);

  // ZIP64 EOCD
  u32(zip64EocdOffset, 0x06064b50);
  u64(zip64EocdOffset + 4, 44);
  u16(zip64EocdOffset + 12, 45);
  u16(zip64EocdOffset + 14, 45);
  u64(zip64EocdOffset + 24, 1);
  u64(zip64EocdOffset + 32, 1);
  u64(zip64EocdOffset + 40, cdSize);
  u64(zip64EocdOffset + 48, cdOffset);

  // ZIP64 EOCD Locator
  u32(locatorOffset, 0x07064b50);
  u64(locatorOffset + 8, zip64EocdOffset);
  u32(locatorOffset + 16, 1);

  // 32-bit EOCD with 0xFFFF sentinel disk numbers
  u32(eocdOffset, 0x06054b50);
  u16(eocdOffset + 4, 0xFFFF);
  u16(eocdOffset + 6, 0xFFFF);
  u16(eocdOffset + 8, 1);
  u16(eocdOffset + 10, 1);
  u32(eocdOffset + 12, cdSize);
  u32(eocdOffset + 16, cdOffset);

  return bytes;
}

class _CaptureChatAdapter implements HttpClientAdapter {
  _CaptureChatAdapter(this.onRequest);

  final ResponseBody Function(Map<String, dynamic> request) onRequest;
  final requests = <Map<String, dynamic>>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final map = Map<String, dynamic>.from(options.data as Map);
    requests.add(map);
    return onRequest(map);
  }
}

void main() {
  group('Domain 1 bugfix regressions', () {
    test('ZIP64 preflights accept 0xFFFF marker disk fields', () {
      final zip64 = _minimalZip64WithMarkerDisks();
      expect(
        () => EpubIsolateWorker.checkZipEntryCountForTest('z64.epub', zip64),
        returnsNormally,
      );
      expect(
        () =>
            EpubIsolateWorker.checkSymlinkEntrySizesForTest('z64.epub', zip64),
        returnsNormally,
      );
    });

    test(
      'loadArchiveFiles copies sub-views into tight per-entry buffers',
      () async {
        final temp = await Directory.systemTemp.createTemp('tight_slice_');
        addTearDown(() => temp.delete(recursive: true));
        final archive = Archive()
          ..addFile(ArchiveFile.noCompress('a.txt', 5, utf8.encode('hello')))
          ..addFile(ArchiveFile.noCompress('b.txt', 5, utf8.encode('world')));
        final epub = File(p.join(temp.path, 'book.epub'));
        await epub.writeAsBytes(ZipEncoder().encodeBytes(archive));

        final files = await EpubIsolateWorker.loadArchiveFiles(epub.path);
        expect(utf8.decode(files['a.txt']!), 'hello');
        expect(utf8.decode(files['b.txt']!), 'world');
        expect(files['a.txt']!.offsetInBytes, 0);
        expect(files['a.txt']!.buffer.lengthInBytes, files['a.txt']!.length);
        expect(files['b.txt']!.offsetInBytes, 0);
        expect(files['b.txt']!.buffer.lengthInBytes, files['b.txt']!.length);
      },
    );

    test(
      'output recovery matches Windows paths case-insensitively and handles missing temps',
      () async {
        expect(
          EpubIsolateWorker.sameFilesystemPath(
            r'C:\Out\Book_Translated.epub',
            r'c:\out\book_translated.epub',
            windows: true,
          ),
          isTrue,
        );

        final temp = await Directory.systemTemp.createTemp('recovery_case_');
        addTearDown(() => temp.delete(recursive: true));
        final finalFile = File(p.join(temp.path, 'Book.epub'));
        await finalFile.writeAsString('final-bytes');
        final staleBackup = File(p.join(temp.path, 'BOOK.EPUB.BAK.100'));
        await staleBackup.writeAsString('old-backup');

        if (Platform.isWindows) {
          await EpubIsolateWorker.reclaimStaleBackupsForTest(finalFile);
          expect(staleBackup.existsSync(), isFalse);
        }

        final missingTmp = File(p.join(temp.path, 'missing.tmp.999'));
        final missingDest = File(p.join(temp.path, 'Dest.epub'));
        await expectLater(
          EpubIsolateWorker.commitTempFile(missingTmp, missingDest),
          throwsStateError,
        );
      },
    );

    test(
      'cache_scan_worker excludes jobs/ and book_usage/ from liveTemps and marks corrupt cache_index dirty',
      () async {
        final root = await Directory.systemTemp.createTemp('cache_scan_dirs_');
        addTearDown(() => root.delete(recursive: true));

        final blockFile = File(p.join(root.path, 'blocks', 'ab', 'ab01.html'));
        await blockFile.parent.create(recursive: true);
        await blockFile.writeAsString('<p>ok</p>');

        final jobsDir = Directory(p.join(root.path, 'jobs'));
        final usageDir = Directory(p.join(root.path, 'book_usage'));
        await jobsDir.create(recursive: true);
        await usageDir.create(recursive: true);

        final freshJobTmp = File(p.join(jobsDir.path, 'job1.json.tmp.999'));
        final freshUsageTmp = File(p.join(usageDir.path, 'book1.json.tmp.999'));
        final staleJobTmp = File(p.join(jobsDir.path, 'old.json.tmp.1'));
        final staleUsageTmp = File(p.join(usageDir.path, 'old.json.tmp.1'));
        await freshJobTmp.writeAsString('{}');
        await freshUsageTmp.writeAsString('{}');
        await staleJobTmp.writeAsString('{}');
        await staleUsageTmp.writeAsString('{}');
        final oldTime = DateTime.now().subtract(const Duration(hours: 2));
        await staleJobTmp.setLastModified(oldTime);
        await staleUsageTmp.setLastModified(oldTime);

        final indexFile = File(p.join(root.path, cacheIndexFileName));
        await indexFile.writeAsBytes(<int>[0xFF, 0xFE, 0x00]);

        final result = await scanCacheDirectoryInIsolate(
          rootPath: root.path,
          memoryBaselines: const <String, CacheIndexEntry>{},
        );
        expect(result.entries.map((e) => e.relativePath), [
          'blocks/ab/ab01.html',
        ]);
        expect(result.liveTemps.keys, isNot(contains(freshJobTmp.path)));
        expect(result.liveTemps.keys, isNot(contains(freshUsageTmp.path)));
        expect(staleJobTmp.existsSync(), isFalse);
        expect(staleUsageTmp.existsSync(), isFalse);
        expect(result.stats.sweptTempCount, greaterThanOrEqualTo(2));
        expect(result.hadIndexFile, isTrue);
        expect(result.indexDirty, isTrue);
      },
    );

    test(
      'TranslationCacheStore lightOnly pass preserves armed backoff under temp pressure',
      () async {
        final root = await Directory.systemTemp.createTemp('cache_backoff_');
        addTearDown(() => root.delete(recursive: true));
        DateTime now = DateTime(2026, 1, 1);
        final store = TranslationCacheStore(
          cacheRoot: root,
          maxCacheBytes: 120,
          pruneInterval: const Duration(minutes: 5),
          now: () => now,
        );
        addTearDown(() => store.waitForMaintenanceForTest());

        // Keep a fresh live temp so full scan hits unreclaimable temp pressure
        // and arms backoff without reducing below capacity.
        final freshTemp = File(
          p.join(root.path, 'blocks', 'ab', 'keep.html.tmp.1'),
        );
        await freshTemp.parent.create(recursive: true);
        await freshTemp.writeAsString('x' * 200);

        await store.putBlockTranslation('abk1', '<p>first</p>');
        await store.waitForMaintenanceForTest();

        now = now.add(const Duration(minutes: 2));
        await store.putBlockTranslation('abk2', '<p>second</p>');
        await store.waitForMaintenanceForTest();

        expect(store.lightPruneCountForTest, greaterThanOrEqualTo(1));
        now = now.add(const Duration(seconds: 10));
        await store.putBlockTranslation('abk3', '<p>third</p>');
        await store.waitForMaintenanceForTest();
        expect(store.lightPruneCountForTest, 1);
      },
    );
  });

  group('Domain 2 bugfix regressions', () {
    test(
      'validateApiUrl rejects schemeless userinfo while keeping /@team paths',
      () {
        expect(
          () =>
              TranslationConfig.validateApiUrl('user:pass@api.example.com/v1'),
          throwsFormatException,
        );
        expect(
          () =>
              TranslationConfig.validateApiUrl('sk-secret@api.example.com/v1'),
          throwsFormatException,
        );
        expect(
          () => TranslationConfig.validateApiUrl(
            'https://api.example.com/@team/v1',
          ),
          returnsNormally,
        );
        expect(
          () => TranslationConfig.validateApiUrl('api.example.com/@team/v1'),
          returnsNormally,
        );
      },
    );

    test(
      'decodeChatCompletionStream handles BOM, error payload, JSON-in-SSE, list content, and reasoning fallback',
      () async {
        // BOM + list content + delta.reasoning fallback
        final bomSse = utf8.encode(
          '\uFEFFdata: ${jsonEncode({
            'choices': [
              {
                'delta': {
                  'content': [
                    {'type': 'text', 'text': 'Hello '},
                    {'type': 'text', 'text': 'world'},
                  ],
                  'reasoning': 'step-1',
                },
                'finish_reason': 'stop',
              },
            ],
          })}\n\ndata: [DONE]\n',
        );
        final streamedText = StringBuffer();
        final res = await decodeChatCompletionStream(
          stream: Stream.value(Uint8List.fromList(bomSse)),
          contentType: 'text/event-stream',
          onContentDelta: streamedText.write,
        );
        final msg = ((res['choices'] as List).first as Map)['message'] as Map;
        expect(msg['content'], 'Hello world');
        expect(msg['reasoning_content'], 'step-1');
        expect(streamedText.toString(), 'Hello world');

        // Buffered JSON disguised under text/event-stream
        final disguisedJson = utf8.encode(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Buffered OK'},
                'finish_reason': 'stop',
              },
            ],
          }),
        );
        final resJson = await decodeChatCompletionStream(
          stream: Stream.value(Uint8List.fromList(disguisedJson)),
          contentType: 'text/event-stream',
        );
        expect(
          (((resJson['choices'] as List).first as Map)['message']
              as Map)['content'],
          'Buffered OK',
        );

        // Upstream error frame throws FormatException
        final errSse = utf8.encode(
          'data: ${jsonEncode({
            'error': {'message': 'quota hit'},
          })}\n\n',
        );
        await expectLater(
          decodeChatCompletionStream(
            stream: Stream.value(Uint8List.fromList(errSse)),
            contentType: 'text/event-stream',
          ),
          throwsFormatException,
        );
      },
    );

    test(
      'TranslationApiClient clamps custom reasoning budgets below output limit',
      () async {
        final custom = CustomReasoningParameters.forEndpoint(
          baseUrl: 'https://openrouter.example/v1',
          model: 'custom-model',
          field: CustomReasoningField.routerBudget,
          value: '8192',
        )!;
        final config = TranslationConfig.defaults().copyWith(
          apiProviderSelection: ApiProviderSelection.custom,
          apiBaseUrl: 'https://openrouter.example/v1',
          model: 'custom-model',
          reasoningEffort: ModelReasoningEffort.custom,
          customReasoning: custom,
          maxOutputTokens: 512,
        );
        final adapter = _CaptureChatAdapter(
          (_) => ResponseBody.fromString(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'OK'},
                  'finish_reason': 'stop',
                },
              ],
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          ),
        );
        const client = TranslationApiClient();
        final dio = client.buildDio(config)..httpClientAdapter = adapter;
        addTearDown(() => dio.close(force: true));

        await client.postChatCompletions(
          dio: dio,
          data: {
            'model': config.model,
            'max_tokens': 512,
            'messages': [
              {'role': 'user', 'content': 'Hi'},
            ],
          },
        );
        final sent = adapter.requests.single;
        final limit = sent['max_tokens'] as int;
        final reasoning = sent['reasoning'] as Map;
        expect(limit, 512);
        expect(reasoning['max_tokens'] as int, lessThan(limit));
      },
    );

    test(
      'ModelCapabilityProfile sets EdgeFN cacheIdentity only when automaticThinkingDisabled is false',
      () {
        final autoProfile = ModelCapabilityProfile.resolve(
          apiBaseUrl: 'https://api.edgefn.net/v1',
          model: 'deepseek-v4-flash-0731',
          reasoningEffort: ModelReasoningEffort.automatic,
          thinkingMode: ModelThinkingMode.automatic,
          tokenSavingMode: false,
        );
        expect(autoProfile.automaticThinkingDisabled, isTrue);
        expect(autoProfile.reasoningCacheIdentity, isNull);

        final explicitProfile = ModelCapabilityProfile.resolve(
          apiBaseUrl: 'https://api.edgefn.net/v1',
          model: 'deepseek-v4-flash-0731',
          reasoningEffort: ModelReasoningEffort.providerDefault,
          thinkingMode: ModelThinkingMode.automatic,
          tokenSavingMode: false,
        );
        expect(explicitProfile.automaticThinkingDisabled, isFalse);
        expect(explicitProfile.reasoningCacheIdentity, isNotNull);
      },
    );

    test(
      'TranslationApiMetrics saturates huge counters and charges estimate for all-zero usage',
      () {
        final metrics = TranslationApiMetrics();
        metrics.recordAttempt(
          kind: 'translation',
          estimate: (input: 120, output: 30),
          usage: const {
            'prompt_tokens': 0,
            'completion_tokens': 0,
            'total_tokens': 0,
          },
        );
        expect(metrics.chargedTokensEstimate, 150);

        metrics.recordAttempt(
          kind: 'translation',
          estimate: (input: 10, output: 10),
          usage: {
            'prompt_tokens': 1 << 55,
            'completion_tokens': 10,
            'total_tokens': (1 << 55) + 10,
            'prompt_tokens_details': const {'cached_tokens': 0},
            'prompt_cache_hit_tokens': 42,
          },
        );
        expect(metrics.cachedPromptTokens, 42);
        expect(metrics.promptTokens, 1 << 50);
        expect(metrics.chargedTokensEstimate, 1 << 50);
      },
    );

    test(
      'TranslationBookBudget.close is idempotent and releases lock for reopen',
      () async {
        final temp = await Directory.systemTemp.createTemp('budget_close_');
        addTearDown(() => temp.delete(recursive: true));
        final ledger = File(p.join(temp.path, 'usage.json'));

        final first = await TranslationBookBudget.open(
          file: Future.value(ledger),
          maxTokens: 1000,
          throwIfCancelled: () {},
        );
        await Future.wait([first.close(), first.close()]);
        await first.close();

        final reopened = await TranslationBookBudget.open(
          file: Future.value(ledger),
          maxTokens: 1000,
          throwIfCancelled: () {},
        );
        await reopened.close();
      },
    );
  });
}
