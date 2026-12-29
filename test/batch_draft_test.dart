import 'dart:async';
import 'dart:io';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/batch_draft_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:epub_translator_flutter/features/translation/presentation/widgets/batch_queue_panel.dart';
import 'package:path/path.dart' as path;
import 'bug_audit_round3_regression_test.dart' as fixture;

void main() {
  late Directory dir;
  late File draft;
  late String first, second;
  late fixture.RetryProbeRepository repo;
  late TranslationConfig config;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('queue-draft-');
    draft = File(path.join(dir.path, 'queue.json'));
    first = (File(
      path.join(dir.path, 'one.epub'),
    )..writeAsStringSync('do not save this text')).path;
    second = (File(
      path.join(dir.path, '二.epub'),
    )..writeAsStringSync('test')).path;
    repo = fixture.RetryProbeRepository();
    config = TranslationConfig.defaults().copyWith(
      apiKey: 'never-store-key',
      model: 'private-model',
      maxBookTokens: 1234,
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<TranslationDashboardController> start({
    TranslationConfig? current,
    String? output,
  }) async {
    final c = TranslationDashboardController(
      repository: repo,
      batchDraftStore: BatchDraftStore(fileProvider: () async => draft),
      windowsPathObserverOverride: (_) async {},
    );
    addTearDown(() {
      if (c.mounted) c.dispose();
    });
    c.syncSettings(current ?? config);
    c.setOutputDirectory(output ?? dir.path);
    c.setInputPath('untouched.epub');
    await c.batch.draftReady;
    return c;
  }

  test(
    'draft is opt-in, tracks ordering and pending work only, and clears on opt-out',
    () async {
      final queue = (await start()).batch;
      queue.add([first, second]);
      queue.setLimit(4567);
      expect(draft.existsSync(), isFalse);
      await queue.keepDraft(true);
      queue.move(1, -1);
      await queue.draftFlushed;
      expect(draft.existsSync(), isTrue);
      final json = draft.readAsStringSync();
      for (final private in [
        'do not save this text',
        'never-store-key',
        'private-model',
        'api.deepseek.com',
      ]) {
        expect(json, isNot(contains(private)));
      }
      final fresh = (await start()).batch;
      expect(fresh.entries, isEmpty);
      final review = await fresh.reviewDraft();
      expect(review!.files.map((f) => f.input), [second, first]);
      expect(review.draft.limit, 4567);
      expect(fresh.running, isFalse);
      queue.skip(0);
      await queue.draftFlushed;
      final latest = (await start()).batch;
      expect((await latest.reviewDraft())!.files.single.input, first);
      await queue.keepDraft(false);
      expect(draft.existsSync(), isFalse);
      expect(repo.styleRequests, 0);
      expect(repo.selections, isEmpty);
    },
  );
  test(
    'a cold picker protects saved and live imports without restoring the draft',
    () async {
      final original = (await start()).batch..add([first, second]);
      await original.keepDraft(true);
      final ready = Completer<File>();
      final fresh = TranslationDashboardController(
        repository: repo,
        batchDraftStore: BatchDraftStore(fileProvider: () => ready.future),
      );
      addTearDown(fresh.dispose);
      final queue = fresh.batch..add(['third.epub']);
      final pending = queue.referencedInputs();
      ready.complete(draft);
      expect(await pending, {first, second, 'third.epub'});
      expect(queue.entries.single.input, 'third.epub');
      expect(queue.running, isFalse);
      expect(repo.selections, isEmpty);
      expect(repo.styleRequests, 0);
      await queue.keepDraft(false);
      expect(await queue.referencedInputs(), {'third.epub'});
    },
  );
  test(
    'review compares model, output, file availability and budgets before explicit restore',
    () async {
      final queue = (await start()).batch;
      queue.add([first, second]);
      queue.setLimit(7000);
      await queue.keepDraft(true);
      File(second).deleteSync();
      final c = await start(
        current: config.copyWith(model: 'different', maxBookTokens: 4000),
        output: path.join(dir.path, 'missing'),
      );
      final review = (await c.batch.reviewDraft())!;
      expect(review.modelChanged, isTrue);
      expect(review.bookLimitChanged, isTrue);
      expect(review.outputChanged, isTrue);
      expect(review.outputAvailable, isFalse);
      expect(review.files.last.status, BatchFileStatus.unavailable);
      expect(c.batch.entries, isEmpty);
      c.setOutputDirectory(dir.path);
      expect(
        c.batch.restoreDraft(review),
        isFalse,
        reason: 'a changed destination must be reviewed again',
      );
      final next = (await c.batch.reviewDraft())!;
      expect(next.outputAvailable, isTrue);
      expect(c.batch.restoreDraft(next), isTrue);
      await c.batch.draftFlushed;
      expect(c.batch.entries.single.input, first);
      expect(c.batch.limit, 7000);
      expect(c.batch.running, isFalse);
      expect(c.state.inputPath, 'untouched.epub');
      expect(c.state.config.maxBookTokens, 4000);
      expect(c.state.config.model, 'different');
      expect(repo.styleRequests, 0);
      expect(repo.selections, isEmpty);
    },
  );
  Future<TranslationDashboardController> openDraftReview(
    WidgetTester tester,
    List<String> books,
  ) async {
    late TranslationDashboardController c;
    await tester.runAsync(() async {
      final q = (await start()).batch;
      q.add(books);
      q.setLimit(7000);
      await q.keepDraft(true);
      c = await start(current: config.copyWith(model: 'other'));
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appStringsProvider.overrideWithValue(
            const AppStrings(UiLanguage.english),
          ),
          translationDashboardProvider.overrideWith((ref) => c),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: BatchQueuePanel(onReviewStyle: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('review-batch-draft')));
      await Future<void>.delayed(const Duration(milliseconds: 40));
    });
    await tester.pumpAndSettle();
    return c;
  }

  testWidgets('a single saved book can be reviewed and dismissed on a phone', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = await openDraftReview(tester, [first]);
    expect(
      find.text('1 file · 1 ready · 0 duplicates · 0 unavailable'),
      findsOneWidget,
    );
    expect(find.text('Add 1 to queue'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cancel-batch-import')));
    await tester.pumpAndSettle();
    expect(c.batch.hasDraft, isTrue);
    expect(c.batch.entries, isEmpty);
    expect(c.batch.running, isFalse);
    expect(repo.selections, isEmpty);
    expect(repo.styleRequests, 0);
  });

  testWidgets(
    'a reviewed draft remains idle, displays its limit and does not replace the open book',
    (tester) async {
      final c = await openDraftReview(tester, [first, second]);
      expect(
        find.textContaining('Model or API endpoint changed'),
        findsOneWidget,
      );
      expect(find.textContaining('7000'), findsWidgets);
      expect(c.batch.entries, isEmpty);
      await tester.tap(find.byKey(const ValueKey('confirm-batch-import')));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
        await c.batch.draftFlushed;
      });
      await tester.pumpAndSettle();
      expect(c.batch.entries, hasLength(2));
      expect(c.batch.keepingDraft, isTrue);
      expect(c.batch.running, isFalse);
      expect(c.state.inputPath, 'untouched.epub');
      expect(repo.styleRequests, 0);
      expect(repo.selections, isEmpty);
    },
  );

  test(
    'malformed drafts cannot enqueue work or write over preferences',
    () async {
      draft.writeAsStringSync('{"inputs":["book.epub"],"limit":-50}');
      final queue = (await start()).batch;
      expect(await queue.reviewDraft(), isNull);
      expect(queue.entries, isEmpty);
      expect(queue.running, isFalse);
      expect(repo.selections, isEmpty);
    },
  );
}
