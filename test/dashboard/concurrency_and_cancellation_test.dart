import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/actionable_error.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspection_result.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dashboard_fixtures.dart';

void main() {
  test(
    'pause stays active until resumed or cancelled and does not leak',
    () async {
      final repository = BlockingTranslationRepository(blockCount: 1);
      final controller = TranslationDashboardController(
        repository: repository,
        historyStore: MemoryJobHistoryStore(),
      );
      addTearDown(controller.dispose);
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
      );
      controller.setInputPath(r'C:\Books\book.epub');
      await controller.startInspection();
      await controller.setTranslationPaused(true);
      expect(controller.state.isPaused, isFalse);
      final translation = controller.startTranslation();
      await repository.translationStarted.future;
      await controller.setTranslationPaused(true);
      expect(controller.state.isPaused, isTrue);
      expect(controller.state.isRunActive, isTrue);
      expect(await controller.startTranslation(), isFalse);
      await controller.setTranslationPaused(false);
      expect(controller.state.isPaused, isFalse);
      await controller.setTranslationPaused(true);
      await controller.requestCancel();
      expect(controller.state.canPause, isFalse);
      repository.releaseTranslation.complete();
      await translation;
      expect(controller.state.isPaused, isFalse);
      expect(controller.state.canPause, isFalse);
    },
  );

  test('committed translation result wins over a late cancellation', () async {
    final BlockingTranslationRepository repository =
        BlockingTranslationRepository(blockCount: 1);
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(),
        );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
    );
    controller.setInputPath('C:\\Books\\book.epub');
    await controller.startInspection();

    final Future<void> translation = controller.startTranslation();
    await repository.translationStarted.future;
    await controller.requestCancel();
    repository.releaseTranslation.complete();
    await translation;

    expect(controller.state.job?.status, TranslationJobStatus.completed);
    expect(
      controller.state.jobHistory.first.status,
      TranslationJobStatus.completed,
    );
  });

  test('genuine failure during cancellation is reported as failed', () async {
    // Regression: when the user hit cancel at the same moment a real error
    // surfaced, the error was downgraded to "cancelled" and the diagnosis
    // (bad key, timeout, …) was lost.
    final ErrorTranslationRepository repository = ErrorTranslationRepository(
      blockCount: 1,
    );
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(),
        );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
    );
    controller.setInputPath('C:\\Books\\book.epub');
    await controller.startInspection();

    final Future<void> translation = controller.startTranslation();
    await repository.translationStarted.future;
    await controller.requestCancel();
    repository.releaseTranslation.complete(Exception('401 Unauthorized'));
    await translation;

    expect(controller.state.job?.status, TranslationJobStatus.failed);
    expect(controller.state.job?.errorMessage, contains('401'));
  });

  for (final status in [401, 429]) {
    test(
      'translation failure HTTP $status exposes the classified recovery action',
      () async {
        final repository = ErrorTranslationRepository(blockCount: 1);
        final controller = TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(),
        );
        addTearDown(controller.dispose);
        controller.syncSettings(
          TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
        );
        controller.setInputPath('book.epub');
        await controller.startInspection();
        final translation = controller.startTranslation();
        await repository.translationStarted.future;
        final request = RequestOptions(path: '/chat/completions');
        repository.releaseTranslation.complete(
          DioException(
            requestOptions: request,
            response: Response(requestOptions: request, statusCode: status),
          ),
        );
        await translation;
        expect(controller.state.job?.status, TranslationJobStatus.failed);
        expect(
          controller.state.actionableError?.actionKind,
          status == 401
              ? ActionableErrorKind.openSettings
              : ActionableErrorKind.reduceConcurrency,
        );
      },
    );
  }

  test('ignores duplicate inspection requests while a run is active', () async {
    final BlockingRepository repository = BlockingRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(),
        );
    controller.setInputPath('C:\\Books\\book.epub');

    final Future<void> firstRun = controller.startInspection();
    await Future<void>.delayed(Duration.zero);
    await controller.startInspection();

    expect(repository.startCount, 1);
    expect(controller.state.logs.last, contains('already in progress'));

    repository.inspectionCompleter.complete(
      const InspectionResult(
        job: TranslationJob(
          id: 'running-job',
          inputPath: 'C:\\Books\\book.epub',
          outputPath: 'C:\\Books',
          status: TranslationJobStatus.inspected,
          progress: 1,
        ),
        chapters: <InspectedChapter>[],
      ),
    );
    await firstRun;
  });

  test(
    'requestCancel keeps the run active until the repository stops',
    () async {
      final BlockingRepository repository = BlockingRepository();
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: MemoryJobHistoryStore(),
          );
      controller.setInputPath('C:\\Books\\book.epub');

      final Future<void> run = controller.startInspection();
      await Future<void>.delayed(Duration.zero);

      await controller.requestCancel();

      expect(repository.cancelCount, 1);
      expect(repository.cancelledJobId, 'running-job');
      expect(controller.state.job?.status, TranslationJobStatus.running);
      expect(controller.state.isRunActive, isTrue);
      expect(controller.state.logs.last, contains('Cancellation requested'));

      repository.inspectionCompleter.complete(
        const InspectionResult(
          job: TranslationJob(
            id: 'running-job',
            inputPath: 'C:\\Books\\book.epub',
            outputPath: 'C:\\Books',
            status: TranslationJobStatus.inspected,
            progress: 1,
          ),
          chapters: <InspectedChapter>[],
        ),
      );
      await run;

      expect(controller.state.job?.status, TranslationJobStatus.cancelled);
      expect(controller.state.isRunActive, isFalse);
    },
  );

  test('late cancellation response cannot revive a finished run', () async {
    final DelayedCancelRepository repository = DelayedCancelRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(),
        );
    controller.setInputPath('C:\\Books\\book.epub');

    final Future<void> run = controller.startInspection();
    await Future<void>.delayed(Duration.zero);
    final Future<void> cancellation = controller.requestCancel();

    repository.inspectionCompleter.complete(
      const InspectionResult(
        job: TranslationJob(
          id: 'running-job',
          inputPath: 'C:\\Books\\book.epub',
          outputPath: 'C:\\Books',
          status: TranslationJobStatus.inspected,
          progress: 1,
        ),
        chapters: <InspectedChapter>[],
      ),
    );
    await run;
    expect(controller.state.job?.status, TranslationJobStatus.cancelled);

    repository.releaseCancellation.complete();
    await cancellation;
    expect(controller.state.job?.status, TranslationJobStatus.cancelled);
    expect(controller.state.isRunActive, isFalse);
  });

  test('cancellation shows a localized progress title', () async {
    final BlockingRepository repository = BlockingRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(),
        );
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(
        uiLanguage: UiLanguage.chinese,
        styleProfileEnabled: false,
      ),
    );
    controller.setInputPath('C:\\\\Books\\\\book.epub');

    final Future<void> run = controller.startInspection();
    await Future<void>.delayed(Duration.zero);
    final Future<void> cancellation = controller.requestCancel();
    repository.inspectionCompleter.complete(
      const InspectionResult(
        job: TranslationJob(
          id: 'running-job',
          inputPath: 'C:\\\\Books\\\\book.epub',
          outputPath: 'C:\\\\Books',
          status: TranslationJobStatus.inspected,
          progress: 1,
        ),
        chapters: <InspectedChapter>[],
      ),
    );
    await run;
    await cancellation;

    expect(controller.state.job?.status, TranslationJobStatus.cancelled);
    expect(controller.state.job?.currentChapter, '已取消');
    expect(controller.state.logs.last, '任务已取消。');
  });

  test('old cancellation response cannot overwrite a retried run', () async {
    final DelayedCancelRepository repository = DelayedCancelRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(),
        );
    controller.setInputPath('C:\\Books\\book.epub');

    final Future<void> firstRun = controller.startInspection();
    await Future<void>.delayed(Duration.zero);
    final Future<void> firstCancellation = controller.requestCancel();
    repository.inspectionCompleter.complete(
      const InspectionResult(
        job: TranslationJob(
          id: 'running-job',
          inputPath: 'C:\\Books\\book.epub',
          outputPath: 'C:\\Books',
          status: TranslationJobStatus.inspected,
          progress: 1,
        ),
        chapters: <InspectedChapter>[],
      ),
    );
    await firstRun;

    final Future<void> secondRun = controller.startInspection();
    await Future<void>.delayed(Duration.zero);
    expect(controller.state.job?.progress, 0.7);
    final Future<void> secondCancellation = controller.requestCancel();

    repository.releaseCancellation.complete();
    await firstCancellation;
    expect(controller.state.job?.progress, 0.7);
    expect(controller.state.job?.currentChapter, 'Scanning again');

    repository.releaseSecondCancellation.complete();
    await secondCancellation;
    repository.secondInspectionCompleter.complete(
      const InspectionResult(
        job: TranslationJob(
          id: 'running-job',
          inputPath: 'C:\\Books\\book.epub',
          outputPath: 'C:\\Books',
          status: TranslationJobStatus.inspected,
          progress: 1,
        ),
        chapters: <InspectedChapter>[],
      ),
    );
    await secondRun;
  });

  test('blocks new inspection while cancellation is still pending', () async {
    final BlockingRepository repository = BlockingRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          historyStore: MemoryJobHistoryStore(),
        );
    controller.setInputPath('C:\\Books\\book.epub');

    final Future<void> run = controller.startInspection();
    await Future<void>.delayed(Duration.zero);

    await controller.requestCancel();
    await controller.startInspection();

    expect(repository.startCount, 1);
    expect(controller.state.logs.last, contains('already in progress'));

    repository.inspectionCompleter.complete(
      const InspectionResult(
        job: TranslationJob(
          id: 'running-job',
          inputPath: 'C:\\Books\\book.epub',
          outputPath: 'C:\\Books',
          status: TranslationJobStatus.inspected,
          progress: 1,
        ),
        chapters: <InspectedChapter>[],
      ),
    );
    await run;
  });
}
