import 'dart:async';

import 'package:epub_translator_flutter/features/preview/application/preview_block_reader.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/settings/presentation/widgets/settings_slider.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspection_result.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_run_result.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_api_client.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:epub_translator_flutter/features/translation/presentation/pages/translation_manual_review_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/memory_session_path_store.dart';

class _MemSettingsStore extends SettingsStore {
  _MemSettingsStore([TranslationConfig? initial])
    : current = initial ?? TranslationConfig.defaults();

  TranslationConfig current;

  @override
  Future<TranslationConfig> load() async => current;

  @override
  Future<void> save(
    TranslationConfig config, {
    Set<SettingsSecretSlot>? explicitSecretMutations,
  }) async {
    current = config;
  }
}

class _MemHistoryStore extends JobHistoryStore {
  @override
  Future<({List<TranslationJob> jobs, int clearedAt})>
  loadWithTombstone() async => (jobs: const <TranslationJob>[], clearedAt: 0);

  @override
  Future<void> save(
    List<TranslationJob> jobs, {
    int clearedAtEpochMs = 0,
  }) async {}
}

class _FakeRepo implements TranslationRepository {
  TranslationBudgetPausedException? styleError;
  TranslationRunResult Function()? onTranslate;
  late InspectionResult inspectionResult;

  @override
  Future<InspectionResult> startJob({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
  }) async => inspectionResult;

  @override
  Future<TranslationStyleProfile> generateStyleProfile({
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationCancellationCheck? isCancelled,
  }) async {
    if (styleError != null) throw styleError!;
    return const TranslationStyleProfile(primaryGenre: 'Fiction');
  }

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async => onTranslate!();

  @override
  Future<void> cancelJob(String jobId) async {}

