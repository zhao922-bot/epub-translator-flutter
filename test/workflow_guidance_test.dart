import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/model_pricing.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/presentation/pages/translation_dashboard_page.dart';
import 'package:epub_translator_flutter/features/translation/presentation/widgets/translation_preflight.dart';
import 'package:epub_translator_flutter/features/translation/presentation/widgets/trial_translation_button.dart';
import 'package:epub_translator_flutter/features/translation/presentation/workbench_strings.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _strings = AppStrings(UiLanguage.english);
const _chapter = InspectedChapter(
  path: 'one.xhtml',
  title: 'One',
  body: 'One.',
  originalHtml: '<p>One.</p>',
  blocks: [
    ExtractedBlock(
      id: 'p1',
      tagName: 'p',
      sourceHtml: '<p>One.</p>',
      sourceText: 'One.',
    ),
  ],
  category: ChapterCategory.content,
  recommendedForTranslation: true,
  includeInTranslation: true,
);
const _interrupted = TranslationJob(
  id: 'interrupted',
  inputPath: 'book.epub',
  outputPath: '',
  status: TranslationJobStatus.cancelled,
  phase: TranslationJobPhase.translation,
  totalBlocks: 1,
  completedBlocks: 1,
  progress: 1,
);

class _NoRequests implements TranslationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected repository call');
}

class _Settings extends SettingsStore {
  @override
  Future<TranslationConfig> load() async => TranslationConfig.defaults();
}

class _Controller extends TranslationDashboardController {
  _Controller(TranslationDashboardState seed)
    : super(repository: _NoRequests()) {
    state = seed;
  }

  final inspections = <bool>[];
  int translations = 0;

  @override
  Future<void> startInspection({
    TranslationStyleProfile? preservedStyleProfile,
    List<String>? chapterSelection,
    bool generateStyle = true,
    bool preserveResumeHint = false,
    String? preservedJobId,
    Map<String, Object>? preservedApiUsage,
  }) async {
    inspections.add(generateStyle);
  }

  @override
  Future<bool> startTranslation({
    bool logRetryContinuation = false,
    bool retryReviewOnce = false,
  }) async {
    translations++;
    return true;
  }
}

