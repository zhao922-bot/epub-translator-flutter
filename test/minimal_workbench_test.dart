import 'dart:convert';
import 'dart:io';

import 'package:epub_translator_flutter/app/app.dart';
import 'package:epub_translator_flutter/app/routes.dart';
import 'package:epub_translator_flutter/app/theme/app_theme.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:epub_translator_flutter/shared/widgets/app_shell.dart';
import 'package:epub_translator_flutter/shared/platform/native_platform_bridge.dart';
import 'package:epub_translator_flutter/shared/widgets/page_scaffold.dart';
import 'package:epub_translator_flutter/shared/widgets/section_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:epub_translator_flutter/features/jobs/application/jobs_provider.dart';
import 'package:epub_translator_flutter/features/jobs/domain/models/job_summary.dart';
import 'package:epub_translator_flutter/features/jobs/presentation/pages/jobs_page.dart';
import 'package:epub_translator_flutter/features/preview/presentation/pages/preview_page.dart';
import 'package:epub_translator_flutter/features/translation/presentation/widgets/translation_inputs.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:epub_translator_flutter/features/translation/presentation/widgets/translation_style_profile_card.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';

import 'helpers/memory_session_path_store.dart';

class _MemorySettingsStore extends SettingsStore {
  _MemorySettingsStore({this.systemScale = false});
  final bool systemScale;
  @override
  Future<TranslationConfig> load() async => systemScale
      ? TranslationConfig.defaults()
      : TranslationConfig.defaults().copyWith(textScale: 1.3);

  @override
  Future<void> save(
    TranslationConfig config, {
    Set<SettingsSecretSlot>? explicitSecretMutations,
  }) async {}
}

// Layout tests must not spawn real PowerShell under Flutter's fake clock.
// Process timeout/cancellation is exercised in windows_elevation_check_test.
class _UnelevatedProcess implements Process {
  @override
  Stream<List<int>> get stdout => Stream.value(utf8.encode('False'));
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Future<int> get exitCode async => 0;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryJobHistoryStore extends JobHistoryStore {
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

Widget _app({bool systemScale = false}) => ProviderScope(
  overrides: <Override>[
    settingsStoreProvider.overrideWithValue(
      _MemorySettingsStore(systemScale: systemScale),
    ),
    sessionPathStoreProvider.overrideWithValue(MemorySessionPathStore()),
    jobHistoryStoreProvider.overrideWithValue(_MemoryJobHistoryStore()),
  ],
  child: const EpubTranslatorApp(),
);

void _viewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() {
    NativePlatformBridge.debugWindowsProcessStarter =
        (executable, arguments) async => _UnelevatedProcess();
  });
  tearDown(() {
    NativePlatformBridge.debugWindowsProcessStarter = null;
  });

