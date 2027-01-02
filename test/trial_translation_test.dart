import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/model_pricing.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_chapter_translator.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_html_extractor.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_api_client.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/translation_cache_store.dart';
import 'package:epub_translator_flutter/features/translation/presentation/widgets/trial_translation_button.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

final _config = TranslationConfig.defaults().copyWith(
  apiBaseUrl: 'https://example.invalid/v1',
  apiKey: 'fixture',
  model: 'fixture-model',
  useStreamingApi: false,
  styleProfileEnabled: false,
  maxRetries: 1,
);

InspectedChapter _chapter(String name, int count, {bool selected = true}) {
  final paragraphs = [
    for (var i = 1; i <= count; i++) '<p>The rain in $name fell on day $i.</p>',
  ].join();
  return const EpubHtmlExtractor()
      .inspectChapterBytes(
        chapterPath: '$name.xhtml',
        bytes: utf8.encode(
          '<html><head><title>$name</title></head><body>$paragraphs</body></html>',
        ),
      )
      .copyWith(includeInTranslation: selected);
}

void main() {
  group('EPUB trial', () {
    late Directory directory;
    late File input;
    late _Client client;
    late EpubChapterTranslator translator;
    late TranslationCacheStore cache;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('trial_');
      input = await File(
        path.join(directory.path, 'book.epub'),
      ).writeAsString('original');
      cache = TranslationCacheStore(cacheRoot: directory);
      client = _Client();
      translator = EpubChapterTranslator(cacheStore: cache, apiClient: client);
    });
    tearDown(() async {
      await cache.waitForMaintenanceForTest();
      await directory.delete(recursive: true);
    });

    Future<TrialResult> run(
      List<InspectedChapter> chapters, {
      TrialRange? range,
      TranslationConfig? config,
      CancelToken? token,
    }) => translator.translateTrial(
      inputPath: input.path,
      chapters: chapters,
      config: config ?? _config,
      range: range,
      cancelToken: token ?? CancelToken(),
    );

    test(
      'quick trial crosses selected chapters and reuses paid work without an export',
      () async {
        final chapters = [
          _chapter('West', 1),
          _chapter('East', 1, selected: false),
          _chapter('North', 4),
        ];
        final preview = await run(chapters);
        expect(preview.pairs.map((pair) => (pair.chapter, pair.number)), [
          ('West', 1),
          ('North', 1),
          ('North', 2),
        ]);
        expect(preview.pairs.first.source, 'The rain in West fell on day 1.');
        expect(preview.pairs.first.translation, '第一天下起了雨。');
        expect(preview.apiUsage['chargedTokensEstimate'], 40);
        expect(client.adapter.requests, hasLength(2));
        expect(client.adapter.requests.join(), isNot(contains('East')));
        expect(client.adapter.requests.join(), isNot(contains('day 3')));
        final again = await run(chapters);
        expect(again.cached, 3);
        expect(again.apiUsage['chargedTokensEstimate'], 0);
        expect(client.adapter.requests, hasLength(2));
        expect(
          await countReusableBlocks(
            cacheStore: cache,
            inputPath: input.path,
            chapters: chapters,
            config: _config,
          ),
          3,
        );
        expect(await input.readAsString(), 'original');
        expect(
          await directory
              .list(recursive: true)
              .where((e) => e.path.endsWith('.epub'))
              .length,
          1,
        );
        expect(chapters.map((c) => c.includeInTranslation), [
          true,
          false,
          true,
        ]);
        expect(chapters.every((c) => c.translatedBlockCount == 0), isTrue);
      },
    );

    test(
      'unchecked range restores released sources before slicing and shares the book budget',
      () async {
        final original = _chapter('South', 4, selected: false);
        final released = original.copyWith(
          blocks: [
            for (final b in original.blocks)
              b.copyWith(sourceHtml: '', sourceText: ''),
          ],
        );
        final chapters = [_chapter('West', 1), released];
        const range = TrialRange(chapterPath: 'South.xhtml', first: 2, last: 3);
        final preview = await run(chapters, range: range);
        expect(preview.pairs.map((pair) => pair.source), [
          'The rain in South fell on day 2.',
          'The rain in South fell on day 3.',
        ]);
        expect(released.includeInTranslation, isFalse);
        expect(released.blocks.first.sourceText, isEmpty);
        await expectLater(
          run(chapters, config: _config.copyWith(maxBookTokens: 1)),
          throwsA(
            isA<TranslationBudgetPausedException>().having(
              (e) => e.apiUsage['priorChargedTokensEstimate'],
              'trial charge',
              20,
            ),
          ),
        );
        expect(client.adapter.requests, hasLength(1));
      },
    );

    test(
      'rejects bad ranges, unconfirmed styles and cancellation before sending',
      () async {
        final chapters = [_chapter('North', 3)];
        for (final bounds in [(0, 1), (2, 1), (1, 4)]) {
          await expectLater(
            run(
              chapters,
              range: TrialRange(
                chapterPath: 'North.xhtml',
                first: bounds.$1,
                last: bounds.$2,
              ),
            ),
            throwsRangeError,
          );
        }
        await expectLater(
          run(chapters, config: _config.copyWith(styleProfileEnabled: true)),
          throwsStateError,
        );
        await expectLater(
          run(chapters, token: CancelToken()..cancel()),
          throwsA(isA<TranslationCancelledException>()),
        );
        expect(client.adapter.requests, isEmpty);
      },
    );
  });

  testWidgets(
    'cancel waits for the trial to settle before releasing the dialog',
    (tester) async {
      final controller = _Controller([_chapter('West', 3)]);
      final settled = Completer<void>();
      late CancelToken request;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            translationDashboardProvider.overrideWith((ref) => controller),
            appStringsProvider.overrideWithValue(
              const AppStrings(UiLanguage.english),
            ),
            trialTranslatorProvider.overrideWithValue(({
              required inputPath,
              required config,
              required chapters,
              required cancelToken,
              confirmedStyleProfile,
              range,
              onProgress,
            }) async {
              request = cancelToken;
              await settled.future;
              throw const TranslationCancelledException();
            }),
          ],
          child: const MaterialApp(
            home: Scaffold(body: TrialTranslationButton()),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TrialTranslationButton)),
        listen: false,
      );
      await tester.tap(find.text('Try first 3 blocks'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(request.isCancelled, isTrue);
      expect(find.text('Cancelling…'), findsOneWidget);
      expect(container.read(trialRevisionProvider), 0);
      settled.complete();
      await tester.pumpAndSettle();
      expect(container.read(trialRevisionProvider), 1);
      expect(find.byType(AlertDialog), findsNothing);
      expect(controller.starts, 0);
    },
  );

  testWidgets(
    'trial range validates bounds, previews pairs and continues original selection',
    (tester) async {
      final chapters = [
        _chapter('North', 5),
        _chapter('South', 2, selected: false),
      ];
      final controller = _Controller(chapters);
      TrialRange? selected;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            translationDashboardProvider.overrideWith((ref) => controller),
            appStringsProvider.overrideWithValue(
              const AppStrings(UiLanguage.english),
            ),
            trialTranslatorProvider.overrideWithValue(({
              required inputPath,
              required config,
              required chapters,
              required cancelToken,
              confirmedStyleProfile,
              range,
              onProgress,
            }) async {
              selected = range;
              return (
                pairs: [
                  (
                    chapter: 'North',
                    number: 1,
                    source: 'Source sample',
                    translation: 'Translated sample',
                    degraded: false,
                    unreviewed: false,
                  ),
                ],
                cached: 0,
                apiUsage: <String, Object>{
                  'requests': 1,
                  'usageReportedRequests': 1,
                  'promptTokens': 20,
                  'completionTokens': 10,
                  'chargedTokensEstimate': 30,
                },
                cacheWriteFailed: false,
              );
            }),
          ],
          child: const MaterialApp(
            home: Scaffold(body: TrialTranslationButton()),
          ),
        ),
      );
      expect(find.textContaining('Charges may apply'), findsOneWidget);
      await tester.tap(find.text('Choose trial range'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '4');
      await tester.pump();
      expect(find.textContaining('Enter an ordered range'), findsOneWidget);
      await tester.tap(find.text('Whole chapter (5)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Run trial (5)'));
      await tester.pumpAndSettle();
      expect(selected?.count, 5);
      expect(find.textContaining('USD 0.0002'), findsOneWidget);
      expect(find.text('Source sample'), findsOneWidget);
      expect(find.text('Translated sample'), findsOneWidget);
      expect(controller.starts, 0);
      await tester.tap(find.text('Continue with selected chapters'));
      await tester.pumpAndSettle();
      expect(controller.starts, 1);
      expect(controller.received, same(chapters));
    },
  );
}

