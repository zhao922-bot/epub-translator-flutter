import 'dart:async';

import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:epub_translator_flutter/shared/platform/android_service_bridge.dart';
import 'package:epub_translator_flutter/shared/widgets/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

class _Repository implements TranslationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('No requests');
}

class _Controller extends TranslationDashboardController {
  _Controller(bool paused) : super(repository: _Repository()) {
    state = state.copyWith(
      job: const TranslationJob(
        id: 'run',
        inputPath: 'book.epub',
        outputPath: '',
        status: TranslationJobStatus.running,
        phase: TranslationJobPhase.translation,
        progress: .5,
      ),
      canPause: true,
      isPaused: paused,
    );
  }
  int cancelled = 0;
  @override
  Future<void> requestCancel() async {
    cancelled++;
  }
}

void main() {
  const channel = MethodChannel('epub_translator_flutter/android_export');
  late _Controller controller;
  late GoRouter router;
  late List<String> calls;
  Future<void> mount(
    WidgetTester tester, {
    bool foreground = true,
    bool paused = false,
  }) async {
    calls = [];
    controller = _Controller(paused);
    AndroidServiceBridge.debugUseAndroidChannel = true;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'isTranslationServiceRunning') return foreground;
      if (call.method == 'moveTranslationToBackground') return true;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      AndroidServiceBridge.debugUseAndroidChannel = false;
      router.dispose();
    });
    await AndroidServiceBridge.startTranslationService(
      title: 'test',
      text: 'test',
      stopLabel: 'stop',
      timeoutText: 'end',
      runId: 'token',
    );
    router = GoRouter(
      routes: [
        ShellRoute(
          builder: (_, state, child) =>
              AppShell(currentLocation: state.matchedLocation, child: child),
          routes: [
            for (final route in ['/', '/jobs', '/preview', '/settings'])
              GoRoute(
                path: route,
                pageBuilder: (_, state) => NoTransitionPage(
                  key: state.pageKey,
                  child: Text('Page $route'),
                ),
              ),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appStringsProvider.overrideWithValue(
            const AppStrings(UiLanguage.english),
          ),
          translationDashboardProvider.overrideWith((ref) => controller),
        ],
        child: MaterialApp.router(
          theme: ThemeData(platform: TargetPlatform.android),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  testWidgets(
    'back protects an active run, stays or backgrounds without cancellation',
    (tester) async {
      await mount(tester);
      await back(tester);
      expect(find.text('Keep translating in background'), findsOneWidget);
      expect(find.textContaining('API charges'), findsOneWidget);
      expect(find.textContaining('notification'), findsOneWidget);
      await tester.tap(find.text('Stay here'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await back(tester);
      await tester.tap(find.text('Keep translating in background'));
      await tester.pumpAndSettle();
      expect(
        calls.where((s) => s == 'moveTranslationToBackground'),
        hasLength(1),
      );
      expect(controller.cancelled, 0);
    },
  );
  testWidgets(
    'paused backgrounding explains that it will not resume automatically',
    (tester) async {
      await mount(tester, paused: true);
      await back(tester);
      expect(find.text('Move to background'), findsOneWidget);
      expect(find.textContaining('stays paused'), findsOneWidget);
      await tester.tap(find.text('Stay here'));
      await tester.pumpAndSettle();
      expect(controller.cancelled, 0);
    },
  );
  testWidgets(
    'paused run with no service can stop but cannot be backgrounded',
    (tester) async {
      await mount(tester, foreground: false, paused: true);
      await back(tester);
      expect(find.text('Keep translating in background'), findsNothing);
      expect(find.text('Move to background'), findsNothing);
      await tester.tap(find.text('Stop and keep progress'));
      await tester.pumpAndSettle();
      expect(controller.cancelled, 1);
      expect(calls, isNot(contains('moveTranslationToBackground')));
    },
  );
  testWidgets(
    'pushed pages close first and a root tab returns home before prompting',
    (tester) async {
      await mount(tester);
      router.go('/jobs');
      await tester.pumpAndSettle();
      unawaited(router.push<void>('/preview'));
      await tester.pumpAndSettle();
      await back(tester);
      expect(find.text('Page /jobs'), findsOneWidget);
      await back(tester);
      expect(find.text('Page /'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await back(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      controller.state = controller.state.copyWith(
        job: controller.state.job!.copyWith(runStartedAt: 8),
      );
      await tester.tap(find.text('Stop and keep progress'));
      await tester.pumpAndSettle();
      expect(controller.cancelled, 0);
    },
  );
}
