import 'package:epub_translator_flutter/features/jobs/presentation/pages/jobs_page.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'bug_audit_round3_regression_test.dart' as fixture;

void main() {
  for (final status in [
    TranslationJobStatus.failed,
    TranslationJobStatus.cancelled,
  ]) {
    testWidgets('Jobs keeps an interrupted inspection local ($status)', (
      tester,
    ) async {
      final repository = fixture.RetryProbeRepository();
      final saved = TranslationJob(
        id: 'local-inspection',
        inputPath: 'book.epub',
        outputPath: 'out',
        status: status,
        phase: TranslationJobPhase.inspection,
        progress: 0.3,
        totalBlocks: 5,
      );
      final controller = TranslationDashboardController(
        repository: repository,
        historyStore: fixture.SeedHistory(saved),
        windowsPathObserverOverride: (_) async {},
      );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(
          apiKey: 'example',
          styleProfileEnabled: true,
        ),
      );
      const strings = AppStrings(UiLanguage.english);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appStringsProvider.overrideWithValue(strings),
            translationDashboardProvider.overrideWith((ref) => controller),
          ],
          child: const MaterialApp(home: Scaffold(body: JobsPage())),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip(strings.retryJob));
      await tester.pumpAndSettle();

      expect(controller.state.job?.status, TranslationJobStatus.inspected);
      expect(controller.state.inspectedChapters, hasLength(2));
      expect(repository.styleRequests, 0);
      expect(repository.selections, isEmpty);
      expect(controller.state.requiresStyleProfileConfirmation, isTrue);

      // An explicit analysis remains available after local inspection.
      await controller.generateStyleProfile();
      await tester.pumpAndSettle();
      expect(repository.styleRequests, 1);
    });
  }
}
