import 'dart:async';

import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/shared/platform/android_service_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dashboard_fixtures.dart';

void main() {
  group('serial batch queue', () {
    TranslationDashboardController setup(
      TranslationRepository repo, {
      bool style = false,
    }) {
      final d = TranslationDashboardController(
        repository: repo,
        historyStore: MemoryJobHistoryStore(),
      );
      addTearDown(d.dispose);
      d.syncSettings(
        TranslationConfig.defaults().copyWith(
          apiKey: 'fake-only',
          model: 'example',
          apiBaseUrl: 'https://example.invalid/v1',
          styleProfileEnabled: style,
          outputSuffix: '_translated',
        ),
      );
      d.setOutputDirectory('out');
      return d;
    }

    group('Android foreground queue', () {
      const channel = MethodChannel('epub_translator_flutter/android_export');
      final calls = <MethodCall>[];
      late Completer<String> stopped;
      late TestDefaultBinaryMessenger messenger;

      setUp(() {
        TestWidgetsFlutterBinding.ensureInitialized();
        messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        AndroidServiceBridge.debugUseAndroidChannel = true;
        calls.clear();
        stopped = Completer<String>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'stopTranslationService') {
            stopped.complete(call.arguments['runId'] as String);
          }
          return null;
        });
      });
      tearDown(() async {
        await AndroidServiceBridge.stopTranslationService();
        messenger.setMockMethodCallHandler(channel, null);
        AndroidServiceBridge.debugUseAndroidChannel = false;
      });

      String runId() =>
          calls
                  .singleWhere((c) => c.method == 'startTranslationService')
                  .arguments['runId']
              as String;

      Future<void> action(String method, {bool? pause}) async {
        final payload = {
          'runId': runId(),
          if (pause != null) ...{
            'paused': pause,
            'pauseRevision': pause ? 0 : 1,
          },
        };
        final response = await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, payload)),
          null,
        );
        if (response != null) channel.codec.decodeEnvelope(response);
      }

      test(
        'a stop during first inspection prevents the first paid request',
        () async {
          final repo = BlockingRepository();
          final q = setup(repo).batch..add(['a.epub', 'b.epub']);
          final run = q.run();
          await Future<void>.delayed(Duration.zero);
          expect(repo.startCount, 1);
          await action('cancelTranslationFromNotification');
          expect(repo.cancelCount, 1);
          repo.inspectionCompleter.completeError(
            const TranslationCancelledException(),
          );
          await run;
          expect(q.notice, BatchNotice.cancelled);
          expect(await stopped.future, runId());
        },
      );

      for (final next in [
        'resume',
        'foregroundServiceLost',
        'foregroundServiceTimeout',
      ]) {
        test(
          'one service handles $next while paused between two books',
          () async {
            const setPaused = 'setTranslationPausedFromNotification';
            final repo = BlockingTranslationRepository(blockCount: 1);
            final q = setup(repo).batch..add(['a.epub', 'b.epub']);
            final between = Completer<void>();
            q.addListener(() {
              if (!between.isCompleted &&
                  q.entries.first.stage == BatchStage.done) {
                between.complete();
              }
            });
            final run = q.run();
            await repo.translationStarted.future;
            await action(setPaused, pause: true);
            expect(q.pauseRequested, isTrue);
            repo.releaseTranslation.complete();
            await between.future;
            expect(stopped.isCompleted, isFalse);
            expect(repo.startCount, 1);
            if (next == 'resume') {
              await action(setPaused, pause: false);
            } else {
              await action(next);
            }
            await run.timeout(const Duration(seconds: 2));
            expect(repo.startCount, next == 'resume' ? 2 : 1);
            expect(
              q.notice,
              next == 'resume' ? BatchNotice.finished : BatchNotice.cancelled,
            );
            expect(
              await stopped.future.timeout(const Duration(seconds: 2)),
              runId(),
            );
          },
        );
      }
    });

    test(
      'single retry preserves settled costs and leaves later books pending',
      () async {
        final repo = SuccessfulInspectionRepository()..attemptCost = 100;
        final q = setup(repo).batch
          ..add(['a.epub', 'b.epub', 'c.epub'])
          ..setLimit(100);
        await q.run();
        expect(q.entries[1].stage, BatchStage.queueBudget);
        await q.retryOnly(q.entries[1]);
        expect(repo.translatedInputs, ['a.epub']);
        q.setLimit(300);
        await q.retryOnly(q.entries[1]);
        expect(repo.translatedInputs, ['a.epub', 'b.epub']);
        expect(q.spent, 200);
        expect(q.current, 'c.epub');
        await q.retryOnly(q.entries.first);
        expect(repo.translateCount, 2);
        await q.run();
        expect(repo.translatedInputs.last, 'c.epub');
      },
    );

    test('deduplicates, reorders, and never restarts completed work', () async {
      final repo = SuccessfulInspectionRepository();
      final q = setup(repo).batch
        ..add(['a.epub', './a.epub', 'b.epub', 'notes.txt']);
      expect(q.entries, hasLength(2));
      expect(q.notice, BatchNotice.invalidPath);
      q.move(1, -1);
      await q.run();
      await q.run();
      expect(q.notice, BatchNotice.finished);
      expect(repo.translatedInputs, ['b.epub', 'a.epub']);
    });
    test('refuses source and output collisions before inspection', () async {
      final repo = SuccessfulInspectionRepository();
      final q = setup(repo).batch..add(['a.epub', 'other/a.epub']);
      await q.run();
      expect(q.notice, BatchNotice.collision);
      q.remove(1);
      q.add(['out/a_translated.epub']);
      await q.run();
      expect(q.notice, BatchNotice.collision);
      expect(repo.startCount, 0);
    });
    test(
      'waits for each style confirmation without repeating analysis',
      () async {
        final repo = SuccessfulInspectionRepository();
        final d = setup(repo, style: true);
        final q = d.batch..add(['a.epub', 'b.epub']);
        await q.run();
        await q.run();
        expect(q.notice, BatchNotice.style);
        expect(repo.styleGenerateCount, 1);
        expect(repo.translateCount, 0);
        d.confirmStyleProfile();
        await q.run();
        expect(repo.translatedInputs, ['a.epub']);
        expect(repo.styleGenerateCount, 2);
        expect(q.current, 'b.epub');
        q.skip(1);
        expect(q.notice, BatchNotice.finished);
      },
    );
    test(
      'settled usage stops next book and is retained when raising total',
      () async {
        final repo = SuccessfulInspectionRepository()..attemptCost = 100;
        final q = setup(repo).batch
          ..add(['a.epub', 'b.epub'])
          ..setLimit(100);
        await q.run();
        expect(q.notice, BatchNotice.queueBudget);
        expect(q.entries.last.stage, BatchStage.queueBudget);
        expect(repo.startCount, 1);
        q.setLimit(200);
        await q.run();
        expect(q.spent, 200);
        expect(repo.startCount, 2);
        expect(q.notice, BatchNotice.finished);
        q.clear();
        expect(q.spent, 0);
      },
    );
    test(
      'active run excludes other work and stops after settings change',
      () async {
        final repo = BlockingTranslationRepository(blockCount: 1);
        final d = setup(repo);
        final q = d.batch..add(['a.epub', 'b.epub']);
        final run = q.run();
        await repo.translationStarted.future;
        await q.run();
        q.clear();
        expect(q.entries, hasLength(2));
        await q.togglePause();
        expect(d.state.isPaused, isTrue);
        await q.togglePause();
        expect(d.state.isPaused, isFalse);
        d.syncSettings(d.state.config.copyWith(model: 'new-model'));
        repo.releaseTranslation.complete();
        await run;
        expect(repo.startCount, 1);
        expect(q.notice, BatchNotice.settingsChanged);
        expect(q.entries.first.stage, BatchStage.done);
      },
    );
    test('dashboard cancel cannot advance to the next book', () async {
      final repo = ErrorTranslationRepository();
      final d = setup(repo);
      final q = d.batch..add(['a.epub', 'b.epub']);
      final run = q.run();
      await repo.translationStarted.future;
      await d.requestCancel();
      repo.releaseTranslation.complete(const TranslationCancelledException());
      await run;
      expect(repo.startCount, 1);
      expect(q.notice, BatchNotice.cancelled);
      expect(q.entries.last.stage, BatchStage.waiting);
    });
    test(
      'stop during local inspection never starts a paid operation',
      () async {
        final repo = BlockingRepository();
        final d = setup(repo);
        final q = d.batch..add(['a.epub', 'b.epub']);
        final run = q.run();
        await Future<void>.delayed(Duration.zero);
        expect(repo.startCount, 1);
        await q.togglePause();
        expect(q.pauseRequested, isTrue);
        await q.stop();
        repo.inspectionCompleter.completeError(
          const TranslationCancelledException(),
        );
        await run;
        expect(q.notice, BatchNotice.cancelled);
        expect(repo.cancelCount, 1);
        expect(q.running, isFalse);
      },
    );
    test(
      'pause latched during translation still holds before the next book',
      () async {
        final repo = BlockingTranslationRepository(blockCount: 1);
        final d = setup(repo);
        final q = d.batch..add(['a.epub', 'b.epub']);
        final run = q.run();
        await repo.translationStarted.future;
        await q.togglePause();
        expect(d.state.isPaused, isTrue);
        expect(q.pauseRequested, isTrue);
        // Simulate book 1 settling immediately even while paused.
        repo.releaseTranslation.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(q.entries.first.stage, BatchStage.done);
        expect(q.entries.last.stage, BatchStage.waiting);
        expect(repo.startCount, 1);
        expect(q.running, isTrue);
        expect(q.pauseRequested, isTrue);
        await q.togglePause();
        await run;
        expect(repo.startCount, 2);
        expect(q.entries.last.stage, BatchStage.done);
        expect(q.notice, BatchNotice.finished);
      },
    );
    test(
      'paused queue exits cleanly when last book completes or translation fails',
      () async {
        final okRepo = BlockingTranslationRepository(blockCount: 1);
        final okDash = setup(okRepo);
        final okQueue = okDash.batch..add(['only.epub']);
        final okRun = okQueue.run();
        await okRepo.translationStarted.future;
        await okQueue.togglePause();
        okRepo.releaseTranslation.complete();
        await okRun.timeout(const Duration(seconds: 2));
        expect(okQueue.running, isFalse);
        expect(okQueue.entries.single.stage, BatchStage.done);
        expect(okQueue.notice, BatchNotice.finished);

        final failRepo = ErrorTranslationRepository();
        final failDash = setup(failRepo);
        final failQueue = failDash.batch..add(['fail.epub']);
        final failRun = failQueue.run();
        await failRepo.translationStarted.future;
        await failQueue.togglePause();
        failRepo.releaseTranslation.complete(StateError('boom'));
        await failRun.timeout(const Duration(seconds: 2));
        expect(failQueue.running, isFalse);
        expect(failQueue.entries.single.stage, BatchStage.failed);
        expect(failQueue.notice, BatchNotice.failed);
      },
    );
    test(
      'resuming a budget-paused batch book reuses confirmed style without re-inspecting',
      () async {
        final repo = SuccessfulInspectionRepository()
          ..pauseNextTranslation = true;
        final d = setup(repo, style: true);
        final q = d.batch..add(['a.epub']);
        await q.run();
        expect(q.notice, BatchNotice.style);
        expect(repo.startCount, 1);
        expect(repo.styleGenerateCount, 1);
        d.confirmStyleProfile();
        await q.run();
        expect(q.notice, BatchNotice.bookBudget);
        expect(q.entries.single.stage, BatchStage.bookBudget);
        await q.run();
        expect(q.notice, BatchNotice.finished);
        expect(q.entries.single.stage, BatchStage.done);
        expect(repo.startCount, 1);
        expect(repo.styleGenerateCount, 1);
      },
    );
  });
}
