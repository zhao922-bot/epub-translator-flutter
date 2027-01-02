import 'dart:async';
import 'dart:io';

import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspection_result.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dashboard_fixtures.dart';

void main() {
  test(
    'accepts a dropped EPUB path and infers the output directory',
    testOn: 'windows',
    () async {
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: SuccessfulInspectionRepository(),
            historyStore: MemoryJobHistoryStore(),
          );

      await controller.importDroppedEpubPath('C:\\Books\\dropped.epub');

      expect(controller.state.inputPath, 'C:\\Books\\dropped.epub');
      expect(controller.state.outputDirectory, 'C:\\Books');
      expect(controller.state.inspectedChapters, isEmpty);
      expect(controller.state.job, isNull);
      expect(controller.state.logs.last, contains('Dropped EPUB'));
    },
  );

  test('EPUB import does not override a newer output directory edit', () async {
    final RecordingSessionPathStore pathStore = RecordingSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );

    final Future<bool> importing = controller.importDroppedEpubPath(
      'C:\\Books\\new.epub',
    );
    controller.setOutputDirectory('C:\\ChosenOutput');
    expect(await importing, isTrue);
    await Future<void>.delayed(Duration.zero);

    expect(controller.state.inputPath, 'C:\\Books\\new.epub');
    expect(controller.state.outputDirectory, 'C:\\ChosenOutput');
    expect(pathStore.saves.last.outputDirectory, 'C:\\ChosenOutput');
  });

  test('pending EPUB import cannot replace a newer manual EPUB edit', () async {
    final RecordingSessionPathStore pathStore = RecordingSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );

    final Future<bool> importing = controller.importDroppedEpubPath(
      'C:\\Books\\dropped.epub',
    );
    controller.setInputPath('C:\\Books\\manual.epub');
    expect(await importing, isFalse);
    await Future<void>.delayed(Duration.zero);

    expect(controller.state.inputPath, 'C:\\Books\\manual.epub');
    expect(pathStore.saves.last.inputPath, 'C:\\Books\\manual.epub');
  });

  test('pending EPUB import cannot clear an inspection that started', () async {
    final Completer<String> delayedOutputDirectory = Completer<String>();
    final BlockingRepository repository = BlockingRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          defaultOutputDirectoryResolver: (String? inputPath) =>
              inputPath == 'C:\\Books\\new.epub'
              ? delayedOutputDirectory.future
              : Future<String>.value('C:\\Books'),
        );
    controller.setInputPath('C:\\Books\\old.epub');

    final Future<bool> importing = controller.importDroppedEpubPath(
      'C:\\Books\\new.epub',
    );
    final Future<void> inspection = controller.startInspection();
    await Future<void>.delayed(Duration.zero);
    expect(controller.state.isRunActive, isTrue);

    delayedOutputDirectory.complete('C:\\Books');
    expect(await importing, isFalse);
    expect(controller.state.inputPath, 'C:\\Books\\old.epub');
    expect(controller.state.job?.status, TranslationJobStatus.running);

    repository.inspectionCompleter.complete(
      const InspectionResult(
        job: TranslationJob(
          id: 'running-job',
          inputPath: 'C:\\Books\\old.epub',
          outputPath: 'C:\\Books',
          status: TranslationJobStatus.inspected,
          progress: 1,
        ),
        chapters: <InspectedChapter>[],
      ),
    );
    await inspection;
  });

  test(
    'rejects dropped non-EPUB files without changing the input path',
    () async {
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: SuccessfulInspectionRepository(),
            historyStore: MemoryJobHistoryStore(),
          );
      controller.setInputPath('C:\\Books\\original.epub');

      await controller.importDroppedEpubPath('C:\\Books\\notes.txt');

      expect(controller.state.inputPath, 'C:\\Books\\original.epub');
      expect(controller.state.logs.last, contains('.epub'));
    },
  );

  test('active runs reject result-affecting dashboard changes', () async {
    final BlockingRepository repository = BlockingRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(repository: repository);
    controller.setInputPath('C:\\Books\\book.epub');

    final Future<void> run = controller.startInspection();
    await Future<void>.delayed(Duration.zero);
    expect(controller.state.isRunActive, isTrue);

    controller.setTargetLanguage('Japanese');
    controller.setBilingual(true);

    expect(controller.state.config.targetLanguage, 'Chinese');
    expect(controller.state.config.bilingual, isFalse);

    repository.inspectionCompleter.complete(
      InspectionResult(
        job: const TranslationJob(
          id: 'done',
          inputPath: 'C:\\Books\\book.epub',
          outputPath: 'C:\\Books',
          status: TranslationJobStatus.inspected,
          progress: 1,
        ),
        chapters: const <InspectedChapter>[],
      ),
    );
    await run;
  });

  test('waits for persisted settings before starting inspection', () async {
    final Completer<void> settingsReady = Completer<void>();
    final SuccessfulInspectionRepository repository =
        SuccessfulInspectionRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          settingsReady: () => settingsReady.future,
        );
    controller.setInputPath('C:\\Books\\book.epub');

    final Future<void> run = controller.startInspection();
    await Future<void>.delayed(Duration.zero);
    expect(repository.startCount, 0);

    settingsReady.complete();
    await run;

    expect(repository.startCount, 1);
  });

  test('inspection does not mix an old output with a new EPUB path', () async {
    final Completer<void> lookupStarted = Completer<void>();
    final Completer<String> oldOutputDirectory = Completer<String>();
    final SuccessfulInspectionRepository repository =
        SuccessfulInspectionRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          defaultOutputDirectoryResolver: (String? inputPath) {
            lookupStarted.complete();
            return oldOutputDirectory.future;
          },
        );
    controller.setInputPath('C:\\OldBook\\old.epub');

    final Future<void> inspection = controller.startInspection();
    await lookupStarted.future;
    controller.setInputPath('C:\\NewBook\\new.epub');
    oldOutputDirectory.complete('C:\\OldBook');
    await inspection;

    expect(repository.startCount, 0);
    expect(controller.state.inputPath, 'C:\\NewBook\\new.epub');
    expect(controller.state.job, isNull);
  });

  test('inspection keeps a newer output directory edit', () async {
    final Completer<void> lookupStarted = Completer<void>();
    final Completer<String> inferredOutputDirectory = Completer<String>();
    final SuccessfulInspectionRepository repository =
        SuccessfulInspectionRepository();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: repository,
          defaultOutputDirectoryResolver: (String? inputPath) {
            lookupStarted.complete();
            return inferredOutputDirectory.future;
          },
        );
    controller.setInputPath('C:\\Books\\book.epub');

    final Future<void> inspection = controller.startInspection();
    await lookupStarted.future;
    controller.setOutputDirectory('C:\\ChosenOutput');
    inferredOutputDirectory.complete('C:\\Books');
    await inspection;

    expect(repository.lastOutputDirectory, 'C:\\ChosenOutput');
    expect(controller.state.outputDirectory, 'C:\\ChosenOutput');
  });

  test(
    'regenerates style when the saved task used a different style mode',
    () async {
      final SuccessfulInspectionRepository repository =
          SuccessfulInspectionRepository();
      final MemoryJobHistoryStore historyStore = MemoryJobHistoryStore(
        initial: const <TranslationJob>[
          TranslationJob(
            id: 'style-disabled-job',
            selectedChapterPaths: ['chapter.xhtml'],
            inputPath: 'C:\\Books\\book.epub',
            outputPath: 'C:\\Books',
            status: TranslationJobStatus.failed,
            phase: TranslationJobPhase.translation,
            progress: 0.3,
            totalBlocks: 10,
            styleProfile: TranslationStyleProfile.empty,
            styleProfileConfirmed: true,
            styleProfileEnabled: false,
          ),
        ],
      );
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: historyStore,
          );
      await Future<void>.delayed(Duration.zero);

      await controller.retryJob('style-disabled-job');

      expect(repository.styleGenerateCount, 1);
      // The fake returns an empty profile, which auto-confirms as generic
      // style (user-authorized m2 behavior change), so translation proceeds
      // without waiting for manual confirmation.
      expect(repository.translateCount, 1);
      expect(controller.state.styleProfileConfirmed, isTrue);
    },
  );

  test('late session restore cannot overwrite a new user path', () async {
    final ControlledSessionPathStore pathStore = ControlledSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );

    controller.setInputPath('C:\\Books\\new.epub');
    pathStore.loadCompleter.complete((
      inputPath: 'C:\\Books\\old.epub',
      outputDirectory: 'C:\\OldOutput',
    ));
    await Future<void>.delayed(Duration.zero);

    expect(controller.state.inputPath, 'C:\\Books\\new.epub');
    expect(controller.state.outputDirectory, isNot('C:\\OldOutput'));
  });

  test('late session restore cannot overwrite a retried job path', () async {
    final ControlledSessionPathStore pathStore = ControlledSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          historyStore: MemoryJobHistoryStore(
            initial: const <TranslationJob>[
              TranslationJob(
                id: 'retry-old-job',
                selectedChapterPaths: ['chapter.xhtml'],
                inputPath: 'C:\\Books\\retry.epub',
                outputPath: 'C:\\RetryOutput',
                status: TranslationJobStatus.failed,
                phase: TranslationJobPhase.inspection,
                progress: 0,
              ),
            ],
          ),
          pathStore: pathStore,
        );
    await Future<void>.delayed(Duration.zero);

    await controller.retryJob('retry-old-job');
    pathStore.loadCompleter.complete((
      inputPath: 'C:\\Books\\stale.epub',
      outputDirectory: 'C:\\StaleOutput',
    ));
    await Future<void>.delayed(Duration.zero);

    expect(controller.state.inputPath, 'C:\\Books\\retry.epub');
    expect(controller.state.outputDirectory, 'C:\\RetryOutput');
  });

  test('session restore skips an EPUB path that no longer exists', () async {
    final ControlledSessionPathStore pathStore = ControlledSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );
    final String sep = Platform.pathSeparator;
    final String missingEpub =
        '${Directory.systemTemp.path}${sep}epub-translator-missing-test${sep}gone.epub';
    final String missingDir =
        '${Directory.systemTemp.path}${sep}epub-translator-missing-test${sep}out';

    pathStore.loadCompleter.complete((
      inputPath: missingEpub,
      outputDirectory: missingDir,
    ));
    // The restore chain includes a real File.exists() stat call, which needs
    // actual event-loop turns; two zero-duration delays starve under load.
    await Future<void>.delayed(const Duration(milliseconds: 100));

    // The dead EPUB path is not restored and no "restored" log is emitted...
    expect(controller.state.inputPath, isEmpty);
    expect(
      controller.state.logs.where(
        (String log) => log.startsWith('Restored last EPUB'),
      ),
      isEmpty,
    );
    // ...but the output directory is restored as-is; translation creates it
    // when missing.
    expect(controller.state.outputDirectory, missingDir);
    expect(
      controller.state.logs.any(
        (String log) => log.startsWith('Restored last output directory'),
      ),
      isTrue,
    );
  });

  test('session restore keeps an EPUB path that still exists', () async {
    final Directory tempDir = await Directory.systemTemp.createTemp(
      'epub_translator_session_',
    );
    addTearDown(() => tempDir.delete(recursive: true));
    final File book = File('${tempDir.path}${Platform.pathSeparator}book.epub');
    await book.writeAsString('fake epub');

    final ControlledSessionPathStore pathStore = ControlledSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );

    pathStore.loadCompleter.complete((
      inputPath: book.path,
      outputDirectory: tempDir.path,
    ));
    // The restore chain includes a real File.exists() stat call, which needs
    // actual event-loop turns; two zero-duration delays starve under load.
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(controller.state.inputPath, book.path);
    expect(controller.state.logs, contains('Restored last EPUB: book.epub'));
  });

  test('manual EPUB path is remembered without starting inspection', () async {
    final RecordingSessionPathStore pathStore = RecordingSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );

    controller.setInputPath('C:\\Books\\manual.epub');
    await Future<void>.delayed(Duration.zero);

    expect(pathStore.saves, isNotEmpty);
    expect(pathStore.saves.last.inputPath, 'C:\\Books\\manual.epub');
  });

  test('manual output directory is remembered without inspection', () async {
    final RecordingSessionPathStore pathStore = RecordingSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );

    controller.setOutputDirectory('C:\\Output');
    await Future<void>.delayed(Duration.zero);

    expect(pathStore.saves, isNotEmpty);
    expect(pathStore.saves.last.outputDirectory, 'C:\\Output');
  });

  test('rapid manual edits coalesce queued session writes', () async {
    final DelayedSessionPathStore pathStore = DelayedSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );

    controller.setInputPath('C:\\Books\\a');
    await Future<void>.delayed(Duration.zero);
    controller.setInputPath('C:\\Books\\ab');
    controller.setInputPath('C:\\Books\\abc.epub');
    pathStore.releaseFirstWrite.complete();
    await pathStore.firstWriteFinished.future;
    await pathStore.secondWriteFinished.future;
    await Future<void>.delayed(Duration.zero);

    expect(pathStore.writeCount, 2);
    expect(pathStore.savedInputPath, 'C:\\Books\\abc.epub');
  });

  test('older session save cannot overwrite a newer EPUB selection', () async {
    final DelayedSessionPathStore pathStore = DelayedSessionPathStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );

    await controller.importDroppedEpubPath('C:\\Books\\first.epub');
    await controller.importDroppedEpubPath('C:\\Books\\second.epub');
    pathStore.releaseFirstWrite.complete();
    await pathStore.firstWriteFinished.future;
    await pathStore.secondWriteFinished.future;

    expect(pathStore.savedInputPath, 'C:\\Books\\second.epub');
  });

  test('failed session save does not block a newer EPUB selection', () async {
    final DelayedSessionPathStore pathStore = DelayedSessionPathStore(
      failFirstWrite: true,
    );
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          pathStore: pathStore,
        );

    await controller.importDroppedEpubPath('C:\\Books\\first.epub');
    await controller.importDroppedEpubPath('C:\\Books\\second.epub');
    pathStore.releaseFirstWrite.complete();
    await pathStore.firstWriteFinished.future;
    await pathStore.secondWriteFinished.future;

    expect(pathStore.savedInputPath, 'C:\\Books\\second.epub');
  });

  test('clearing history wins over a late startup history load', () async {
    final ControlledHistoryStore historyStore = ControlledHistoryStore();
    final TranslationDashboardController controller =
        TranslationDashboardController(
          repository: SuccessfulInspectionRepository(),
          historyStore: historyStore,
        );

    // clearJobHistory awaits the tombstone write, but the write is chained
    // behind the still-pending startup load: complete the load first, then
    // await the clear.
    final Future<bool> clear = controller.clearJobHistory();
    historyStore.loadCompleter.complete(const <TranslationJob>[
      TranslationJob(
        id: 'old-job',
        inputPath: 'old.epub',
        outputPath: '',
        status: TranslationJobStatus.failed,
        progress: 0,
      ),
    ]);
    await clear;
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(controller.state.jobHistory, isEmpty);
    expect(historyStore.saved, isEmpty);
  });

  test(
    'cancelling during style profile generation leaves the inspected job untouched',
    () async {
      // Regression test: requestCancel during style-profile generation used
      // to stamp the finished inspection job's currentChapter with
      // 'Cancellation requested'. The profile coroutine handles the cancel
      // itself, so the job must be left alone.
      final BlockingStyleProfileRepository repository =
          BlockingStyleProfileRepository();
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: repository,
            historyStore: MemoryJobHistoryStore(),
          );
      controller.setInputPath('C:\\\\Books\\\\book.epub');

      // startInspection auto-starts style-profile generation (config default
      // has styleProfileEnabled: true), which blocks on profileCompleter.
      final Future<void> inspection = controller.startInspection();
      repository.inspectionCompleter.complete(
        const InspectionResult(
          job: TranslationJob(
            id: 'inspection-job',
            inputPath: 'C:\\\\Books\\\\book.epub',
            outputPath: 'C:\\\\Books',
            status: TranslationJobStatus.inspected,
            progress: 1,
          ),
          chapters: <InspectedChapter>[
            InspectedChapter(
              path: 'Text/ch1.xhtml',
              title: 'Chapter 1',
              body: 'body',
              originalHtml: '<p>body</p>',
              blocks: <ExtractedBlock>[],
              category: ChapterCategory.content,
              recommendedForTranslation: true,
              includeInTranslation: true,
            ),
          ],
        ),
      );

      // Wait until the profile coroutine has actually started.
      for (
        int i = 0;
        i < 200 && !controller.state.isGeneratingStyleProfile;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.state.isGeneratingStyleProfile, isTrue);
      expect(controller.state.job?.status, TranslationJobStatus.inspected);

      await controller.requestCancel();
      repository.profileCompleter.complete(TranslationStyleProfile.empty);
      await inspection;

      expect(controller.state.job?.status, TranslationJobStatus.inspected);
      expect(
        controller.state.job?.currentChapter,
        isNot('Cancellation requested'),
      );
      expect(controller.state.isGeneratingStyleProfile, isFalse);
      expect(repository.cancelCount, 1);
    },
  );
}
