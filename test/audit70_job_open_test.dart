import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:epub_translator_flutter/features/jobs/presentation/pages/jobs_page.dart';
import 'package:epub_translator_flutter/features/translation/presentation/pages/translation_dashboard_page.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';

class _NoRequests implements TranslationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected repository call');
}

class _Settings extends SettingsStore {
  @override
  Future<TranslationConfig> load() async =>
      TranslationConfig.defaults().copyWith(uiLanguage: UiLanguage.english);
  @override
  Future<void> save(
    TranslationConfig config, {
    Set<SettingsSecretSlot>? explicitSecretMutations,
  }) async {}
}

class _ObservedController extends TranslationDashboardController {
  _ObservedController(String missing, {Completer<String?>? save})
    : super(
        repository: _NoRequests(),
        downloadWriter: ({required sourcePath, required displayName}) async =>
            save == null ? 'Downloads/first (1).epub' : await save.future,
      ) {
    state = TranslationDashboardState.initial().copyWith(
      config: TranslationConfig.defaults().copyWith(
        uiLanguage: UiLanguage.english,
      ),
      jobHistory: [
        TranslationJob(
          id: 'audit-missing-output',
          inputPath: 'Book.epub',
          outputPath: missing,
          status: TranslationJobStatus.completed,
          phase: TranslationJobPhase.translation,
          progress: 1,
        ),
      ],
    );
  }
  final done = Completer<void>();
  @override
  Future<String?> openJobOutput(String id) async {
    try {
      return await super.openJobOutput(id);
    } finally {
      done.complete();
    }
  }
}