Future<_Controller> _mount(
  WidgetTester tester, {
  InspectedChapter? chapter,
  bool configured = true,
  bool styleEnabled = true,
  TranslationJob? job,
}) async {
  final controller = _Controller(
    TranslationDashboardState.initial().copyWith(
      inputPath: 'book.epub',
      outputDirectory: 'output',
      config: TranslationConfig.defaults().copyWith(
        apiKey: configured ? 'example' : '  ',
        styleProfileEnabled: styleEnabled,
      ),
      inspectedChapters: [?chapter],
      job: job,
    ),
  );
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(body: TranslationDashboardPage()),
      ),
      for (final route in ['/preview', '/settings'])
        GoRoute(
          path: route,
          builder: (_, state) => Scaffold(body: Text(state.uri.toString())),
        ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(_Settings()),
        cacheCheckProvider.overrideWithValue(
          ({
            required cacheStore,
            required inputPath,
            required chapters,
            required config,
            confirmedStyleProfile,
          }) async => chapters.single.blocks.length,
        ),
        appStringsProvider.overrideWithValue(_strings),
        translationDashboardProvider.overrideWith((ref) => controller),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.text(text);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'preflight updates estimated fees and drops stale cache counts after a trial',
    (tester) async {
      final controller = await _mount(
        tester,
        chapter: _chapter,
        styleEnabled: false,
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TranslationDashboardPage)),
        listen: false,
      );
      final config = container.read(translationDashboardProvider).config;
      controller.syncSettings(
        config.copyWith(
          prices: {
            config.pricingKey: const ModelPricing(
              currency: 'CNY',
              input: 1,
              output: 3,
            ),
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Try first 1 block'), findsOneWidget);
      expect(
        find.textContaining('Rough cost at current rates CNY'),
        findsOneWidget,
      );
      await _tap(tester, 'Check local cache');
      expect(find.textContaining('Estimated reuse 1 / 1'), findsOneWidget);
      container.read(trialRevisionProvider.notifier).state++;
      await tester.pumpAndSettle();
      expect(find.textContaining('Estimated reuse'), findsNothing);
      controller.syncSettings(config);
      await tester.pumpAndSettle();
      await _tap(tester, 'Set model prices to estimate cost');
      expect(find.text('/settings'), findsOneWidget);
      expect(controller.translations, 0);
    },
  );

  testWidgets(
    'inspection discloses API charges and offers an explicit local path',
    (tester) async {
      final controller = await _mount(tester);
      expect(find.textContaining('may incur charges'), findsOneWidget);
      await _tap(tester, 'Inspect locally only');
      await _tap(tester, 'Inspect and analyze style (API)');
      expect(controller.inspections, [false, true]);
    },
  );

  testWidgets(
    'missing credentials leave local inspection available and link to settings',
    (tester) async {
      final controller = await _mount(tester, configured: false);
      await _tap(tester, _strings.inspectEpub);
      expect(controller.inspections, [false]);
      await _tap(tester, 'Set up API');
      expect(find.text('/settings'), findsOneWidget);
    },
  );

  testWidgets('empty chapter selection opens the unfiltered preview', (
    tester,
  ) async {
    final controller = await _mount(
      tester,
      chapter: _chapter.copyWith(includeInTranslation: false),
    );
    await _tap(tester, 'Choose chapters');
    expect(find.text('/preview'), findsOneWidget);
    expect(controller.inspections, isEmpty);
  });

  testWidgets(
    'pending style action scrolls to manual review without API credentials',
    (tester) async {
      final controller = await _mount(
        tester,
        chapter: _chapter,
        configured: false,
      );
      await _tap(tester, 'Review book style');
      expect(
        find.text(_strings.styleProfileSectionTitle).hitTestable(),
        findsOneWidget,
      );
      expect(controller.inspections, isEmpty);
      expect(controller.translations, 0);
    },
  );

  testWidgets(
    'zero-block selections can proceed locally without a style or API',
    (tester) async {
      final controller = await _mount(
        tester,
        chapter: _chapter.copyWith(blocks: const []),
        configured: false,
      );
      expect(find.text('Set up API'), findsNothing);
      expect(find.text('Review book style'), findsNothing);
      final translate = find.widgetWithText(
        FilledButton,
        _strings.translateSelected,
      );
      await tester.ensureVisible(translate);
      await tester.tap(translate);
      await tester.pumpAndSettle();
      expect(controller.translations, 1);
    },
  );

  testWidgets('a resumable translation continues without re-inspection', (
    tester,
  ) async {
    final controller = await _mount(
      tester,
      chapter: _chapter,
      styleEnabled: false,
      job: _interrupted,
    );
    await _tap(tester, 'Continue translation');
    expect(controller.inspections, isEmpty);
    expect(controller.translations, 1);
  });

  testWidgets('API setup prompt keeps cache restoration available', (
    tester,
  ) async {
    final controller = await _mount(
      tester,
      chapter: _chapter,
      configured: false,
      styleEnabled: false,
      job: _interrupted,
    );
    expect(find.widgetWithText(FilledButton, 'Set up API'), findsOneWidget);
    await _tap(tester, 'Continue translation');
    expect(controller.translations, 1);
  });

  testWidgets(
    'manual re-inspection stays local when style analysis is enabled',
    (tester) async {
      final controller = await _mount(tester, chapter: _chapter);
      await _tap(tester, 'Re-inspect locally');
      expect(controller.inspections, [false]);
    },
  );

  testWidgets('warning preview opens the warning filter', (tester) async {
    await _mount(
      tester,
      chapter: _chapter,
      styleEnabled: false,
      job: _interrupted.copyWith(
        outputPath: 'output/book.epub',
        status: TranslationJobStatus.completedWithWarnings,
        degradedBlockCount: 1,
      ),
    );
    await _tap(tester, _strings.previewTranslationWarnings);
    expect(find.text('/preview?warnings=1'), findsOneWidget);
  });
}
