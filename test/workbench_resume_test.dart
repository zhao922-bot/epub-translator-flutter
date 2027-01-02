import 'package:epub_translator_flutter/features/jobs/application/jobs_provider.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/model_pricing.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/presentation/pages/translation_dashboard_page.dart';
import 'package:epub_translator_flutter/features/translation/presentation/widgets/translation_preflight.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'bug_audit_round3_regression_test.dart' as fixture;

class _Settings extends SettingsStore {
  @override
  Future<TranslationConfig> load() async => TranslationConfig.defaults();
}

void main() {
  late fixture.RetryProbeRepository repo;
  late TranslationDashboardController controller;
  late List<List<String>> checked;
  const en = AppStrings(UiLanguage.english);
  Future<void> mount(
    WidgetTester tester, {
    List<String>? paths = const ['OPS/second.xhtml'],
    TranslationJobStatus status = TranslationJobStatus.running,
    bool style = false,
  }) async {
    checked = [];
    repo = fixture.RetryProbeRepository();
    final job = TranslationJob(
      id: 'recover',
      inputPath: 'old.epub',
      outputPath: 'out',
      status: status,
      phase: TranslationJobPhase.translation,
      progress: 0,
      totalBlocks: 1,
      completedBlocks: 0,
      selectedChapterPaths: paths,
    );
    controller = TranslationDashboardController(
      repository: repo,
      historyStore: fixture.SeedHistory(job),
    );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(
        uiLanguage: UiLanguage.chinese,
        apiKey: 'test',
        styleProfileEnabled: style,
        prices: {
          TranslationConfig.defaults().pricingKey: const ModelPricing(
            currency: 'USD',
            input: 1,
            output: 2,
          ),
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          translationDashboardProvider.overrideWith((ref) => controller),
          appStringsProvider.overrideWithValue(en),
          settingsStoreProvider.overrideWithValue(_Settings()),
          cacheCheckProvider.overrideWithValue(({
            required cacheStore,
            required inputPath,
            required chapters,
            required config,
            confirmedStyleProfile,
          }) async {
            checked.add(chapters.map((c) => c.path).toList());
            return 1;
          }),
        ],
        child: const MaterialApp(
          home: Scaffold(body: TranslationDashboardPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'restart offers local verification even with a zero checkpoint, without a paid retry',
    (tester) async {
      await mount(tester);
      expect(find.text('Last task interrupted'), findsOneWidget);
      expect(find.textContaining('Last record: 0 / 1'), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TranslationDashboardPage)),
      );
      expect(
        container.read(jobsProvider).single.errorMessage,
        en.jobInterruptedOnRestart,
      );
      expect(checked, isEmpty);
      await tester.tap(find.byKey(const ValueKey('verify-interrupted-job')));
      await tester.pumpAndSettle();
      expect(checked, [
        ['OPS/second.xhtml'],
      ]);
      expect(find.textContaining('Estimated reuse 1 / 1'), findsOneWidget);
      expect(find.byKey(const ValueKey('cache-adjusted-cost')), findsOneWidget);
      expect(find.text('Ready to resume translation'), findsOneWidget);
      expect(controller.state.job?.status, TranslationJobStatus.inspected);
      expect(repo.styleRequests, 0);
      expect(repo.selections, isEmpty);
      controller.selectChapterPaths({});
      await tester.pumpAndSettle();
      expect(find.textContaining('Estimated reuse'), findsNothing);
      expect(find.byKey(const ValueKey('cache-adjusted-cost')), findsNothing);
    },
  );
  testWidgets(
    'unknown translation selection must be reviewed before cache preflight',
    (tester) async {
      await mount(tester, paths: null, style: true);
      await tester.tap(find.byKey(const ValueKey('verify-interrupted-job')));
      await tester.pumpAndSettle();
      expect(checked, isEmpty);
      expect(find.text(en.logRetrySelectionUnknown), findsWidgets);
      expect(controller.state.requiresStyleProfileConfirmation, isTrue);
      expect(repo.styleRequests, 0);
      expect(repo.selections, isEmpty);
    },
  );
  testWidgets('resume and new inspections never compete for the same book', (
    tester,
  ) async {
    await mount(tester, style: true);
    controller.setInputPath('old.epub');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('verify-interrupted-job')),
      findsOneWidget,
    );
    expect(find.text('Inspect locally only'), findsNothing);
    expect(find.text('Ready to inspect'), findsNothing);
    expect(find.text('Inspect and analyze style (API)'), findsNothing);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('verify-interrupted-job')), findsNothing);
    expect(find.text('Inspect locally only'), findsOneWidget);
    expect(repo.styleRequests, 0);
    expect(checked, isEmpty);
  });

  testWidgets('completed histories do not prompt to resume', (tester) async {
    await mount(tester, status: TranslationJobStatus.completed);
    expect(find.byKey(const ValueKey('verify-interrupted-job')), findsNothing);
    expect(repo.selections, isEmpty);
  });
}