void main() {
  test('a replaced EPUB cannot be saved or shared from history', () async {
    final dir = await Directory.systemTemp.createTemp('folio-changed-');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File(
      '${dir.path}/book.epub',
    ).writeAsString('other edition');
    final c = _ObservedController(file.path);
    addTearDown(c.dispose);
    final job = TranslationJob.fromJson({
      ...c.state.jobHistory.first.toJson(),
      'outputSha256': 'a' * 64,
    });
    c.state = c.state.copyWith(job: job, jobHistory: [job]);
    await c.saveTranslatedEpubToDownloads();
    expect(c.state.savedDownload, isNull);
    expect(c.state.outputError?.message, contains('changed'));
    expect(await c.openJobOutput(job.id), contains('changed'));
  });
  test(
    'a late save does not mark a different translation as downloaded',
    () async {
      final temp = Directory.systemTemp.createTempSync('folio-save-race-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final path = File('${temp.path}/one.epub')..writeAsStringSync('test');
      final save = Completer<String?>();
      final c = _ObservedController(path.path, save: save);
      addTearDown(c.dispose);
      final job = c.state.jobHistory.first;
      c.state = c.state.copyWith(job: job);
      final pending = c.saveTranslatedEpubToDownloads();
      c.state = c.state.copyWith(job: job.copyWith(runStartedAt: 123));
      save.complete('Downloads/one.epub');
      await pending;
      expect(c.state.savedDownload, isNull);
      expect(c.state.isSaving, isFalse);
    },
  );

  testWidgets(
    'workbench reports missing output beside the result without scrolling',
    (tester) async {
      final c = _ObservedController('missing-dashboard-output.epub');
      c.state = c.state.copyWith(job: c.state.jobHistory.first);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appStringsProvider.overrideWithValue(
              const AppStrings(UiLanguage.english),
            ),
            settingsStoreProvider.overrideWithValue(_Settings()),
            translationDashboardProvider.overrideWith((ref) => c),
          ],
          child: const MaterialApp(
            home: Scaffold(body: TranslationDashboardPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(c.exportTranslatedEpub);
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.textContaining('missing-dashboard-output.epub'),
        ),
        findsOneWidget,
      );
      expect(c.state.job?.status, TranslationJobStatus.completed);
    },
  );

  Future<_ObservedController> completedBook(WidgetTester tester) async {
    final temp = Directory.systemTemp.createTempSync('folio-download-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final path = File('${temp.path}/first.epub')..writeAsStringSync('test');
    final c = _ObservedController(path.path);
    c.state = c.state.copyWith(job: c.state.jobHistory.first);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appStringsProvider.overrideWithValue(
            const AppStrings(UiLanguage.english),
          ),
          settingsStoreProvider.overrideWithValue(_Settings()),
          translationDashboardProvider.overrideWith((ref) => c),
        ],
        child: const MaterialApp(
          home: Scaffold(body: TranslationDashboardPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return c;
  }

  for (final mode in [
    'save',
    'permanent',
    'open',
    'fast retry',
    'other message',
  ]) {
    testWidgets('a new save retires only the stale output notice ($mode)', (
      tester,
    ) async {
      final c = await completedBook(tester);
      if (mode == 'permanent') {
        c.state = c.state.copyWith(
          permissionNoticeId: c.state.permissionNoticeId + 1,
        );
      } else if (mode == 'other message') {
        ScaffoldMessenger.of(
          tester.element(find.byType(TranslationDashboardPage)),
        ).showSnackBar(
          const SnackBar(content: Text('unrelated notice'), persist: true),
        );
      } else {
        c.state = c.state.copyWith(
          outputError: (
            message: 'permission denied',
            missing: mode == 'open',
            saving: mode != 'open',
          ),
        );
      }
      if (mode == 'fast retry') {
        await tester.pump();
      } else {
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);
      }
      await tester.runAsync(c.saveTranslatedEpubToDownloads);
      await tester.pumpAndSettle();
      // The platform write and resulting animation's completion run outside
      // the fake frame clock. Flush them before disposing the messenger.
      await tester.runAsync(() async {});
      expect(
        find.byKey(const ValueKey('open-downloaded-epub')),
        findsOneWidget,
      );
      if (mode == 'other message') {
        expect(find.text('unrelated notice'), findsOneWidget);
      } else {
        expect(find.byType(SnackBar), findsNothing);
      }
    });
  }
  testWidgets('a retired output notice cannot jump ahead of a queued message', (
    tester,
  ) async {
    final c = await completedBook(tester);
    final messenger = ScaffoldMessenger.of(
      tester.element(find.byType(TranslationDashboardPage)),
    );
    messenger.showSnackBar(
      const SnackBar(content: Text('unrelated'), persist: true),
    );
    await tester.pumpAndSettle();
    c.state = c.state.copyWith(
      outputError: (message: 'old error', missing: false, saving: true),
    );
    await tester.pumpAndSettle();
    c.state = c.state.copyWith(job: null);
    await tester.pumpAndSettle();
    expect(find.text('unrelated'), findsOneWidget);
    messenger.hideCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('successful save names the actual copy and offers opening it', (
    tester,
  ) async {
    final c = await completedBook(tester);
    await tester.runAsync(c.saveTranslatedEpubToDownloads);
    await tester.pumpAndSettle();
    expect(find.textContaining('first (1).epub').hitTestable(), findsWidgets);
    expect(
      find.text('first.epub'),
      findsNothing,
      reason: 'Show only the name assigned in Downloads.',
    );
    expect(find.byKey(const ValueKey('open-downloaded-epub')), findsOneWidget);
    expect(find.text('Save another copy'), findsOneWidget);
    c.state = c.state.copyWith(job: null);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('open-downloaded-epub')), findsNothing);
  });
  testWidgets('Jobs page explains why an output can no longer be opened', (
    tester,
  ) async {
    final temp = Directory.systemTemp.createTempSync('audit-missing-output-');
    addTearDown(() => temp.deleteSync(recursive: true));
    late _ObservedController controller;
    const strings = AppStrings(UiLanguage.english);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appStringsProvider.overrideWithValue(strings),
          settingsStoreProvider.overrideWithValue(_Settings()),
          translationDashboardProvider.overrideWith(
            (ref) =>
                controller = _ObservedController('${temp.path}/deleted.epub'),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: JobsPage())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip(strings.openOutput));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(controller.done.isCompleted, isTrue);
    final message = controller.state.logs.last;
    debugPrint('AUDIT actual controller message: $message');
    expect(message, contains('deleted.epub'));
    expect(
      find.text(message),
      findsOneWidget,
      reason:
          'The user must be able to see the missing-output explanation on the Jobs page where Open was pressed',
    );
  });
}