  testWidgets(
    'phone queue can add a book, reject a negative limit and save a cap',
    (tester) async {
      _viewport(tester, const Size(360, 780));
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TranslationInputs).first),
      );
      final dashboard = container.read(translationDashboardProvider.notifier);
      dashboard.setInputPath('one.epub');
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(
        find
            .byWidgetPredicate(
              (w) =>
                  w is Text && ['批量翻译', 'Batch translation'].contains(w.data),
            )
            .first,
      );
      await tap(find.byKey(const ValueKey('batch-add-current')));
      expect(dashboard.batch.entries.single.input, 'one.epub');
      await tap(find.byKey(const ValueKey('batch-limit')));
      final field = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, '-1');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.enterText(field, '12000');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(dashboard.batch.limit, 12000);
      expect(find.byKey(const ValueKey('batch-run')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'confirmed style collapses while pending style remains editable',
    (tester) async {
      Widget profile(bool confirmed) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: TranslationStyleProfileCard(
              strings: const AppStrings(UiLanguage.english),
              profile: const TranslationStyleProfile(primaryGenre: 'Essay'),
              confirmed: confirmed,
              enabled: true,
              editable: true,
              isGenerating: false,
              canGenerate: true,
              onGenerate: () {},
              onConfirm: () {},
              onChanged:
                  ({
                    primaryGenre,
                    secondaryGenresCsv,
                    tone,
                    sentenceStyle,
                    constraintsText,
                    avoidText,
                    confidence,
                  }) {},
            ),
          ),
        ),
      );
      await tester.pumpWidget(profile(true));
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('Show details'));
      await tester.pumpAndSettle();
      expect(find.text('Essay'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await tester.pumpWidget(profile(false));
      expect(find.byType(TextField), findsWidgets);
    },
  );
  Widget jobsApp(int count) => ProviderScope(
    overrides: [
      settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
      sessionPathStoreProvider.overrideWithValue(MemorySessionPathStore()),
      jobHistoryStoreProvider.overrideWithValue(_MemoryJobHistoryStore()),
      jobsProvider.overrideWith(
        (ref) => List.generate(
          count,
          (i) => JobSummary(
            id: '$i',
            title: 'book-$i.epub',
            status: TranslationJobStatus.completedWithWarnings,
            progressLabel: '17 / 18 blocks',
            outputPath: 'partial.epub',
            errorMessage: null,
            isActive: false,
            canOpenOutput: true,
            canRetry: true,
            degradedBlockCount: 2,
          ),
        ),
      ),
    ],
    child: MaterialApp(
      theme: AppTheme.light(UiLanguage.english),
      home: const MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(1.3)),
        child: Scaffold(body: JobsPage()),
      ),
    ),
  );
  testWidgets('warning job actions fit a narrow window with enlarged text', (
    tester,
  ) async {
    _viewport(tester, const Size(390, 844));
    await tester.pumpWidget(jobsApp(1));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    const strings = AppStrings(UiLanguage.english);
    expect(
      find.text(
        strings.jobStatusLabel(TranslationJobStatus.completedWithWarnings),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip(strings.openOutput).hitTestable(), findsOneWidget);
    expect(find.byTooltip(strings.retryJob).hitTestable(), findsOneWidget);
    expect(find.textContaining('2 blocks'), findsOneWidget);
    expect(find.textContaining('translation needing review'), findsOneWidget);
  });
  testWidgets('job list builds rows on demand', (tester) async {
    _viewport(tester, const Size(1024, 768));
    await tester.pumpWidget(jobsApp(200));
    await tester.pumpAndSettle();
    expect(find.text('book-0.epub'), findsOneWidget);
    expect(find.text('book-199.epub'), findsNothing);
  });
  testWidgets('preview empty state does not masquerade as a chapter', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
          sessionPathStoreProvider.overrideWithValue(MemorySessionPathStore()),
          jobHistoryStoreProvider.overrideWithValue(_MemoryJobHistoryStore()),
        ],
        child: MaterialApp(
          theme: AppTheme.light(UiLanguage.english),
          home: const Scaffold(body: PreviewPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No EPUB inspected yet'), findsNothing);
    expect(
      find.text(const AppStrings(UiLanguage.english).chooseEpub),
      findsOneWidget,
    );
    expect(find.byType(Checkbox), findsNothing);
  });
  testWidgets('translation format has an explicit bilingual choice', (
    tester,
  ) async {
    bool? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: TranslationInputs(
              strings: const AppStrings(UiLanguage.english),
              inputPath: '',
              outputDirectory: '',
              targetLanguage: 'English',
              bilingual: false,
              enabled: true,
              onInputChanged: (_) {},
              onOutputChanged: (_) {},
              onTargetLanguageChanged: (_) {},
              onBilingualChanged: (value) => selected = value,
              onPickInputPressed: () {},
              onPickOutputPressed: () {},
            ),
          ),
        ),
      ),
    );
    expect(find.byType(SegmentedButton<bool>), findsOneWidget);
    await tester.ensureVisible(find.text('Bilingual'));
    await tester.tap(find.text('Bilingual'));
    expect(selected, isTrue);
  });
  test('themes use compact monochrome surfaces and controls', () {
    final ThemeData light = AppTheme.light(UiLanguage.english);
    final ThemeData dark = AppTheme.dark(UiLanguage.chinese);
    expect(light.scaffoldBackgroundColor, Colors.white);
    expect(light.colorScheme.primary, const Color(0xFF303038));
    expect(light.colorScheme.onPrimary, Colors.white);
    expect(light.colorScheme.outlineVariant, const Color(0xFFE7E7EB));
    expect(light.colorScheme.onSurface, const Color(0xFF27272D));
    expect(dark.scaffoldBackgroundColor, const Color(0xFF151517));
    expect(dark.colorScheme.surfaceContainerHigh, const Color(0xFF1B1B1F));
    expect(dark.colorScheme.surfaceContainerHighest, const Color(0xFF232328));
    expect(dark.colorScheme.primary, const Color(0xFFE7E7EB));
    expect(dark.colorScheme.onPrimary, const Color(0xFF202024));
    for (final ThemeData theme in <ThemeData>[light, dark]) {
      final RoundedRectangleBorder button =
          theme.filledButtonTheme.style!.shape!.resolve(<WidgetState>{})!
              as RoundedRectangleBorder;
      expect(
        button.borderRadius.resolve(TextDirection.ltr).topLeft.x,
        inInclusiveRange(6, 8),
      );
      expect(theme.textTheme.bodyLarge!.fontSize, inInclusiveRange(13, 14));
      expect(theme.textTheme.bodySmall!.fontSize, 12);
    }
  });

  testWidgets(
    '800px shell has a narrow accessible icon rail with bottom settings',
    (tester) async {
      _viewport(tester, const Size(800, 600));
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byKey(AppShell.brandKey), findsOneWidget);
      expect(tester.getTopLeft(find.byKey(PageScaffold.scaffoldKey)).dx, 72);
      expect(find.byTooltip('Settings'), findsOneWidget);
      expect(tester.getCenter(find.byTooltip('Settings')).dy, greaterThan(500));
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Translate' &&
              widget.properties.selected == true,
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Theme'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('390px shell keeps bottom navigation at saved 1.3 text scale', (
    tester,
  ) async {
    _viewport(tester, const Size(390, 900));
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byKey(AppShell.brandKey), findsNothing);
    expect(
      MediaQuery.textScalerOf(tester.element(find.byType(AppShell))).scale(10),
      13,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'desktop shortcuts navigate and open the EPUB picker',
    (tester) async {
      _viewport(tester, const Size(800, 720));
      appRouter.go('/');
      addTearDown(() => appRouter.go('/'));
      int timesPicked = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
            translationDashboardProvider.overrideWith(
              (ref) => TranslationDashboardController(
                repository: ref.read(translationRepositoryProvider),
                epubPickerOverride: ({onWindowsNotice}) async {
                  timesPicked++;
                  return null;
                },
              ),
            ),
          ],
          child: const EpubTranslatorApp(),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> pressCtrl(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      String location() => appRouter.routeInformationProvider.value.uri.path;

      await pressCtrl(LogicalKeyboardKey.digit2);
      expect(location(), '/jobs');
      await pressCtrl(LogicalKeyboardKey.digit3);
      expect(location(), '/preview');
      await pressCtrl(LogicalKeyboardKey.digit4);
      expect(location(), '/settings');
      await pressCtrl(LogicalKeyboardKey.digit1);
      expect(location(), '/');
      await pressCtrl(LogicalKeyboardKey.comma);
      expect(location(), '/settings');

      final apiKey = find.byKey(const ValueKey<String>('settings-api-key'));
      await tester.ensureVisible(apiKey);
      await tester.tap(apiKey);
      await tester.pump();
      final editable = find.descendant(
        of: apiKey,
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);

      await pressCtrl(LogicalKeyboardKey.keyO);
      expect(location(), '/');
      expect(timesPicked, 1);
      await pressCtrl(LogicalKeyboardKey.keyO);
      expect(timesPicked, 2);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  for (final double width in <double>[390, 800, 1440]) {
    testWidgets('page frame and actions fit $width at 1.3 text scale', (
      tester,
    ) async {
      _viewport(tester, Size(width, 600));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(UiLanguage.english),
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 600),
              textScaler: TextScaler.linear(1.3),
            ),
            child: Scaffold(
              body: PageScaffold(
                title: 'Translation workspace',
                subtitle: 'Choose a book and review translation settings.',
                actions: <Widget>[
                  OutlinedButton(
                    onPressed: () {},
                    child: const Text('View jobs'),
                  ),
                  FilledButton(
                    onPressed: () {},
                    child: const Text('Choose EPUB'),
                  ),
                ],
                child: const SectionCard(
                  title: 'Import a book',
                  icon: Icons.book_outlined,
                  variant: SectionCardVariant.emphasis,
                  child: Text('Your book appears here.'),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(PageScaffold.headerKey), findsOneWidget);
      expect(find.byKey(PageScaffold.bodyKey), findsOneWidget);
      expect(find.text('Choose EPUB').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      final Material card = tester.widget(
        find.byKey(const ValueKey<String>('section-card-emphasis')),
      );
      expect(card.elevation, 0);
      expect(
        (card.shape! as RoundedRectangleBorder).borderRadius
            .resolve(TextDirection.ltr)
            .topLeft
            .x,
        lessThanOrEqualTo(10),
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).gradient != null,
        ),
        findsNothing,
      );
    });

    testWidgets('corrupt-settings notice is shown once and then consumed', (
      tester,
    ) async {
      _viewport(tester, const Size(800, 600));
      final ProviderContainer container = ProviderContainer(
        overrides: <Override>[
          settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
          sessionPathStoreProvider.overrideWithValue(MemorySessionPathStore()),
          jobHistoryStoreProvider.overrideWithValue(_MemoryJobHistoryStore()),
          settingsResetNoticeProvider.overrideWith(
            (ref) => (id: 7, backupPath: '/tmp/settings.json.bad-1'),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const EpubTranslatorApp(),
        ),
      );
      await tester.pump();

      // The pre-existing notice (fired before AppShell subscribed) is
      // picked up by the post-frame check and shown as a SnackBar.
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('settings.json.bad-1'), findsOneWidget);
      // Consume-once: the provider is cleared, so a later rebuild cannot
      // pop the notice a second time.
      expect(container.read(settingsResetNoticeProvider), isNull);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const EpubTranslatorApp(),
        ),
      );
      await tester.pump();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('empty preview opens the picker once but keeps a pending input', (
    tester,
  ) async {
    _viewport(tester, const Size(640, 320));
    appRouter.go('/preview');
    addTearDown(() => appRouter.go('/'));
    var calls = 0;
    late TranslationDashboardController controller;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(_MemorySettingsStore()),
          translationDashboardProvider.overrideWith(
            (ref) => controller = TranslationDashboardController(
              repository: ref.read(translationRepositoryProvider),
              epubPickerOverride: ({onWindowsNotice}) async {
                calls++;
                return null;
              },
            ),
          ),
        ],
        child: const EpubTranslatorApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.upload_file_outlined));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(appRouter.routeInformationProvider.value.uri.path, '/');
    controller.setInputPath('pending.epub');
    appRouter.go('/preview');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(appRouter.routeInformationProvider.value.uri.path, '/');
  });
  group('viewport regression', () {
    setUpAll(() async {
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
      for (final pair in [
        ('Segoe UI', 'segoeui.ttf'),
        ('Microsoft YaHei UI', 'msyh.ttc'),
        ('Microsoft YaHei', 'msyh.ttc'),
      ]) {
        final font = File('C:/Windows/Fonts/${pair.$2}');
        if (!font.existsSync()) continue;
        final loader = FontLoader(pair.$1)
          ..addFont(Future.value(ByteData.sublistView(font.readAsBytesSync())));
        await loader.load();
      }
    });
    for (final locale in ['en', 'zh']) {
      for (final size in [
        const Size(320, 640),
        const Size(360, 780),
        const Size(780, 360),
        const Size(1024, 720),
        const Size(640, 320),
        const Size(800, 400),
        const Size(1280, 720),
      ]) {
        for (final scale in [1.0, 1.5, 2.0]) {
          testWidgets(
            'screen matrix $locale ${size.width}x${size.height} scale=$scale',
            (tester) async {
              _viewport(tester, size);
              tester.platformDispatcher.localeTestValue = Locale(locale);
              tester.platformDispatcher.textScaleFactorTestValue = scale;
              addTearDown(tester.platformDispatcher.clearLocaleTestValue);
              addTearDown(
                tester.platformDispatcher.clearTextScaleFactorTestValue,
              );
              appRouter.go('/');
              await tester.pumpWidget(_app(systemScale: true));
              await tester.pumpAndSettle();
              for (final route in AppRoute.values) {
                appRouter.go(route.path);
                await tester.pumpAndSettle();
                final shell = tester.element(find.byType(AppShell).first);
                expect(Localizations.localeOf(shell).languageCode, locale);
                expect(
                  MediaQuery.textScalerOf(shell).scale(10.0),
                  closeTo(10 * scale, .01),
                );
                expect(tester.takeException(), isNull, reason: route.name);
                if (route == AppRoute.preview) {
                  final choose = find.byIcon(Icons.upload_file_outlined);
                  final button = find.ancestor(
                    of: choose,
                    matching: find.byWidgetPredicate((w) => w is FilledButton),
                  );
                  final bounds = tester.getRect(button);
                  final body = tester.getRect(find.byKey(PageScaffold.bodyKey));
                  expect(
                    body.contains(bounds.center),
                    isTrue,
                    reason: 'Preview action must be visible without scrolling',
                  );
                  expect(
                    bounds.bottom,
                    lessThanOrEqualTo(body.bottom + 0.5),
                    reason: 'Do not clip the bottom of the button',
                  );
                  expect(
                    choose.hitTestable(),
                    findsOneWidget,
                    reason: 'Open EPUB must be reachable',
                  );
                }
              }
              appRouter.go('/');
              await tester.pumpAndSettle();
            },
          );
        }
      }
    }
  });
}
