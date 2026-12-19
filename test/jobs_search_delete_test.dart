import 'package:epub_translator_flutter/features/jobs/presentation/jobs_strings.dart';
import 'package:epub_translator_flutter/features/jobs/presentation/pages/jobs_page.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _book = TranslationJob(
  id: 'one',
  inputPath: 'MyLibrary/海风.epub',
  outputPath: 'Output/wind.epub',
  phase: TranslationJobPhase.translation,
  status: TranslationJobStatus.completed,
  progress: 1,
);
const _other = TranslationJob(
  id: 'two',
  inputPath: 'Other/Novel.epub',
  outputPath: '',
  outputDirectory: r'D:\Drafts',
  status: TranslationJobStatus.failed,
  progress: 0,
);

class _NoRequests implements TranslationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected repository call');
}

class _LockedStore extends JobHistoryStore {
  @override
  Future<({List<TranslationJob> jobs, int clearedAt})>
  loadWithTombstone() async => (jobs: const <TranslationJob>[], clearedAt: 0);

  @override
  Future<bool> deleteEntry(
    TranslationJob expected, {
    required int clearedAtEpochMs,
    required bool Function() stillCurrent,
  }) async {
    throw HistoryLockTimeout(Duration.zero);
  }
}

class _Controller extends TranslationDashboardController {
  _Controller({JobHistoryStore? store})
    : super(repository: _NoRequests(), historyStore: store) {
    state = state.copyWith(job: _book, jobHistory: const [_book, _other]);
  }
}

Future<_Controller> _mount(
  WidgetTester tester,
  AppStrings strings, {
  JobHistoryStore? store,
}) async {
  final controller = _Controller(store: store);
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
  return controller;
}

void main() {
  const english = AppStrings(UiLanguage.english);
  const chinese = AppStrings(UiLanguage.chinese);

  testWidgets(
    'title and path search combine with status and recover from no matches',
    (tester) async {
      await _mount(tester, english);
      final search = find.byType(TextField);
      for (final text in ['海风', '  MYLIBRARY  ', 'output/WIND']) {
        await tester.enterText(search, text);
        await tester.pumpAndSettle();
        expect(find.text('海风.epub'), findsOneWidget);
        expect(find.text('Novel.epub'), findsNothing);
      }
      await tester.enterText(search, 'd:/drafts');
      await tester.pumpAndSettle();
      expect(find.text('Novel.epub'), findsOneWidget);
      await tester.tap(find.text(english.allJobStatuses));
      await tester.pumpAndSettle();
      final completed = find.widgetWithText(MenuItemButton, 'Completed');
      await tester.ensureVisible(completed);
      await tester.pumpAndSettle();
      await tester.tap(completed);
      await tester.pumpAndSettle();
      expect(find.text(english.noMatchingJobs), findsOneWidget);
      await tester.tap(find.byTooltip(english.clearJobSearch));
      await tester.pumpAndSettle();
      expect(find.text('海风.epub'), findsOneWidget);
      expect(find.text('Novel.epub'), findsNothing);
      await tester.enterText(search, 'novel');
      await tester.pumpAndSettle();
      await tester.tap(find.text(english.resetJobFilters));
      await tester.pumpAndSettle();
      expect(find.text('Novel.epub'), findsOneWidget);
      expect(find.text('海风.epub'), findsOneWidget);
      expect(find.byTooltip(english.retryJob), findsOneWidget);
      expect(find.byTooltip(english.openOutput), findsOneWidget);
    },
  );

  testWidgets(
    'Chinese confirmation removes only the selected row and keeps the open book',
    (tester) async {
      final controller = await _mount(tester, chinese);
      expect(find.text('搜索书名或路径'), findsOneWidget);
      for (final confirm in [false, true]) {
        await tester.tap(find.byTooltip(chinese.deleteJobEntry).first);
        await tester.pumpAndSettle();
        expect(find.text(chinese.deleteJobTitle), findsOneWidget);
        expect(find.textContaining('原书、译本'), findsOneWidget);
        expect(find.textContaining(_book.inputPath), findsOneWidget);
        await tester.tap(
          find.text(confirm ? chinese.dialogConfirm : chinese.dialogCancel),
        );
        await tester.pumpAndSettle();
        expect(find.text('海风.epub'), confirm ? findsNothing : findsOneWidget);
        expect(find.text('Novel.epub'), findsOneWidget);
      }
      expect(controller.state.job, same(_book));
      expect(controller.state.jobHistory, [_other]);
    },
  );

  testWidgets('a run starting during confirmation blocks removal', (
    tester,
  ) async {
    final controller = await _mount(tester, english);
    await tester.tap(find.byTooltip(english.deleteJobEntry).last);
    await tester.pumpAndSettle();
    controller.state = controller.state.copyWith(
      job: _book.copyWith(status: TranslationJobStatus.running),
    );
    await tester.tap(find.text(english.dialogConfirm));
    await tester.pumpAndSettle();
    expect(controller.state.jobHistory, hasLength(2));
    expect(find.text(english.deleteJobBlocked), findsOneWidget);
    expect(find.byTooltip(english.deleteJobEntry), findsNothing);
  });

  testWidgets('history lock failure keeps the row and surfaces an error', (
    tester,
  ) async {
    final controller = await _mount(tester, english, store: _LockedStore());
    await tester.tap(find.byTooltip(english.deleteJobEntry).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(english.dialogConfirm));
    await tester.pumpAndSettle();
    expect(controller.state.jobHistory, hasLength(2));
    expect(find.text(english.deleteJobFailed), findsOneWidget);
  });
}
