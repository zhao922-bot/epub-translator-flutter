import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dashboard_fixtures.dart';

void main() {
  test('inspection alone does not mark exportable output ready', () async {
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          historyStore: MemoryJobHistoryStore(),
        );
    controller.setInputPath('C:\\Books\\book.epub');

    await controller.startInspection();

    expect(controller.state.job?.status, TranslationJobStatus.inspected);
    expect(controller.state.job?.hasExportableEpub, isFalse);
  });

  test('does not retry completed history items', () async {
    final SuccessfulInspectionRepository repository =
        SuccessfulInspectionRepository();
    final MemoryJobHistoryStore historyStore = MemoryJobHistoryStore(
      initial: const <TranslationJob>[
        TranslationJob(
          id: 'completed-job',
          inputPath: 'C:\\Books\\done.epub',
          outputPath: 'C:\\Translated\\done_translated.epub',
          status: TranslationJobStatus.completed,
          progress: 1,
        ),
      ],
    );
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          historyStore: historyStore,
        );
    await Future<void>.delayed(Duration.zero);

    await controller.retryJob('completed-job');

    expect(repository.startCount, 0);
    expect(controller.state.logs.last, contains('Only failed or cancelled'));
  });

  test('preserves a warning result and records its warning log', () async {
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: WarningTranslationRepository(),
          historyStore: MemoryJobHistoryStore(),
        );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
    );
    controller.setInputPath('C:\\Books\\book.epub');

    await controller.startInspection();
    await controller.startTranslation();

    expect(
      controller.state.job?.status,
      TranslationJobStatus.completedWithWarnings,
    );
    expect(controller.state.job?.degradedBlockCount, 1);
    expect(controller.state.jobHistory.first.degradedBlockCount, 1);
    expect(
      controller.state.logs,
      contains(
        'Translation completed with 1 blocks retaining fallback content.',
      ),
    );
  });

  test(
    'translates a selected zero-block run without style confirmation',
    () async {
      final ZeroBlockStyleRepository repository = ZeroBlockStyleRepository();
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: MemoryJobHistoryStore(),
          );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: true),
      );
      controller.setInputPath('C:\\Books\\image-only.epub');

      await controller.startInspection();
      expect(controller.state.requiresStyleProfileConfirmation, isTrue);
      await controller.startTranslation();

      expect(repository.translateCount, 1);
      expect(controller.state.job?.status, TranslationJobStatus.completed);
      expect(controller.state.job?.totalBlocks, 0);
    },
  );

  test(
    'empty regeneration preserves an existing profile and auto-confirms generic style',
    () async {
      final repository = SuccessfulInspectionRepository();
      final controller = TranslationDashboardController(
        repository: repository,
        historyStore: MemoryJobHistoryStore(),
      );
      addTearDown(controller.dispose);
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: true),
      );
      await Future<void>.delayed(Duration.zero);
      controller.setInputPath('book.epub');
      await controller.startInspection(generateStyle: false);
      const previous = TranslationStyleProfile(
        primaryGenre: 'Literary fiction',
        tone: 'Measured',
      );
      controller.state = controller.state.copyWith(
        styleProfile: previous,
        styleProfileConfirmed: true,
      );
      await controller.generateStyleProfile();
      expect(controller.state.styleProfile, previous);
      // Empty profile means "generic translation style" and is auto-confirmed
      // (user-authorized m2 behavior change); the existing profile content is
      // still preserved, not overwritten with the empty result.
      expect(controller.state.styleProfileConfirmed, isTrue);
      expect(controller.state.isGeneratingStyleProfile, isFalse);
      expect(
        controller.state.logs.last,
        contains('existing profile was preserved'),
      );
    },
  );

  test('retries completed-with-warnings history items', () async {
    final SuccessfulInspectionRepository repository =
        SuccessfulInspectionRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(
            initial: const <TranslationJob>[
              TranslationJob(
                id: 'warning-job',
                selectedChapterPaths: ['chapter.xhtml'],
                inputPath: 'C:\\Books\\partial.epub',
                outputPath: 'C:\\Translated\\partial_translated.epub',
                status: TranslationJobStatus.completedWithWarnings,
                phase: TranslationJobPhase.translation,
                progress: 1,
                completedBlocks: 10,
                totalBlocks: 10,
                degradedBlockCount: 2,
                styleProfileEnabled: false,
              ),
            ],
          ),
        );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
    );
    await Future<void>.delayed(Duration.zero);

    await controller.retryJob('warning-job');

    expect(repository.startCount, 1);
    expect(repository.translateCount, 1);
    expect(controller.state.logs, isNot(contains('Only failed or cancelled')));
    // The run really started, so the "continuing" log is accurate here.
    expect(
      controller.state.logs,
      contains('Inspection ready. Continuing with translation for the retry.'),
    );
  });

  test(
    'retry does not claim to continue translation when style confirmation blocks it',
    () async {
      final SuccessfulInspectionRepository repository =
          SuccessfulInspectionRepository();
      // A non-empty generated profile stays unconfirmed, so the style gate
      // really blocks translation (an empty profile would auto-confirm).
      repository.generatedStyleProfile = const TranslationStyleProfile(
        primaryGenre: 'Literary fiction',
      );
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: MemoryJobHistoryStore(
              initial: const <TranslationJob>[
                TranslationJob(
                  id: 'failed-unconfirmed-style',
                  selectedChapterPaths: ['chapter.xhtml'],
                  inputPath: 'unconfirmed.epub',
                  outputPath: 'unconfirmed-out',
                  status: TranslationJobStatus.failed,
                  phase: TranslationJobPhase.translation,
                  progress: 0.2,
                  currentChapter: 'Translation failed',
                  completedBlocks: 2,
                  totalBlocks: 10,
                  styleProfileEnabled: true,
                  styleProfileConfirmed: false,
                ),
              ],
            ),
          );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: true),
      );
      await Future<void>.delayed(Duration.zero);

      await controller.retryJob('failed-unconfirmed-style');

      // Inspection ran, but translation never started: the style gate stopped
      // it, so the "continuing" log must not appear. The gate's own
      // "confirm style profile" log covers the situation instead.
      expect(repository.startCount, 1);
      expect(repository.translateCount, 0);
      expect(
        controller.state.logs,
        isNot(
          contains(
            'Inspection ready. Continuing with translation for the retry.',
          ),
        ),
      );
      expect(
        controller.state.logs,
        contains(
          'Confirm the book style profile before starting full-book translation.',
        ),
      );
    },
  );

  test('handles an all-degraded result as a retryable failure', () async {
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: AllDegradedTranslationRepository(),
          historyStore: MemoryJobHistoryStore(),
        );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
    );
    controller.setInputPath('C:\\Books\\book.epub');

    await controller.startInspection();
    await controller.startTranslation();

    expect(controller.state.job?.status, TranslationJobStatus.failed);
    expect(controller.state.job?.hasExportableEpub, isFalse);
    expect(controller.state.job?.degradedBlockCount, 2);
    expect(controller.state.actionableError, isNotNull);
    expect(
      controller.state.logs.last,
      contains('Every selected text block fell back'),
    );
    expect(
      controller.state.logs,
      isNot(
        contains(
          'Translation complete. Use Open EPUB to view the output file.',
        ),
      ),
    );
  });

  test('manual EPUB change clears recovery action from the old run', () async {
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: FailingTranslationRepository(),
          historyStore: MemoryJobHistoryStore(),
        );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
    );
    controller.setInputPath('C:\\Books\\old.epub');
    await controller.startInspection();
    await controller.startTranslation();
    expect(controller.state.actionableError, isNotNull);

    controller.setInputPath('C:\\Books\\new.epub');

    expect(controller.state.job, isNull);
    expect(controller.state.actionableError, isNull);
  });

  test('redacts API keys from translation failure logs', () async {
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: FailingTranslationRepository(),
          historyStore: MemoryJobHistoryStore(),
        );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(apiKey: 'sk-config-secret'),
    );
    controller.setInputPath('C:\\Books\\book.epub');

    await controller.startInspection();
    controller.confirmStyleProfile();
    await controller.startTranslation();

    final String lastLog = controller.state.logs.last;
    expect(lastLog, contains('[redacted]'));
    expect(lastLog, isNot(contains('sk-live-secret')));
    expect(lastLog, isNot(contains('sk-query-secret')));
    expect(lastLog, isNot(contains('sk-config-secret')));
    expect(controller.state.job?.errorMessage, lastLog.substring(20));
    expect(
      controller.state.jobHistory.single.errorMessage,
      lastLog.substring(20),
    );
  });

  test(
    'sanitizes API keys before recording failure errorMessage and history',
    () async {
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: FailingTranslationRepository(),
            historyStore: MemoryJobHistoryStore(),
          );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(
          apiKey: 'sk-config-secret-ABCDEFGH',
        ),
      );
      controller.setInputPath('C:\\Books\\book.epub');

      await controller.startInspection();
      controller.confirmStyleProfile();
      await controller.startTranslation();

      final String? errorMessage = controller.state.job?.errorMessage;
      expect(errorMessage, isNotNull);
      expect(errorMessage, contains('[redacted]'));
      expect(errorMessage, isNot(contains('sk-live-secret')));
      expect(errorMessage, isNot(contains('sk-query-secret')));
      expect(errorMessage, isNot(contains('sk-config-secret-ABCDEFGH')));
      expect(errorMessage, isNot(contains('Bearer sk-')));
      expect(controller.state.jobHistory.single.errorMessage, errorMessage);
      // UI logs must also only show the sanitized form.
      expect(
        controller.state.logs.any(
          (String line) =>
              line.contains('sk-live-secret') ||
              line.contains('sk-query-secret') ||
              line.contains('sk-config-secret-ABCDEFGH'),
        ),
        isFalse,
      );
    },
  );
}
