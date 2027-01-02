import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dashboard_fixtures.dart';

void main() {
  test('creates a run estimate after EPUB inspection', () async {
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          historyStore: MemoryJobHistoryStore(),
        );
    controller.setInputPath('C:\\Books\\book.epub');

    await controller.startInspection();

    expect(controller.state.runEstimate?.selectedChapters, 1);
    expect(controller.state.runEstimate?.totalBlocks, 1);
    expect(controller.state.runEstimate?.estimatedApiBatches, 1);
  });

  test('persists completed jobs into history', () async {
    final MemoryJobHistoryStore historyStore = MemoryJobHistoryStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          historyStore: historyStore,
        );
    controller.setInputPath('C:\\Books\\book.epub');

    await controller.startInspection();
    await Future<void>.delayed(Duration.zero);

    expect(historyStore.saved, hasLength(1));
    expect(historyStore.saved.single.id, 'job-1');
  });

  test('loads persisted job history on startup', () async {
    final MemoryJobHistoryStore historyStore = MemoryJobHistoryStore(
      initial: const <TranslationJob>[
        TranslationJob(
          id: 'saved-job',
          inputPath: 'C:\\Books\\old.epub',
          outputPath: 'C:\\Books\\old_translated.epub',
          status: TranslationJobStatus.completed,
          progress: 1,
        ),
      ],
    );

    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          historyStore: historyStore,
        );
    await Future<void>.delayed(Duration.zero);

    expect(controller.state.jobHistory, hasLength(1));
    expect(controller.state.jobHistory.single.id, 'saved-job');
  });

  test(
    'restores an unfinished translation as resumable with its style',
    () async {
      const TranslationStyleProfile profile = TranslationStyleProfile(
        primaryGenre: 'history',
        confidence: TranslationStyleConfidence.high,
      );
      final MemoryJobHistoryStore historyStore = MemoryJobHistoryStore(
        initial: const <TranslationJob>[
          TranslationJob(
            id: 'interrupted-job',
            inputPath: 'C:\\Books\\old.epub',
            outputPath: 'C:\\Books\\old_translated.epub',
            status: TranslationJobStatus.running,
            phase: TranslationJobPhase.translation,
            progress: 0.4,
            completedBlocks: 4,
            totalBlocks: 10,
            styleProfile: profile,
            styleProfileConfirmed: true,
            styleProfileEnabled: true,
          ),
        ],
      );
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: SuccessfulInspectionRepository(),
            historyStore: historyStore,
          );

      await Future<void>.delayed(Duration.zero);

      final TranslationJob restored = controller.state.jobHistory.single;
      expect(restored.status, TranslationJobStatus.cancelled);
      expect(restored.phase, TranslationJobPhase.translation);
      expect(restored.styleProfileConfirmed, isTrue);
      expect(restored.styleProfile.sameContentAs(profile), isTrue);
    },
  );

  test(
    'one-off review retry keeps original scope and leaves settings alone',
    () async {
      final repository = SuccessfulInspectionRepository();
      final controller = TranslationDashboardController(
        repository: repository,
        historyStore: MemoryJobHistoryStore(
          initial: const [
            TranslationJob(
              id: 'review-job',
              phase: TranslationJobPhase.translation,
              selectedChapterPaths: ['chapter.xhtml'],
              inputPath: 'book.epub',
              outputPath: 'output.epub',
              qualityReportPath: 'output.epub.quality.json',
              status: TranslationJobStatus.completedWithWarnings,
              progress: 1,
              styleProfile: TranslationStyleProfile(primaryGenre: 'novel'),
              styleProfileConfirmed: true,
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      await Future<void>.delayed(Duration.zero);
      await controller.retryJob('review-job', retryReviewOnce: true);
      expect(repository.translateCount, 1);
      expect(repository.lastTranslationConfig!.semanticQualityCheck, isTrue);
      expect(repository.lastTranslationConfig!.retryIncompleteReviews, isTrue);
      expect(controller.state.config.retryIncompleteReviews, isFalse);
      expect(controller.state.config.semanticQualityCheck, isFalse);
    },
  );

  for (final change in ['none', 'chapters', 'config']) {
    test(
      'review retry survives style confirmation only for original scope ($change)',
      () async {
        final repository = SuccessfulInspectionRepository();
        final controller = TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(
            initial: const [
              TranslationJob(
                id: 'previous',
                phase: TranslationJobPhase.translation,
                selectedChapterPaths: ['chapter.xhtml'],
                inputPath: 'book.epub',
                outputPath: 'out.epub',
                qualityReportPath: 'out.quality.json',
                status: TranslationJobStatus.completed,
                progress: 1,
                styleProfileEnabled: false,
              ),
            ],
          ),
        );
        addTearDown(controller.dispose);
        await Future<void>.delayed(Duration.zero);
        controller.syncSettings(
          controller.state.config.copyWith(styleProfileEnabled: true),
        );
        await controller.retryJob('previous', retryReviewOnce: true);
        expect(repository.styleGenerateCount, 0);
        expect(repository.translateCount, 0);
        expect(controller.state.pendingReviewRetry, isTrue);
        controller.confirmStyleProfile();
        if (change == 'chapters') {
          controller.toggleChapterInclusion('chapter.xhtml', false);
          controller.toggleChapterInclusion('chapter.xhtml', true);
        } else if (change == 'config') {
          controller.syncSettings(
            controller.state.config.copyWith(model: 'different'),
          );
        }
        await controller.startTranslation();
        expect(repository.translateCount, 1);
        expect(
          repository.lastTranslationConfig!.retryIncompleteReviews,
          change == 'none',
        );
        expect(controller.state.pendingReviewRetry, isFalse);
        expect(controller.state.config.retryIncompleteReviews, isFalse);
      },
    );
  }

  test(
    'retries a failed translation by inspecting then translating again',
    testOn: 'windows',
    () async {
      final SuccessfulInspectionRepository repository =
          SuccessfulInspectionRepository();
      final MemoryJobHistoryStore historyStore = MemoryJobHistoryStore(
        initial: const <TranslationJob>[
          TranslationJob(
            id: 'failed-job',
            phase: TranslationJobPhase.translation,
            selectedChapterPaths: ['chapter.xhtml'],
            inputPath: 'C:\\Books\\failed.epub',
            outputPath: 'C:\\Translated',
            status: TranslationJobStatus.failed,
            progress: 0.35,
            currentChapter: 'Translation failed',
            completedBlocks: 2,
            totalBlocks: 10,
            styleProfile: TranslationStyleProfile(
              primaryGenre: 'business nonfiction',
              tone: 'concise',
              confidence: TranslationStyleConfidence.high,
            ),
            styleProfileConfirmed: true,
          ),
        ],
      );
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: historyStore,
          );
      await Future<void>.delayed(Duration.zero);

      await controller.retryJob('failed-job');

      expect(repository.startCount, 1);
      expect(repository.translateCount, 1);
      expect(repository.lastInputPath, 'C:\\Books\\failed.epub');
      expect(repository.lastOutputDirectory, 'C:\\Translated');
      expect(repository.styleGenerateCount, 0);
      expect(
        repository.lastConfirmedStyleProfile?.primaryGenre,
        'business nonfiction',
      );
      expect(controller.state.inputPath, 'C:\\Books\\failed.epub');
      expect(controller.state.outputDirectory, 'C:\\Translated');
      expect(controller.state.job?.status, TranslationJobStatus.completed);
      expect(controller.state.job?.hasExportableEpub, isTrue);
      expect(
        controller.state.logs,
        contains('Retrying failed.epub from history.'),
      );
      expect(
        controller.state.logs,
        contains(
          'Inspection ready. Continuing with translation for the retry.',
        ),
      );
    },
  );

  test(
    'retry starts cache restoration at zero until the scan verifies the checkpoint',
    () async {
      final BlockingTranslationRepository repository =
          BlockingTranslationRepository(blockCount: 1643);
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: MemoryJobHistoryStore(
              initial: const <TranslationJob>[
                TranslationJob(
                  id: 'failed-605',
                  selectedChapterPaths: ['chapter.xhtml'],
                  inputPath: r'C:\Books\book.epub',
                  outputPath: r'C:\Books',
                  status: TranslationJobStatus.failed,
                  phase: TranslationJobPhase.translation,
                  progress: 605 / 1643,
                  currentChapter: 'Translation failed',
                  completedBlocks: 605,
                  totalBlocks: 1643,
                  styleProfile: TranslationStyleProfile(
                    primaryGenre: 'memoir',
                    confidence: TranslationStyleConfidence.high,
                  ),
                  styleProfileConfirmed: true,
                  styleProfileEnabled: true,
                ),
              ],
            ),
          );
      await Future<void>.delayed(Duration.zero);

      final Future<void> retry = controller.retryJob('failed-605');
      await repository.translationStarted.future;

      expect(controller.state.job?.phase, TranslationJobPhase.cacheRestoration);
      // The checkpoint is unverified until the cache scan runs: progress and
      // counters start at zero while resumeCheckpointBlocks keeps the
      // pending figure for the "to verify" UI line.
      expect(controller.state.job?.completedBlocks, 0);
      expect(controller.state.job?.resumeCheckpointBlocks, 605);
      expect(controller.state.job?.progress, 0);

      repository.releaseTranslation.complete();
      await retry;
    },
  );

  test(
    'cache restoration progress bar follows verified blocks, not the stale checkpoint',
    () async {
      final StaleCheckpointProgressRepository repository =
          StaleCheckpointProgressRepository();
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: MemoryJobHistoryStore(),
          );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
      );
      controller.setInputPath(r'C:\\Books\\book.epub');
      await controller.startInspection();

      final Future<void> run = controller.startTranslation();
      await repository.progressEmitted.future;

      expect(controller.state.job?.phase, TranslationJobPhase.cacheRestoration);
      // The repository reported the old checkpoint (0.9 / 9 blocks); the bar
      // must show the verified fraction (3/10) instead.
      expect(controller.state.job?.progress, closeTo(0.3, 0.0001));
      expect(controller.state.job?.cachedBlocks, 3);
      // completedBlocks intentionally keeps the checkpoint during restoration
      // (resume semantics); only the bar is re-based.
      expect(controller.state.job?.completedBlocks, 9);
      expect(controller.state.job?.resumeCheckpointBlocks, 9);

      repository.releaseTranslation.complete();
      await run;
      expect(controller.state.job?.status, TranslationJobStatus.completed);
    },
  );

  test('logs that completed cache restoration made no API requests', () async {
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: CacheProgressRepository(),
          historyStore: MemoryJobHistoryStore(
            initial: const <TranslationJob>[
              TranslationJob(
                id: 'failed-cache',
                selectedChapterPaths: ['chapter.xhtml'],
                inputPath: r'C:\Books\book.epub',
                outputPath: r'C:\Books',
                status: TranslationJobStatus.failed,
                phase: TranslationJobPhase.translation,
                progress: 1,
                currentChapter: 'Translation failed',
                completedBlocks: 1,
                totalBlocks: 1,
                styleProfile: TranslationStyleProfile(
                  primaryGenre: 'memoir',
                  confidence: TranslationStyleConfidence.high,
                ),
                styleProfileConfirmed: true,
                styleProfileEnabled: true,
              ),
            ],
          ),
        );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(uiLanguage: UiLanguage.chinese),
    );
    await Future<void>.delayed(Duration.zero);

    await controller.retryJob('failed-cache');

    expect(
      controller.state.logs,
      contains('已复用全部 1 块；正文缓存恢复未调用 API，书名和复核等后续步骤仍可能产生请求。'),
    );
    expect(controller.state.logs, isNot(contains('已复用全部 1 块，本次未产生 API 请求。')));
  });

  test(
    'direct translation retry preserves the failed job checkpoint',
    () async {
      final FailThenBlockTranslationRepository repository =
          FailThenBlockTranslationRepository();
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: MemoryJobHistoryStore(),
          );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
      );
      controller.setInputPath(r'C:\Books\book.epub');
      await controller.startInspection();
      await controller.startTranslation();
      expect(controller.state.job?.status, TranslationJobStatus.failed);
      expect(controller.state.job?.completedBlocks, 2);
      expect(controller.state.job?.errorMessage, contains('temporary failure'));

      final Future<void> retry = controller.startTranslation();
      await repository.secondTranslationStarted.future;

      expect(controller.state.job?.phase, TranslationJobPhase.cacheRestoration);
      // Counters start at zero while the scan verifies the checkpoint; only
      // resumeCheckpointBlocks keeps the pending figure.
      expect(controller.state.job?.completedBlocks, 0);
      expect(controller.state.job?.resumeCheckpointBlocks, 2);
      expect(controller.state.job?.errorMessage, isNull);
      expect(controller.state.jobHistory.first.errorMessage, isNull);
      expect(controller.state.jobHistory.first.completedBlocks, 0);

      repository.releaseSecondTranslation.complete();
      await retry;
    },
  );

  test(
    'cache restoration cancellation keeps translation resume semantics',
    () async {
      final RestorationCancellationRepository repository =
          RestorationCancellationRepository();
      final MemoryJobHistoryStore historyStore = MemoryJobHistoryStore();
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: historyStore,
          );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
      );
      controller.setInputPath(r'C:\Books\book.epub');
      await controller.startInspection();

      final Future<void> run = controller.startTranslation();
      await repository.restorationStarted.future;

      expect(controller.state.job?.completedBlocks, 6);
      expect(controller.state.job?.id, controller.state.jobHistory.first.id);
      expect(
        controller.state.jobHistory.first.phase,
        TranslationJobPhase.cacheRestoration,
      );
      expect(controller.state.jobHistory.first.completedBlocks, 6);
      expect(controller.state.jobHistory.first.cachedBlocks, 2);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(historyStore.saved.first.completedBlocks, 6);

      await controller.requestCancel();

      expect(
        controller.state.logs,
        contains(
          'Cached progress so far: ~2 blocks. After cancel, press Translate selected to resume.',
        ),
      );
      expect(
        controller.state.logs,
        isNot(
          contains(
            'Cached progress so far: ~6 blocks. After cancel, press Translate selected to resume.',
          ),
        ),
      );

      repository.releaseTranslation.complete();
      await run;

      expect(
        controller.state.actionableError?.actionKind.name,
        'retryTranslation',
      );
      expect(controller.state.job?.canResumeTranslation, isTrue);
    },
  );

  test(
    'cancel keeps the final verified hits inside the UI update window',
    () async {
      final repository = RestorationCancellationRepository();
      final controller = TranslationDashboardController(repository: repository);
      addTearDown(controller.dispose);
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
      );
      controller.setInputPath(r'C:\Books\book.epub');
      await controller.startInspection();
      final run = controller.startTranslation();
      await repository.restorationStarted.future;
      final scanning = controller.state.job!;
      repository.publish!(
        scanning.copyWith(cachedBlocks: 4, cacheScanScannedBlocks: 5),
        'verified',
      );
      await controller.requestCancel();
      repository.publish!(
        scanning.copyWith(cachedBlocks: 5, cacheScanScannedBlocks: 6),
        'late',
      );
      repository.releaseTranslation.complete();
      await run;
      expect(controller.state.job!.cachedBlocks, 4);
      expect(controller.state.jobHistory.first.cachedBlocks, 4);
      expect(controller.state.job!.progress, 0.4);
      expect(controller.state.logs, isNot(contains('late')));
    },
  );

  test('startup restores cache scanning as interrupted translation', () async {
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          historyStore: MemoryJobHistoryStore(
            initial: const <TranslationJob>[
              TranslationJob(
                id: 'interrupted-cache',
                inputPath: r'C:\Books\book.epub',
                outputPath: r'C:\Books',
                status: TranslationJobStatus.running,
                phase: TranslationJobPhase.cacheRestoration,
                progress: 0.6,
                completedBlocks: 6,
                totalBlocks: 10,
                cachedBlocks: 2,
              ),
            ],
          ),
        );
    await Future<void>.delayed(Duration.zero);

    final TranslationJob restored = controller.state.jobHistory.single;
    expect(restored.status, TranslationJobStatus.cancelled);
    expect(
      restored.currentChapter,
      const AppStrings(UiLanguage.english).jobStatusTranslationInterrupted,
    );
    expect(restored.canResumeTranslation, isTrue);
  });
}
