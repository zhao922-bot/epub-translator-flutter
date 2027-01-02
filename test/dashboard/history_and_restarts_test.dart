import 'dart:io';

import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dashboard_fixtures.dart';

void main() {
  test(
    'verified correction settings reach the real translation handoff',
    () async {
      final repository = SuccessfulInspectionRepository(blockCount: 1);
      final controller = TranslationDashboardController(
        repository: repository,
        historyStore: MemoryJobHistoryStore(),
      );
      addTearDown(controller.dispose);
      final enabled = TranslationConfig.defaults().copyWith(
        styleProfileEnabled: false,
        semanticQualityCheck: true,
        autoApplyVerifiedCorrections: true,
        retryIncompleteReviews: true,
        semanticReviewScope: SemanticReviewScope.all,
        maxSemanticReviewRequests: 24,
        maxSemanticReviewTokens: 200000,
      );
      controller.syncSettings(enabled);
      controller.setInputPath('book.epub');
      await controller.startInspection();
      await controller.startTranslation();
      final actual = repository.lastTranslationConfig!;
      expect(actual.semanticQualityCheck, isTrue);
      expect(actual.autoApplyVerifiedCorrections, isTrue);
      expect(actual.retryIncompleteReviews, isTrue);
      expect(actual.semanticReviewScope, SemanticReviewScope.all);
      expect(actual.maxSemanticReviewRequests, 24);
      expect(actual.maxSemanticReviewTokens, 200000);
      controller.syncSettings(
        enabled.copyWith(autoApplyVerifiedCorrections: false),
      );
      expect(controller.state.config.autoApplyVerifiedCorrections, isFalse);
    },
  );
  test(
    'P1-6 queued restart inference stays local before another instance starts it',
    () async {
      final temp = await Directory.systemTemp.createTemp('history_queued_');
      addTearDown(() => temp.delete(recursive: true));
      final store = JobHistoryStore(
        historyFileProvider: () async => File('${temp.path}/history.json'),
      );
      const queued = TranslationJob(
        id: 'queued',
        inputPath: 'book.epub',
        outputPath: 'out',
        status: TranslationJobStatus.queued,
        progress: 0,
        runStartedAt: 10,
        recordRevision: 1,
      );
      await store.save([queued]);
      final b = TranslationDashboardController(
        repository: SuccessfulInspectionRepository(),
        historyStore: store,
      );
      addTearDown(b.dispose);
      await b.debugPersistJobHistoryNow();
      expect((await store.load()).single.status, TranslationJobStatus.queued);
      await store.save([
        queued.copyWith(
          status: TranslationJobStatus.running,
          recordRevision: 2,
        ),
      ]);
      await b.debugPersistJobHistoryNow();
      final saved = (await store.load()).single;
      expect(saved.status, TranslationJobStatus.running);
      expect(saved.recordRevision, 2);
    },
  );
  test(
    'P1-5 twenty stale memory jobs cannot evict another instance newest task',
    () async {
      final temp = await Directory.systemTemp.createTemp('history_newest_');
      addTearDown(() => temp.delete(recursive: true));
      final store = JobHistoryStore(
        historyFileProvider: () async => File('${temp.path}/history.json'),
      );
      final older = List.generate(
        20,
        (i) => TranslationJob(
          id: 'old-$i',
          inputPath: 'book-$i.epub',
          outputPath: 'out',
          status: TranslationJobStatus.completed,
          progress: 1,
          runStartedAt: i + 1,
        ),
      );
      await store.save(older);
      final controller = TranslationDashboardController(
        repository: SuccessfulInspectionRepository(),
        historyStore: store,
      );
      addTearDown(controller.dispose);
      await controller.debugPersistJobHistoryNow();
      const newest = TranslationJob(
        id: 'other-instance-new',
        inputPath: 'new.epub',
        outputPath: 'out',
        status: TranslationJobStatus.completed,
        progress: 1,
        runStartedAt: 100,
      );
      await store.save([newest, ...older.skip(1)]);
      await controller.debugPersistJobHistoryNow();
      final saved = await store.load();
      expect(saved, hasLength(20));
      expect(saved.first.id, newest.id);
      expect(
        saved.map((job) => job.runStartedAt),
        orderedEquals([100, ...List.generate(19, (i) => 20 - i)]),
      );
      expect(saved.any((job) => job.id == 'old-0'), isFalse);
    },
  );

  test(
    'P1-6 second instance never persists inferred cancellation of a live run',
    () async {
      final temp = await Directory.systemTemp.createTemp('history_live_owner_');
      addTearDown(() => temp.delete(recursive: true));
      final store = JobHistoryStore(
        historyFileProvider: () async => File('${temp.path}/history.json'),
      );
      final repository = ProgressThenErrorRepository();
      final a = TranslationDashboardController(
        repository: repository,
        historyStore: store,
      );
      addTearDown(a.dispose);
      a.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
      );
      a.setInputPath('${temp.path}/book.epub');
      a.setOutputDirectory(temp.path);
      await a.startInspection();
      final run = a.startTranslation();
      await repository.started.future;
      await a.debugPersistJobHistoryNow();
      final initial = (await store.load()).first;
      final b = TranslationDashboardController(
        repository: SuccessfulInspectionRepository(),
        historyStore: store,
      );
      addTearDown(b.dispose);
      await b.debugPersistJobHistoryNow();
      expect(b.state.jobHistory.first.status, TranslationJobStatus.cancelled);
      expect((await store.load()).first.status, TranslationJobStatus.running);
      repository.progress(4);
      await a.debugPersistJobHistoryNow();
      final progressed = (await store.load()).first;
      expect(progressed.recordRevision, greaterThan(initial.recordRevision));
      await b.debugPersistJobHistoryNow();
      final retained = (await store.load()).first;
      expect(retained.status, TranslationJobStatus.running);
      expect(retained.completedBlocks, 4);
      expect(retained.recordRevision, progressed.recordRevision);
      repository.release.complete(
        StateError('owner finished with real failure'),
      );
      await run;
      await a.debugPersistJobHistoryNow();
      await b.debugPersistJobHistoryNow();
      expect((await store.load()).first.status, TranslationJobStatus.failed);
    },
  );

  test(
    'P1-1 confirmed Android bin and zip names with epub suffix pass Dart import',
    () async {
      final controller = TranslationDashboardController(
        repository: SuccessfulInspectionRepository(),
      );
      addTearDown(controller.dispose);
      for (final name in ['book.bin.epub', 'book.zip.epub', 'book.epub']) {
        expect(
          await controller.importDroppedEpubPath('/imports/$name'),
          isTrue,
        );
        expect(controller.state.inputPath, '/imports/$name');
      }
    },
  );

  for (final cancelled in [false, true]) {
    test(
      'persisted progress cannot overwrite ${cancelled ? 'cancellation' : 'failure'} on restart',
      () async {
        final temp = await Directory.systemTemp.createTemp('history_terminal_');
        addTearDown(() => temp.delete(recursive: true));
        final store = JobHistoryStore(
          historyFileProvider: () async => File('${temp.path}/history.json'),
        );
        final repository = ProgressThenErrorRepository();
        final controller = TranslationDashboardController(
          repository: repository,
          historyStore: store,
        );
        addTearDown(controller.debugDispose);
        controller.syncSettings(
          TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
        );
        controller.setInputPath('${temp.path}/book.epub');
        controller.setOutputDirectory(temp.path);
        await controller.startInspection();
        final run = controller.startTranslation();
        await repository.started.future;
        await controller.debugPersistJobHistoryNow();
        final running = (await store.load()).first;
        expect(running.status, TranslationJobStatus.running);
        expect(running.runStartedAt, greaterThan(0));
        repository.progress(4);
        repository.release.complete(
          cancelled
              ? const TranslationCancelledException()
              : StateError('original failure'),
        );
        await run;
        await controller.debugPersistJobHistoryNow();
        final terminal = (await store.load()).first;
        expect(
          terminal.status,
          cancelled
              ? TranslationJobStatus.cancelled
              : TranslationJobStatus.failed,
        );
        expect(terminal.completedBlocks, 4);
        expect(terminal.progress, 0.4);
        expect(terminal.recordRevision, greaterThan(running.recordRevision));
        if (!cancelled) {
          expect(terminal.errorMessage, contains('original failure'));
        }
        expect(terminal.outputDirectory, temp.path);
        expect(await File(terminal.outputPath).exists(), isFalse);
        final retryRepository = SuccessfulInspectionRepository();
        final restored = TranslationDashboardController(
          repository: retryRepository,
          historyStore: store,
        );
        addTearDown(restored.debugDispose);
        restored.syncSettings(
          TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
        );
        await restored.debugPersistJobHistoryNow();
        expect(
          restored.state.jobHistory.first.errorMessage,
          terminal.errorMessage,
        );
        expect(restored.state.jobHistory.first.completedBlocks, 4);
        await restored.retryJob(terminal.id);
        expect(retryRepository.lastOutputDirectory, temp.path);
        await restored.debugPersistJobHistoryNow();
        final retried = (await store.load()).first;
        expect(retried.runStartedAt, greaterThan(terminal.runStartedAt));
        // A stale instance saving the older failure must retain the newer run.
        await controller.debugPersistJobHistoryNow();
        expect((await store.load()).first.runStartedAt, retried.runStartedAt);
      },
    );
  }

  test(
    'a new queued round supersedes an old completed disk snapshot',
    () async {
      final temp = await Directory.systemTemp.createTemp('history_round_');
      addTearDown(() => temp.delete(recursive: true));
      final store = JobHistoryStore(
        historyFileProvider: () async => File('${temp.path}/history.json'),
      );
      final repository = FailThenBlockTranslationRepository();
      final controller = TranslationDashboardController(
        repository: repository,
        historyStore: store,
      );
      addTearDown(controller.debugDispose);
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
      );
      controller.setInputPath('${temp.path}/book.epub');
      await controller.startInspection();
      await controller.startTranslation();
      await controller.debugPersistJobHistoryNow();
      final old = (await store.load()).first;
      await store.save([
        old.copyWith(
          status: TranslationJobStatus.completed,
          recordRevision: 999,
        ),
      ]);
      final retry = controller.startTranslation();
      await repository.secondTranslationStarted.future;
      await controller.debugPersistJobHistoryNow();
      final queued = (await store.load()).first;
      expect(queued.status, TranslationJobStatus.queued);
      expect(queued.runStartedAt, greaterThan(old.runStartedAt));
      repository.releaseSecondTranslation.complete();
      await retry;
      await controller.debugPersistJobHistoryNow();
    },
  );

  test(
    'stale interrupted history cannot overwrite a completed disk job',
    () async {
      final temp = await Directory.systemTemp.createTemp('history_conflict_');
      addTearDown(() => temp.delete(recursive: true));
      final store = JobHistoryStore(
        historyFileProvider: () async => File('${temp.path}/history.json'),
      );
      const running = TranslationJob(
        id: 'shared',
        inputPath: 'book.epub',
        outputPath: 'out',
        status: TranslationJobStatus.running,
        phase: TranslationJobPhase.translation,
        progress: 0.3,
      );
      await store.save([running]);
      final controller = TranslationDashboardController(
        repository: SuccessfulInspectionRepository(),
        historyStore: store,
      );
      addTearDown(controller.dispose);
      await controller.debugPersistJobHistoryNow();
      expect(
        controller.state.jobHistory.single.status,
        TranslationJobStatus.cancelled,
      );
      final completed = running.copyWith(
        status: TranslationJobStatus.completed,
        outputPath: 'out/book.epub',
        progress: 1,
        completedBlocks: 10,
      );
      await store.save([completed]);
      await controller.debugPersistJobHistoryNow();
      final saved = (await store.load()).single;
      expect(saved.status, TranslationJobStatus.completed);
      expect(saved.outputPath, 'out/book.epub');
      expect(saved.completedBlocks, 10);
    },
  );

  test(
    'retry resolves actual files and preserves .epub directories and unknown paths',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'retry_epub_directory_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final directory = await Directory(
        '${temp.path}/collection.epub',
      ).create();
      final file = await File(
        '${temp.path}/actual.epub',
      ).writeAsString('output');
      for (final phase in [
        TranslationJobPhase.inspection,
        TranslationJobPhase.translation,
      ]) {
        for (final entry in [
          (output: directory.path, expected: directory.path),
          (
            output: '${temp.path}/missing.epub',
            expected: '${temp.path}/missing.epub',
          ),
          (output: file.path, expected: temp.path),
        ]) {
          final repository = SuccessfulInspectionRepository();
          final controller = TranslationDashboardController(
            repository: repository,
            historyStore: MemoryJobHistoryStore(
              initial: [
                TranslationJob(
                  id: 'directory-job',
                  inputPath: '${temp.path}/book.epub',
                  outputPath: entry.output,
                  status: TranslationJobStatus.cancelled,
                  phase: phase,
                  progress: 0,
                ),
              ],
            ),
          );
          addTearDown(controller.dispose);
          await controller.debugPersistJobHistoryNow();
          await controller.retryJob('directory-job');
          expect(repository.lastOutputDirectory, entry.expected);
        }
      }
    },
  );
  test(
    'clearJobHistory reports failure when the tombstone cannot persist',
    () async {
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: SuccessfulInspectionRepository(),
            historyStore: FailingHistoryStore(
              initial: const <TranslationJob>[
                TranslationJob(
                  id: 'old-job',
                  inputPath: 'old.epub',
                  outputPath: 'out',
                  status: TranslationJobStatus.completed,
                  progress: 1,
                ),
              ],
            ),
          );
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.jobHistory, hasLength(1));

      final bool cleared = await controller.clearJobHistory();

      expect(cleared, isFalse);
      expect(
        controller.state.logs.last,
        const AppStrings(UiLanguage.english).logClearHistoryFailed,
      );
      // The failed write must not poison the persist chain: a later save
      // still goes through.
      expect(controller.state.jobHistory, isEmpty);
    },
  );

  test('inspection failure shows a localized progress title', () async {
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: FailingInspectionRepository(),
          historyStore: MemoryJobHistoryStore(),
        );
    addTearDown(controller.dispose);
    controller.syncSettings(
      TranslationConfig.defaults().copyWith(
        uiLanguage: UiLanguage.chinese,
        styleProfileEnabled: false,
      ),
    );
    controller.setInputPath('book.epub');

    await controller.startInspection();

    expect(controller.state.job?.status, TranslationJobStatus.failed);
    expect(controller.state.logs, contains('inspection read chapter'));
    expect(
      controller.state.job?.currentChapter,
      const AppStrings(UiLanguage.chinese).jobStatusInspectionFailed,
    );
  });

  test(
    'retrying a failed translation-phase job does not depend on the English title',
    () async {
      final SuccessfulInspectionRepository repository =
          SuccessfulInspectionRepository(blockCount: 2);
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: MemoryJobHistoryStore(
              initial: const <TranslationJob>[
                TranslationJob(
                  id: 'failed-cn',
                  selectedChapterPaths: ['chapter.xhtml'],
                  inputPath: 'book.epub',
                  outputPath: 'out',
                  status: TranslationJobStatus.failed,
                  phase: TranslationJobPhase.translation,
                  progress: 0,
                  // Localized title: the old heuristic matched
                  // currentChapter.contains('translation').
                  currentChapter: '翻译失败',
                  completedBlocks: 0,
                  totalBlocks: 0,
                  styleProfile: TranslationStyleProfile(
                    primaryGenre: 'business nonfiction',
                    tone: 'concise',
                    confidence: TranslationStyleConfidence.high,
                  ),
                  styleProfileConfirmed: true,
                ),
              ],
            ),
          );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(
          uiLanguage: UiLanguage.chinese,
          styleProfileEnabled: false,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      await controller.retryJob('failed-cn');

      // The phase (not the display string) identifies the translation run,
      // so retry continues into translation after re-inspection.
      expect(repository.translateCount, 1);
    },
  );

  test('save to downloads does not throw when disposed mid-flight', () async {
    final Directory temp = await Directory.systemTemp.createTemp(
      'save-downloads',
    );
    final File epub = File('${temp.path}${Platform.pathSeparator}book.epub');
    await epub.writeAsBytes(const <int>[0x50, 0x4B, 0x03, 0x04]);
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          historyStore: MemoryJobHistoryStore(),
        );
    controller.syncSettings(TranslationConfig.defaults());
    controller.state = controller.state.copyWith(
      job: TranslationJob(
        id: 'done-job',
        inputPath: 'book.epub',
        outputPath: epub.path,
        status: TranslationJobStatus.completed,
        phase: TranslationJobPhase.translation,
        progress: 1,
      ),
    );

    // The native bridge has no handler in unit tests, so the awaited save
    // fails; disposing mid-flight must not turn that into an unhandled
    // StateError from the post-await state writes.
    final Future<void> save = controller.saveTranslatedEpubToDownloads();
    controller.dispose();
    await save;

    await temp.delete(recursive: true);
  });
}