  @override
  Future<String> testConnection({required TranslationConfig config}) async =>
      'OK';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<InspectedChapter> _chapters() => const [
  InspectedChapter(
    path: 'ch1.xhtml',
    title: 'Chapter 1',
    body: 'Hello world.',
    originalHtml: '<p>Hello world.</p>',
    blocks: [
      ExtractedBlock(
        id: 'p-1',
        tagName: 'p',
        sourceHtml: '<p>Hello world.</p>',
        sourceText: 'Hello world.',
      ),
    ],
    category: ChapterCategory.content,
    recommendedForTranslation: true,
    includeInTranslation: true,
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Domain 4 bugfix regressions', () {
    test(
      'SettingsController.setModel preserves DeepSeek selection and custom config',
      () async {
        final initial = TranslationConfig.defaults().copyWith(
          apiProviderSelection: ApiProviderSelection.deepseek,
          apiBaseUrl: 'https://api.deepseek.com',
          deepseekApiKey: 'ds-key',
          apiKey: 'ds-key',
          model: 'deepseek-chat',
          customApiBaseUrl: 'https://custom.example/v1',
          customApiKey: 'custom-key',
          customModel: 'custom-m',
        );
        final store = _MemSettingsStore(initial);
        final container = ProviderContainer(
          overrides: [
            settingsStoreProvider.overrideWithValue(store),
            jobHistoryStoreProvider.overrideWithValue(_MemHistoryStore()),
            sessionPathStoreProvider.overrideWithValue(
              MemorySessionPathStore(),
            ),
          ],
        );
        addTearDown(container.dispose);

        final controller = container.read(settingsProvider.notifier);
        await controller.ready;
        await controller.setModel('deepseek-reasoner');

        final updated = container.read(settingsProvider);
        expect(updated.apiProviderSelection, ApiProviderSelection.deepseek);
        expect(updated.model, 'deepseek-reasoner');
        expect(updated.customApiKey, 'custom-key');
        expect(updated.customApiBaseUrl, 'https://custom.example/v1');
        expect(updated.customModel, 'custom-m');
      },
    );

    testWidgets('_NumericSettingsField commits valid pending text on dispose', (
      tester,
    ) async {
      final store = _MemSettingsStore(
        TranslationConfig.defaults().copyWith(maxOutputTokens: 2048),
      );
      final container = ProviderContainer(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          jobHistoryStoreProvider.overrideWithValue(_MemHistoryStore()),
          sessionPathStoreProvider.overrideWithValue(MemorySessionPathStore()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(settingsProvider.notifier).ready;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => SettingsSlider(
                  inputKey: const ValueKey('slider-num'),
                  select: (c) => c.maxOutputTokens.toDouble(),
                  label: (v) => '${v.round()}',
                  min: 512,
                  max: 32768,
                  divisions: 63,
                  onChanged: ref
                      .read(settingsProvider.notifier)
                      .setMaxOutputTokens,
                  onChangeEnd: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.enterText(find.byKey(const ValueKey('slider-num')), '4096');
      await tester.pump();
      expect(container.read(settingsProvider).maxOutputTokens, 2048);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
      expect(container.read(settingsProvider).maxOutputTokens, 4096);
    });

    test(
      'Dashboard startTranslation mints fresh ID after completed run and resets stale report fields',
      () async {
        final store = _MemSettingsStore(
          TranslationConfig.defaults().copyWith(styleProfileEnabled: false),
        );
        final repo = _FakeRepo();
        final chapters = _chapters();
        repo.inspectionResult = InspectionResult(
          job: const TranslationJob(
            id: 'job-inspect-1',
            inputPath: 'book.epub',
            outputPath: 'out',
            status: TranslationJobStatus.inspected,
            progress: 0,
            totalFiles: 1,
            totalBlocks: 1,
          ),
          chapters: chapters,
        );
        final blocker = Completer<TranslationRunResult>();
        final repoWithGate = _RepoCompleter(repo, blocker.future);
        final container2 = ProviderContainer(
          overrides: [
            settingsStoreProvider.overrideWithValue(store),
            jobHistoryStoreProvider.overrideWithValue(_MemHistoryStore()),
            sessionPathStoreProvider.overrideWithValue(
              MemorySessionPathStore(),
            ),
            translationRepositoryProvider.overrideWithValue(repoWithGate),
          ],
        );
        addTearDown(container2.dispose);
        final ctrl2 = container2.read(translationDashboardProvider.notifier);
        await container2.read(settingsProvider.notifier).ready;
        ctrl2.setInputPath('book.epub');
        ctrl2.setOutputDirectory('out');
        await ctrl2.startInspection();
        repoWithGate.useCompleter = false;
        await ctrl2.startTranslation();
        final completedId = container2
            .read(translationDashboardProvider)
            .job!
            .id;
        expect(
          container2.read(translationDashboardProvider).job!.qualityReportPath,
          'out/report.json',
        );

        repoWithGate.useCompleter = true;
        final secondRun = ctrl2.startTranslation();
        await Future<void>.delayed(Duration.zero);
        final secondQueued = container2.read(translationDashboardProvider).job!;
        expect(secondQueued.id, isNot(completedId));
        expect(secondQueued.outputPath, 'out');
        expect(secondQueued.qualityReportPath, isNull);
        expect(secondQueued.elapsedMilliseconds, 0);
        expect(secondQueued.reviewSuggestionCount, 0);
        blocker.complete(repoWithGate.completed!);
        await secondRun;
      },
    );

    test(
      'Dashboard syncSettings, confirmStyleProfile, and generateStyleProfile budget pause handle state transitions safely',
      () async {
        final store = _MemSettingsStore(
          TranslationConfig.defaults().copyWith(
            styleProfileEnabled: false,
            maxBookTokens: 200,
          ),
        );
        final repo = _FakeRepo();
        final chapters = _chapters();
        repo.inspectionResult = InspectionResult(
          job: const TranslationJob(
            id: 'job-1',
            inputPath: 'book.epub',
            outputPath: 'out',
            status: TranslationJobStatus.inspected,
            progress: 0,
            totalFiles: 1,
            totalBlocks: 1,
          ),
          chapters: chapters,
        );
        repo.onTranslate = () => TranslationRunResult(
          job: const TranslationJob(
            id: 'job-1',
            inputPath: 'book.epub',
            outputPath: 'out/done.epub',
            status: TranslationJobStatus.completed,
            progress: 1.0,
            completedFiles: 1,
            totalFiles: 1,
            completedBlocks: 1,
            totalBlocks: 1,
          ),
          chapters: chapters,
        );

        final container = ProviderContainer(
          overrides: [
            settingsStoreProvider.overrideWithValue(store),
            jobHistoryStoreProvider.overrideWithValue(_MemHistoryStore()),
            sessionPathStoreProvider.overrideWithValue(
              MemorySessionPathStore(),
            ),
            translationRepositoryProvider.overrideWithValue(repo),
          ],
        );
        addTearDown(container.dispose);

        final settingsCtrl = container.read(settingsProvider.notifier);
        final ctrl = container.read(translationDashboardProvider.notifier);
        await settingsCtrl.ready;
        ctrl.setInputPath('book.epub');
        ctrl.setOutputDirectory('out');
        await ctrl.startInspection();
        await ctrl.startTranslation();
        final completedId = container
            .read(translationDashboardProvider)
            .job!
            .id;
        expect(
          container.read(translationDashboardProvider).job!.hasExportableEpub,
          isTrue,
        );

        // Flipping styleProfileEnabled false -> true resets styleProfileConfirmed
        await settingsCtrl.setStyleProfileEnabled(true);
        expect(
          container.read(translationDashboardProvider).styleProfileConfirmed,
          isFalse,
        );

        // Budget pause during generateStyleProfile preserves completed EPUB history entry
        repo.styleError = const TranslationBudgetPausedException({
          'chargedTokensEstimate': 150,
          'maxBookTokens': 200,
        });
        await ctrl.generateStyleProfile();
        final afterPause = container.read(translationDashboardProvider);
        expect(afterPause.job!.status, TranslationJobStatus.budgetPaused);
        expect(afterPause.job!.id, isNot(completedId));
        expect(
          afterPause.jobHistory.any(
            (j) => j.id == completedId && j.hasExportableEpub,
          ),
          isTrue,
        );

        // confirmStyleProfile transitions inspection budgetPaused -> inspected
        ctrl.confirmStyleProfile();
        expect(
          container.read(translationDashboardProvider).job!.status,
          TranslationJobStatus.inspected,
        );

        // Re-pause and flip styleProfileEnabled true -> false unblocks via syncSettings
        await ctrl.generateStyleProfile();
        expect(
          container.read(translationDashboardProvider).job!.status,
          TranslationJobStatus.budgetPaused,
        );
        await settingsCtrl.setStyleProfileEnabled(false);
        final afterDisable = container.read(translationDashboardProvider);
        expect(afterDisable.job!.status, TranslationJobStatus.inspected);
        expect(afterDisable.styleProfileConfirmed, isTrue);
      },
    );

    testWidgets(
      'TranslationManualReviewPage system back (PopScope) returns ManualReviewSelection',
      (tester) async {
        ManualReviewSelection? popped;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    popped = await Navigator.push<ManualReviewSelection>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const TranslationManualReviewPage(
                          blocks: [
                            {
                              'chapter': 'story.xhtml',
                              'id': 'p-1',
                              'key': 'story.xhtml\u0000p-1',
                              'sourceHtml': '<p>Tea.</p>',
                              'beforeHtml': '<p>茶。</p>',
                            },
                          ],
                          edits: {'story.xhtml\u0000p-1': '<p>热茶。</p>'},
                          reviewed: {'story.xhtml\u0000p-1'},
                          isChinese: true,
                        ),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        final scaffoldContext = tester.element(
          find.byType(TranslationManualReviewPage),
        );
        await Navigator.of(scaffoldContext).maybePop();
        await tester.pumpAndSettle();

        expect(popped, isNotNull);
        expect(popped!.edits, {'story.xhtml\u0000p-1': '<p>热茶。</p>'});
        expect(popped!.reviewed, {'story.xhtml\u0000p-1'});
      },
    );

    test(
      'PreviewBlockReader clears cached failure and retries source restoration',
      () async {
        var cancelled = true;
        final chapter = const InspectedChapter(
          path: 'ch1.xhtml',
          title: 'Chapter 1',
          body: 'Restored',
          originalHtml: '<html><body><p>Recovered line.</p></body></html>',
          blocks: [
            ExtractedBlock(
              id: 'p-1',
              tagName: 'p',
              sourceHtml: '',
              sourceText: '',
              translatedHtml: '<p>恢复的行。</p>',
            ),
          ],
          category: ChapterCategory.content,
          recommendedForTranslation: true,
          includeInTranslation: true,
        );
        final reader = PreviewBlockReader(chapter, () => cancelled);

        final first = await reader.read(0);
        expect(first.source, '');
        expect(first.translation, '恢复的行。');

        cancelled = false;
        final second = await reader.read(0);
        expect(second.source, 'Recovered line.');
        expect(second.translation, '恢复的行。');
      },
    );
  });
}

class _RepoCompleter implements TranslationRepository {
  _RepoCompleter(this.inner, this.gate);

  final _FakeRepo inner;
  final Future<TranslationRunResult> gate;
  bool useCompleter = false;
  TranslationRunResult? completed;

  @override
  Future<InspectionResult> startJob({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
  }) => inner.startJob(
    inputPath: inputPath,
    outputDirectory: outputDirectory,
    config: config,
    onProgress: onProgress,
    isCancelled: isCancelled,
  );

  @override
  Future<TranslationStyleProfile> generateStyleProfile({
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationCancellationCheck? isCancelled,
  }) => inner.generateStyleProfile(
    config: config,
    chapters: chapters,
    isCancelled: isCancelled,
  );

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    if (useCompleter) return gate;
    return completed = TranslationRunResult(
      job: const TranslationJob(
        id: 'unused',
        inputPath: 'book.epub',
        outputPath: 'out/book_translated.epub',
        status: TranslationJobStatus.completed,
        progress: 1.0,
        completedFiles: 1,
        totalFiles: 1,
        completedBlocks: 1,
        totalBlocks: 1,
        qualityReportPath: 'out/report.json',
        elapsedMilliseconds: 5000,
        reviewSuggestionCount: 4,
      ),
      chapters: chapters,
      qualityReportPath: 'out/report.json',
    );
  }

  @override
  Future<void> cancelJob(String jobId) => inner.cancelJob(jobId);

  @override
  Future<String> testConnection({required TranslationConfig config}) =>
      inner.testConnection(config: config);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
