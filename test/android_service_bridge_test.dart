import 'dart:async';

import 'package:epub_translator_flutter/shared/platform/android_service_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('translation notification', () {
    const channel = MethodChannel('epub_translator_flutter/android_export');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];

    Future<void> start(String runId) async {
      final result = await AndroidServiceBridge.startTranslationService(
        title: '翻译中',
        text: 'book.epub',
        stopLabel: '停止',
        pauseLabel: '暂停',
        resumeLabel: '继续',
        timeoutText: '超时',
        runId: runId,
      );
      expect(result.started, isTrue);
    }

    Future<void> send(String method, [Object? arguments]) async {
      final response = await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, arguments)),
        null,
      );
      if (response != null) channel.codec.decodeEnvelope(response);
    }

    Future<void> request(bool paused, int revision, {String runId = 'a'}) =>
        send('setTranslationPausedFromNotification', {
          'runId': runId,
          'paused': paused,
          'pauseRevision': revision,
        });

    setUp(() async {
      AndroidServiceBridge.debugUseAndroidChannel = true;
      calls.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      await start('a');
    });

    tearDown(() async {
      AndroidServiceBridge.setNotificationPauseHandler(null);
      AndroidServiceBridge.setNotificationCancelHandler(null);
      AndroidServiceBridge.setForegroundServiceTimeoutHandler(null);
      await AndroidServiceBridge.stopTranslationService();
      messenger.setMockMethodCallHandler(channel, null);
      AndroidServiceBridge.debugUseAndroidChannel = false;
    });

    test(
      'sends chapter, clamped progress and confirmed state together',
      () async {
        expect(calls.single.arguments, containsPair('pauseLabel', '暂停'));
        expect(calls.single.arguments, containsPair('resumeLabel', '继续'));
        await AndroidServiceBridge.updateTranslationNotification(
          progress: -1,
          text: '第一章',
          runId: 'a',
        );
        expect(calls.last.method, 'updateTranslationNotification');
        expect(calls.last.arguments, {
          'progress': 0,
          'text': '第一章',
          'paused': false,
          'runId': 'a',
          'pauseRevision': 0,
        });
        await AndroidServiceBridge.updateTranslationNotification(
          progress: 105,
          text: 'Paused · Chapter 2',
          runId: 'a',
          paused: true,
        );
        expect(calls.last.arguments, {
          'progress': 100,
          'text': 'Paused · Chapter 2',
          'paused': true,
          'runId': 'a',
          'pauseRevision': 1,
        });
      },
    );

    test(
      'ignores stale actions across state changes, run changes and stop',
      () async {
        final targets = <bool>[];
        AndroidServiceBridge.setNotificationPauseHandler(
          (paused) async => targets.add(paused),
        );
        await request(false, 0);
        await request(true, 0);
        await AndroidServiceBridge.updateTranslationNotification(
          progress: 25,
          text: 'Paused',
          runId: 'a',
          paused: true,
        );
        await request(true, 0);
        await request(true, 1);
        await AndroidServiceBridge.updateTranslationNotification(
          progress: 26,
          text: 'Paused',
          runId: 'a',
          paused: true,
        );
        await request(false, 1);
        await AndroidServiceBridge.updateTranslationNotification(
          progress: 26,
          text: 'Running',
          runId: 'a',
        );
        await request(true, 0);
        expect(targets, [true, false]);
        await start('b');
        await AndroidServiceBridge.updateTranslationNotification(
          progress: 50,
          text: 'Old',
          runId: 'a',
          paused: true,
        );
        expect(calls.last.method, 'startTranslationService');
        await request(true, 0);
        await request(true, 0, runId: 'b');
        await AndroidServiceBridge.stopTranslationService();
        await request(true, 0, runId: 'b');
        expect(targets, [true, false, true]);
      },
    );

    test(
      'deduplicates in-flight taps and permits retry without confirmation',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var attempts = 0;
        AndroidServiceBridge.setNotificationPauseHandler((paused) async {
          attempts++;
          if (!entered.isCompleted) entered.complete();
          await release.future;
        });
        final first = request(true, 0);
        await entered.future;
        final second = request(true, 0);
        release.complete();
        await Future.wait([first, second]);
        expect(attempts, 1);
        await request(true, 0);
        expect(attempts, 2);
      },
    );

    test('a late stop or timeout cannot cancel the replacement run', () async {
      final events = <String>[];
      AndroidServiceBridge.setNotificationCancelHandler(
        () async => events.add('stop'),
      );
      AndroidServiceBridge.setForegroundServiceTimeoutHandler(
        () async => events.add('timeout'),
      );
      await start('b');
      for (final stale in [
        null,
        'b',
        <String, Object>{},
        {'runId': 'a'},
        {'runId': ''},
        {'runId': false},
      ]) {
        await send('cancelTranslationFromNotification', stale);
        await send('foregroundServiceTimeout', stale);
        await send('foregroundServiceLost', stale);
      }
      expect(events, isEmpty);
      await send('cancelTranslationFromNotification', {'runId': 'b'});
      await send('foregroundServiceTimeout', {'runId': 'b'});
      expect(events, ['stop', 'timeout']);
      await AndroidServiceBridge.stopTranslationService();
      expect(calls.last.method, 'stopTranslationService');
      expect(calls.last.arguments, {'runId': 'b'});
    });

    test(
      'cleanup addresses the old run even if its replacement starts immediately',
      () async {
        final stopping = AndroidServiceBridge.stopTranslationService();
        await start('b');
        await stopping;
        final stop = calls.singleWhere(
          (call) => call.method == 'stopTranslationService',
        );
        expect(stop.arguments, {'runId': 'a'});
      },
    );

    test('retains the engine until the final history write settles', () async {
      final write = Completer<void>();
      final stopping = AndroidServiceBridge.stopTranslationService(
        pendingWrites: write.future,
      );
      await Future<void>.delayed(Duration.zero);
      expect(calls.last.method, 'startTranslationService');
      await start('b');
      write.complete();
      await stopping;
      await AndroidServiceBridge.updateTranslationNotification(
        progress: 10,
        text: 'chapter',
        runId: 'b',
      );
      expect(calls.last.method, 'updateTranslationNotification');
      expect(calls.last.arguments, containsPair('runId', 'b'));
      for (final stop in calls.where(
        (c) => c.method == 'stopTranslationService',
      )) {
        expect(stop.arguments, {'runId': 'a'});
      }
    });

    test(
      'a failed history write still releases the foreground service',
      () async {
        await AndroidServiceBridge.stopTranslationService(
          pendingWrites: Future<void>.error(StateError('disk full')),
        );
        expect(calls.last.method, 'stopTranslationService');
        expect(calls.last.arguments, {'runId': 'a'});
      },
    );

    test(
      'loss of protection stops a run once, even if a late pause arrives',
      () async {
        final events = <String>[];
        AndroidServiceBridge.setNotificationCancelHandler(
          () async => events.add('stop'),
        );
        AndroidServiceBridge.setNotificationPauseHandler(
          (_) async => events.add('pause'),
        );
        await send('foregroundServiceLost', {'runId': 'old'});
        expect(events, isEmpty);
        await send('foregroundServiceLost', {'runId': 'a'});
        await send('foregroundServiceLost', {'runId': 'a'});
        await request(true, 0);
        expect(events, ['stop']);
        await start('b');
        await request(true, 0, runId: 'b');
        expect(events, ['stop', 'pause']);
      },
    );

    test(
      'rejected starts lose their controls and cannot touch an active run',
      () async {
        var cancelled = 0;
        AndroidServiceBridge.setNotificationCancelHandler(() async {
          cancelled++;
        });
        final pending = Completer<void>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'startTranslationService') {
            if (call.arguments['runId'] == 'slow') await pending.future;
            if (call.arguments['runId'] != 'ok') {
              throw PlatformException(code: 'START_SERVICE_BACKGROUND_DENIED');
            }
          }
          return true;
        });
        Future<ForegroundServiceStartResult> launch(String id) =>
            AndroidServiceBridge.startTranslationService(
              title: 'test',
              text: 'test',
              stopLabel: 'stop',
              timeoutText: 'timeout',
              runId: id,
            );
        final rejected = await launch('rejected');
        expect(rejected.status, ForegroundServiceStartStatus.backgroundDenied);
        await send('cancelTranslationFromNotification', {'runId': 'rejected'});
        expect(cancelled, 0);
        expect(
          await AndroidServiceBridge.isTranslationServiceRunning(),
          isFalse,
        );
        final stale = launch('slow');
        expect((await launch('ok')).started, isTrue);
        pending.complete();
        expect((await stale).started, isFalse);
        await send('cancelTranslationFromNotification', {'runId': 'ok'});
        expect(cancelled, 1);
        expect(
          await AndroidServiceBridge.isTranslationServiceRunning(),
          isTrue,
        );
      },
    );

    test(
      'removing pause leaves Stop and timeout callbacks installed',
      () async {
        final events = <String>[];
        AndroidServiceBridge.setNotificationCancelHandler(
          () async => events.add('stop'),
        );
        AndroidServiceBridge.setForegroundServiceTimeoutHandler(
          () async => events.add('timeout'),
        );
        AndroidServiceBridge.setNotificationPauseHandler(
          (_) async => events.add('pause'),
        );
        await send('setTranslationPausedFromNotification', {
          'runId': 'a',
          'pauseRevision': 0,
          'paused': 'false',
        });
        await request(true, 0);
        AndroidServiceBridge.setNotificationPauseHandler(null);
        await request(true, 0);
        await send('cancelTranslationFromNotification', {'runId': 'a'});
        await send('foregroundServiceTimeout', {'runId': 'a'});
        expect(events, ['pause', 'stop', 'timeout']);
      },
    );
  });

  group('foreground service start result', () {
    test('successful request has no error', () async {
      final result = await AndroidServiceBridge.runStartRequest(() async {});
      expect(result.status, ForegroundServiceStartStatus.success);
      expect(result.started, isTrue);
      expect(result.error, isNull);
      expect(result.stackTrace, isNull);
    });

    final errors = <Object, ForegroundServiceStartStatus>{
      PlatformException(
        code: 'START_SERVICE_BACKGROUND_DENIED',
        message: 'App is in background',
        details: {'sdk': 35},
      ): ForegroundServiceStartStatus.backgroundDenied,
      PlatformException(
        code: 'START_SERVICE_FAILED',
        message: 'Missing foreground permission',
        details: {'permission': 'FOREGROUND_SERVICE'},
      ): ForegroundServiceStartStatus.failed,
      StateError('Unexpected native failure'):
          ForegroundServiceStartStatus.failed,
    };
    for (final entry in errors.entries) {
      test('classifies and preserves ${entry.key}', () async {
        final trace = StackTrace.current;
        final result = await AndroidServiceBridge.runStartRequest(
          () => Future<void>.error(entry.key, trace),
        );
        expect(result.status, entry.value);
        expect(result.started, isFalse);
        expect(result.error, same(entry.key));
        expect(result.stackTrace, same(trace));
      });
    }
  });

  group('isBackgroundStartDenied', () {
    test('recognizes the distinct background-denied error code', () {
      expect(
        AndroidServiceBridge.isBackgroundStartDenied(
          PlatformException(code: 'START_SERVICE_BACKGROUND_DENIED'),
        ),
        isTrue,
      );
    });

    test('does not match generic start failures', () {
      expect(
        AndroidServiceBridge.isBackgroundStartDenied(
          PlatformException(code: 'START_SERVICE_FAILED'),
        ),
        isFalse,
      );
      expect(
        AndroidServiceBridge.isBackgroundStartDenied(
          PlatformException(code: 'UNKNOWN'),
        ),
        isFalse,
      );
    });
  });
}
