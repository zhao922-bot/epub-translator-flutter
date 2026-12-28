import 'dart:async';

import 'package:epub_translator_flutter/app/app.dart';
import 'package:epub_translator_flutter/app/routes.dart';
import 'package:epub_translator_flutter/shared/widgets/app_shell.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/preview/application/preview_provider.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/memory_session_path_store.dart';

class _WidgetSettingsStore extends SettingsStore {
  _WidgetSettingsStore(this.loadCompleter);

  final Completer<TranslationConfig> loadCompleter;

  @override
  Future<TranslationConfig> load() => loadCompleter.future;

  @override
  Future<void> save(
    TranslationConfig config, {
    Set<SettingsSecretSlot>? explicitSecretMutations,
  }) async {}
}

class _WidgetJobHistoryStore extends JobHistoryStore {
  @override
  Future<({List<TranslationJob> jobs, int clearedAt})>
  loadWithTombstone() async => (jobs: const <TranslationJob>[], clearedAt: 0);

  @override
  Future<void> save(
    List<TranslationJob> jobs, {
    int clearedAtEpochMs = 0,
  }) async {}

  @override
  Future<({bool written, int fileClearedAt})> saveMerged({
    required List<TranslationJob> Function(List<TranslationJob>, int) merge,
    required int clearedAtEpochMs,
  }) async {
    return (written: true, fileClearedAt: 0);
  }
}