class _Controller extends TranslationDashboardController {
  _Controller(List<InspectedChapter> chapters)
    : super(repository: _Repository()) {
    state = state.copyWith(
      config: _config.copyWith(
        prices: {
          _config.pricingKey: const ModelPricing(
            currency: 'USD',
            input: 5,
            output: 10,
          ),
        },
      ),
      inputPath: 'book.epub',
      inspectedChapters: chapters,
    );
  }
  int starts = 0;
  List<InspectedChapter>? received;
  @override
  Future<bool> startTranslation({
    bool logRetryContinuation = false,
    bool retryReviewOnce = false,
  }) async {
    starts++;
    received = state.inspectedChapters;
    return true;
  }
}

class _Repository implements TranslationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected repository call');
}

class _Client extends TranslationApiClient {
  final adapter = _Adapter();
  @override
  Dio buildDio(TranslationConfig config) =>
      super.buildDio(config)..httpClientAdapter = adapter;
}

class _Adapter implements HttpClientAdapter {
  final requests = <String>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final messages = (options.data as Map)['messages'] as List;
    final request = (messages.last as Map)['content'] as String;
    requests.add(request);
    final payload = jsonDecode(request) as Map;
    final reply = {
      'blocks': [
        for (final b
            in (payload['blocks'] as List).cast<Map<dynamic, dynamic>>())
          {'id': b['id'], 'html': '<p>第一天下起了雨。</p>'},
      ],
    };
    return ResponseBody.fromString(
      jsonEncode({
        'choices': [
          {
            'message': {'content': jsonEncode(reply)},
            'finish_reason': 'stop',
          },
        ],
        'usage': {'total_tokens': 20},
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
