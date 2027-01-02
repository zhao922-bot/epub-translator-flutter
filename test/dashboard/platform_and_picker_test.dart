import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/session_path_store.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:epub_translator_flutter/shared/platform/native_platform_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dashboard_fixtures.dart';

void main() {
  group('Windows path observations (drag-drop / manual entry)', () {
    test('picker flow does not double-fire observations; drop and manual entry '
        'do fire', () async {
      final List<String> observed = <String>[];
      int pickerCalls = 0;
      // Explicit return type: an untyped closure would infer Future<String>
      // here, and Future.timeout's onTimeout (() => null) then fails its
      // runtime type check against T=String.
      Future<String?> pickEpub({
        void Function(WindowsPathNotice)? onWindowsNotice,
      }) async {
        pickerCalls += 1;
        // Simulate the bridge firing the OneDrive notice while the
        // dialog was open.
        onWindowsNotice?.call(WindowsPathNotice.oneDrivePlaceholder);
        return r'C:\Users\me\OneDrive\book.epub';
      }

      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: BlockingRepository(),
            historyStore: MemoryJobHistoryStore(),
            epubPickerOverride: pickEpub,
            windowsPathObserverOverride: (String path) async {
              observed.add(path);
            },
          );

      await controller.pickInputPath();
      expect(pickerCalls, 1);
      // The picker's own notice was logged exactly once; the redundant
      // _acceptInputPath observation was skipped for the picker flow.
      expect(observed, isEmpty);
      const AppStrings strings = AppStrings(UiLanguage.english);
      expect(
        controller.state.logs
            .where((String line) => line == strings.logOneDrivePlaceholderHint)
            .length,
        1,
      );

      // Drag-drop bypasses the dialog hook: the observation must fire.
      final bool dropped = await controller.importDroppedEpubPath(
        r'D:\drop\book.epub',
      );
      expect(dropped, isTrue);
      expect(observed, <String>[r'D:\drop\book.epub']);

      // Manual entry also bypasses the dialog hook (fire-and-forget).
      controller.setInputPath(r'D:\manual\book.epub');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(observed, <String>[r'D:\drop\book.epub', r'D:\manual\book.epub']);
    });

    test('restored session paths run the Windows path observations', () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'session_paths_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final File inputFile = File('${temp.path}/book.epub')
        ..writeAsStringSync('fake-epub');
      final File sessionFile = File('${temp.path}/session.json');
      // jsonEncode, not string interpolation: on Windows the paths contain
      // backslashes, which are invalid unescaped inside a JSON string and
      // would make SessionPathStore.load() silently return empty paths.
      await sessionFile.writeAsString(
        jsonEncode(<String, String>{
          'inputPath': inputFile.path,
          'outputDirectory': '${temp.path}/out',
        }),
      );
      final List<String> observed = <String>[];
      TranslationDashboardController(
        repository: SuccessfulInspectionRepository(),
        historyStore: MemoryJobHistoryStore(),
        pathStore: SessionPathStore(fileProvider: () async => sessionFile),
        windowsPathObserverOverride: (String path) async {
          observed.add(path);
        },
      );
      // _loadSessionPaths is fire-and-forget from the constructor.
      for (int i = 0; i < 100 && observed.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(observed, <String>[inputFile.path, '${temp.path}/out']);
    });
  });

  group('picker re-entrancy guard', () {
    test('rapid double taps open only one file picker dialog', () async {
      final List<Completer<String?>> gates = <Completer<String?>>[];
      int pickerCalls = 0;
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: BlockingRepository(),
            historyStore: MemoryJobHistoryStore(),
            epubPickerOverride: ({onWindowsNotice}) {
              pickerCalls += 1;
              final Completer<String?> gate = Completer<String?>();
              gates.add(gate);
              return gate.future;
            },
          );

      final Future<void> first = controller.pickInputPath();
      await Future<void>.delayed(Duration.zero);
      // Second tap while the first dialog is still open: ignored instead of
      // stacking a second WinForms dialog behind the first.
      await controller.pickInputPath();
      expect(pickerCalls, 1);

      gates.single.complete(r'C:\Books\book.epub');
      await first;
      expect(controller.state.inputPath, r'C:\Books\book.epub');

      // The guard is cleared: a later pick works again.
      final Future<void> second = controller.pickInputPath();
      await Future<void>.delayed(Duration.zero);
      expect(pickerCalls, 2);
      gates.last.complete(null);
      await second;
    });

    test('rapid double taps open only one directory picker dialog', () async {
      final List<Completer<String?>> gates = <Completer<String?>>[];
      int dirCalls = 0;
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: BlockingRepository(),
            historyStore: MemoryJobHistoryStore(),
            directoryPickerOverride: ({onWindowsNotice}) {
              dirCalls += 1;
              final Completer<String?> gate = Completer<String?>();
              gates.add(gate);
              return gate.future;
            },
          );

      final Future<void> first = controller.pickOutputDirectory();
      await Future<void>.delayed(Duration.zero);
      await controller.pickOutputDirectory();
      expect(dirCalls, 1);

      gates.single.complete(r'D:\out');
      await first;
      expect(controller.state.outputDirectory, r'D:\out');
    });

    test('file and directory pickers share the guard', () async {
      // A file dialog open (possibly behind the app window) also blocks a
      // directory dialog: the two pickers must never overlap.
      final Completer<String?> fileGate = Completer<String?>();
      int dirCalls = 0;
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: BlockingRepository(),
            historyStore: MemoryJobHistoryStore(),
            epubPickerOverride: ({onWindowsNotice}) => fileGate.future,
            directoryPickerOverride: ({onWindowsNotice}) async {
              dirCalls += 1;
              return null;
            },
          );

      final Future<void> first = controller.pickInputPath();
      await Future<void>.delayed(Duration.zero);
      await controller.pickOutputDirectory();
      expect(dirCalls, 0);

      fileGate.complete(null);
      await first;
    });
  });

  test(
    'restored interrupted jobs show a localized message but keep the English retry sentinel',
    () async {
      final MemoryJobHistoryStore historyStore = MemoryJobHistoryStore(
        initial: const <TranslationJob>[
          TranslationJob(
            id: 'interrupted-job',
            inputPath: 'book.epub',
            outputPath: 'book_translated.epub',
            status: TranslationJobStatus.running,
            phase: TranslationJobPhase.translation,
            progress: 0.4,
          ),
        ],
      );
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: SuccessfulInspectionRepository(),
            historyStore: historyStore,
          );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(uiLanguage: UiLanguage.chinese),
      );
      await Future<void>.delayed(Duration.zero);

      final TranslationJob restored = controller.state.jobHistory.single;
      expect(restored.status, TranslationJobStatus.cancelled);
      expect(restored.errorMessage, '应用在上次任务完成前已关闭。');
      expect(
        restored.currentChapter,
        const AppStrings(UiLanguage.chinese).jobStatusTranslationInterrupted,
        reason:
            'the interrupted title is localized; the retry heuristic '
            'reads phase, not the display string',
      );
    },
  );

  test(
    'a stale instance does not resurrect history cleared by another instance',
    () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'history_tombstone_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final File historyFile = File('${temp.path}/job-history.json');
      JobHistoryStore fileStore() =>
          JobHistoryStore(historyFileProvider: () async => historyFile);

      TranslationJob staleJob() => const TranslationJob(
        id: 'stale-job',
        inputPath: 'book.epub',
        outputPath: 'book_translated.epub',
        status: TranslationJobStatus.completed,
        progress: 1,
      );

      // Instance B starts first with an empty history.
      final TranslationDashboardController controllerB =
          TranslationDashboardController(
            repository: SuccessfulInspectionRepository(),
            historyStore: fileStore(),
          );
      await Future<void>.delayed(Duration.zero);

      // Instance A clears the history afterwards.
      final TranslationDashboardController controllerA =
          TranslationDashboardController(
            repository: SuccessfulInspectionRepository(),
            historyStore: fileStore(),
          );
      await Future<void>.delayed(Duration.zero);
      await controllerA.clearJobHistory();

      // Wait for A's chained save to land the tombstone.
      int tombstone = 0;
      for (int i = 0; i < 100 && tombstone == 0; i++) {
        tombstone = (await fileStore().loadWithTombstone()).clearedAt;
        if (tombstone == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
      expect(tombstone, greaterThan(0));

      // B still holds a stale job in memory and tries to persist it.
      controllerB.state = controllerB.state.copyWith(
        jobHistory: <TranslationJob>[staleJob()],
      );
      await controllerB.debugPersistJobHistoryNow();

      final after = await fileStore().loadWithTombstone();
      expect(
        after.jobs,
        isEmpty,
        reason: 'a stale instance must not resurrect cleared history',
      );

      // Regression: the old guard only skipped that one write, so the next
      // persistence pass (progress tick, run end) wrote the stale entries
      // back. Adopting the tombstone now drops them from B's memory, so a
      // second persist must keep the file empty too.
      await controllerB.debugPersistJobHistoryNow();
      final afterSecond = await fileStore().loadWithTombstone();
      expect(afterSecond.jobs, isEmpty);
      expect(controllerB.state.jobHistory, isEmpty);

      // A fresh instance that saw the tombstone can persist new history.
      final TranslationDashboardController controllerC =
          TranslationDashboardController(
            repository: SuccessfulInspectionRepository(),
            historyStore: fileStore(),
          );
      await Future<void>.delayed(Duration.zero);
      controllerC.state = controllerC.state.copyWith(
        jobHistory: <TranslationJob>[staleJob()],
      );
      await controllerC.debugPersistJobHistoryNow();

      final resumed = await fileStore().loadWithTombstone();
      expect(resumed.jobs.single.id, 'stale-job');
    },
  );

  test('SAVE_NO_SPACE maps to the localized not-enough-space notice', () {
    TranslationDashboardController controllerFor(UiLanguage language) {
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: SuccessfulInspectionRepository(),
          );
      controller.syncSettings(
        TranslationConfig.defaults().copyWith(uiLanguage: language),
      );
      return controller;
    }

    // The raw English text the native side throws; the log line must be
    // the localized notice, never this string.
    final PlatformException noSpace = PlatformException(
      code: 'SAVE_NO_SPACE',
      message: 'Not enough free space to save this EPUB to Downloads.',
    );

    final TranslationDashboardController english = controllerFor(
      UiLanguage.english,
    );
    expect(
      english.debugSaveErrorLogLine(noSpace),
      const AppStrings(UiLanguage.english).logNotEnoughSpace,
    );
    expect(
      english.debugSaveErrorLogLine(noSpace),
      isNot(contains('Not enough free space to save this EPUB')),
    );

    final TranslationDashboardController chinese = controllerFor(
      UiLanguage.chinese,
    );
    expect(
      chinese.debugSaveErrorLogLine(noSpace),
      const AppStrings(UiLanguage.chinese).logNotEnoughSpace,
    );

    // The sibling branches stay intact: a generic error keeps its safe
    // text, and a Dart-side timeout points at the background continuation.
    expect(
      english.debugSaveErrorLogLine(StateError('disk blew up')),
      contains('disk blew up'),
    );
    expect(
      english.debugSaveErrorLogLine(StateError('Save to Downloads timed out.')),
      const AppStrings(UiLanguage.english).saveTimeoutContinuesBackground,
    );
  });
}