void main() {
  Widget testApp({Completer<TranslationConfig>? loadCompleter}) {
    final Completer<TranslationConfig> completer =
        loadCompleter ??
        (Completer<TranslationConfig>()
          ..complete(TranslationConfig.defaults()));
    return ProviderScope(
      overrides: <Override>[
        settingsStoreProvider.overrideWithValue(
          _WidgetSettingsStore(completer),
        ),
        sessionPathStoreProvider.overrideWithValue(MemorySessionPathStore()),
        jobHistoryStoreProvider.overrideWithValue(_WidgetJobHistoryStore()),
      ],
      child: const EpubTranslatorApp(),
    );
  }

  Future<void> openSettings(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.settings_rounded).first);
    await tester.pumpAndSettle();
  }

  Future<void> openTranslation(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.translate_rounded).first);
    await tester.pumpAndSettle();
  }

  for (final factor in [1.0, 1.3, 1.8, 2.0]) {
    testWidgets(
      'new installation follows Chinese locale and system text scale $factor',
      (tester) async {
        final dispatcher = tester.platformDispatcher;
        dispatcher.localeTestValue = const Locale('zh', 'CN');
        dispatcher.textScaleFactorTestValue = factor;
        addTearDown(dispatcher.clearLocaleTestValue);
        addTearDown(dispatcher.clearTextScaleFactorTestValue);
        await tester.binding.setSurfaceSize(const Size(360, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        appRouter.go('/');
        addTearDown(() => appRouter.go('/'));
        await tester.pumpWidget(testApp());
        await tester.pumpAndSettle();
        final element = tester.element(find.byType(AppShell));
        final container = ProviderScope.containerOf(element, listen: false);
        expect(container.read(settingsProvider).uiLanguage, UiLanguage.chinese);
        expect(
          MediaQuery.textScalerOf(element).scale(10),
          closeTo(10 * factor, .001),
        );
        expect(tester.takeException(), isNull);
        await openSettings(tester);
        expect(find.text('界面语言'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('jump-appearance')));
        await tester.pumpAndSettle();
        expect(find.text('跟随系统语言').hitTestable(), findsOneWidget);
        expect(find.text('使用系统字号'), findsOneWidget);
        expect(tester.takeException(), isNull);
        dispatcher.localeTestValue = const Locale('en', 'GB');
        await tester.pumpAndSettle();
        expect(container.read(settingsProvider).uiLanguage, UiLanguage.english);
        expect(find.text('Interface language'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'upgrading preserves explicit language and text size even when the device differs',
    (tester) async {
      final dispatcher = tester.platformDispatcher;
      dispatcher.localeTestValue = const Locale('zh', 'CN');
      dispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(dispatcher.clearLocaleTestValue);
      addTearDown(dispatcher.clearTextScaleFactorTestValue);
      final saved = TranslationConfig.fromJson({
        'uiLanguage': 'english',
        'textScale': 1.2,
      });
      await tester.pumpWidget(
        testApp(loadCompleter: Completer<TranslationConfig>()..complete(saved)),
      );
      await tester.pumpAndSettle();
      final element = tester.element(find.byType(AppShell));
      final container = ProviderScope.containerOf(element, listen: false);
      expect(container.read(settingsProvider).uiLanguage, UiLanguage.english);
      expect(MediaQuery.textScalerOf(element).scale(10), 12);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('settings page does not expose unsupported thinking toggle', (
    tester,
  ) async {
    final Completer<TranslationConfig> loadCompleter =
        Completer<TranslationConfig>()..complete(TranslationConfig.defaults());
    await tester.pumpWidget(testApp(loadCompleter: loadCompleter));
    await tester.pumpAndSettle();

    await openSettings(tester);

    expect(find.text('Disable thinking field'), findsNothing);
  });

  testWidgets('settings page switches the app theme mode', (tester) async {
    final Completer<TranslationConfig> loadCompleter =
        Completer<TranslationConfig>()..complete(TranslationConfig.defaults());
    await tester.pumpWidget(testApp(loadCompleter: loadCompleter));
    await tester.pumpAndSettle();

    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );

    await openSettings(tester);
    expect(find.text('Theme'), findsOneWidget);
    expect(find.text('System'), findsOneWidget);
    expect(find.text('Light'), findsOneWidget);
    expect(find.text('Dark'), findsOneWidget);

    await tester.ensureVisible(find.text('Light'));
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();

    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.light,
    );
  });

  testWidgets('jobs and preview pages keep shared scaffold structure', (
    tester,
  ) async {
    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.list_alt_rounded).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('page-scaffold')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('page-scaffold-body')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(Icons.chrome_reader_mode_rounded).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('page-scaffold')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('page-scaffold-body')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('preview resets an out-of-range chapter selection', (
    tester,
  ) async {
    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();
    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    container.read(previewSelectedIndexProvider.notifier).state = 99;

    await tester.tap(find.byIcon(Icons.chrome_reader_mode_rounded).first);
    await tester.pumpAndSettle();

    expect(container.read(previewSelectedIndexProvider), 0);
  });

  testWidgets('settings fields update after async settings load', (
    tester,
  ) async {
    final Completer<TranslationConfig> loadCompleter =
        Completer<TranslationConfig>();
    await tester.pumpWidget(testApp(loadCompleter: loadCompleter));
    await tester.pump();

    await openSettings(tester);

    loadCompleter.complete(
      TranslationConfig.defaults().copyWith(
        apiBaseUrl: 'https://loaded.example/v1',
        apiKey: 'sk-loaded',
        model: 'loaded-model',
        outputSuffix: '_loaded',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('https://loaded.example/v1'), findsOneWidget);
    expect(find.text('loaded-model'), findsOneWidget);
    // Output suffix lives under Advanced parameters (may be off-screen).
    final Finder advanced = find.text('Advanced parameters');
    await tester.ensureVisible(advanced);
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    final Finder suffixField = find.byKey(
      const ValueKey<String>('settings-output-suffix'),
    );
    await tester.ensureVisible(suffixField);
    expect(find.text('_loaded'), findsOneWidget);
  });

  testWidgets('translation controls update after async settings load', (
    tester,
  ) async {
    final Completer<TranslationConfig> loadCompleter =
        Completer<TranslationConfig>();
    await tester.pumpWidget(testApp(loadCompleter: loadCompleter));
    await tester.pump();
    await openTranslation(tester);

    loadCompleter.complete(
      TranslationConfig.defaults().copyWith(targetLanguage: 'Japanese'),
    );
    await tester.pumpAndSettle();

    final Finder targetLanguageFinder = find.byWidgetPredicate(
      (widget) =>
          widget.runtimeType.toString().startsWith('DropdownButtonFormField'),
    );
    final dynamic targetLanguageField = tester.widget(targetLanguageFinder);
    expect(targetLanguageField.initialValue, 'Japanese');
  });

  testWidgets('API key field is obscured by default', (tester) async {
    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();

    await openSettings(tester);

    final EditableText apiKeyField = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('settings-api-key')),
        matching: find.byType(EditableText),
      ),
    );
    expect(apiKeyField.obscureText, isTrue);
  });

  testWidgets(
    'Custom API values survive a round trip through the DeepSeek preset',
    (tester) async {
      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();

      await openSettings(tester);

      expect(find.text('OpenAI-compatible'), findsNothing);
      expect(find.text('deepseek-v4-flash'), findsOneWidget);

      final Finder baseUrlField = find.descendant(
        of: find.byKey(const ValueKey<String>('settings-api-base-url')),
        matching: find.byType(EditableText),
      );
      final Finder apiKeyField = find.descendant(
        of: find.byKey(const ValueKey<String>('settings-api-key')),
        matching: find.byType(EditableText),
      );
      final Finder modelField = find.descendant(
        of: find.byKey(const ValueKey<String>('settings-model')),
        matching: find.byType(EditableText),
      );
      await tester.enterText(baseUrlField, 'https://custom.example/v1');
      await tester.enterText(apiKeyField, 'sk-custom-profile');
      await tester.enterText(modelField, 'custom-model');
      // Settings text fields debounce their commits (per-keystroke persists
      // used to spawn a PowerShell per secret slot on Windows); let the
      // debounce elapse so the typed values reach the controller.
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();

      final Finder deepSeekChip = find.byKey(
        const ValueKey<String>('api-provider-deepseek'),
      );
      final Finder customChip = find.byKey(
        const ValueKey<String>('api-provider-custom'),
      );
      await tester.tap(deepSeekChip);
      await tester.pumpAndSettle();

      expect(find.text('https://api.deepseek.com'), findsOneWidget);
      expect(find.text('deepseek-v4-flash'), findsOneWidget);

      await tester.tap(customChip);
      await tester.pumpAndSettle();

      expect(tester.widget<ChoiceChip>(customChip).selected, isTrue);
      expect(find.text('https://custom.example/v1'), findsOneWidget);
      expect(find.text('custom-model'), findsOneWidget);
      expect(
        tester.widget<EditableText>(apiKeyField).controller.text,
        'sk-custom-profile',
      );
    },
  );

  testWidgets('API key visibility can be toggled without losing the value', (
    tester,
  ) async {
    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();

    await openSettings(tester);
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey<String>('settings-api-key')),
        matching: find.byType(EditableText),
      ),
      'sk-visible-toggle',
    );
    await tester.pump();

    await tester.ensureVisible(find.byTooltip('Show API key'));
    await tester.tap(find.byTooltip('Show API key'));
    await tester.pumpAndSettle();

    EditableText apiKeyField = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('settings-api-key')),
        matching: find.byType(EditableText),
      ),
    );
    expect(apiKeyField.obscureText, isFalse);
    expect(find.text('sk-visible-toggle'), findsOneWidget);

    await tester.ensureVisible(find.byTooltip('Hide API key'));
    await tester.tap(find.byTooltip('Hide API key'));
    await tester.pumpAndSettle();

    apiKeyField = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('settings-api-key')),
        matching: find.byType(EditableText),
      ),
    );
    expect(apiKeyField.obscureText, isTrue);
  });

  testWidgets('settings page exposes translation tuning presets', (
    tester,
  ) async {
    final Completer<TranslationConfig> loadCompleter =
        Completer<TranslationConfig>();
    await tester.pumpWidget(testApp(loadCompleter: loadCompleter));
    await tester.pump();

    await openSettings(tester);
    loadCompleter.complete(TranslationConfig.defaults());
    await tester.pumpAndSettle();

    expect(find.text('Advanced parameters'), findsOneWidget);
    expect(find.text('Stable'), findsOneWidget);
    expect(find.text('Balanced'), findsOneWidget);
    expect(find.text('Fast'), findsOneWidget);
  });
}
