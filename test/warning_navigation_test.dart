import 'dart:async';

import 'package:epub_translator_flutter/features/preview/application/preview_provider.dart';
import 'package:epub_translator_flutter/features/preview/presentation/pages/preview_page.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'helpers/memory_job_history_store.dart';
import 'helpers/memory_session_path_store.dart';

class _EnglishSettings extends SettingsStore {
  @override
  Future<TranslationConfig> load() async =>
      TranslationConfig.defaults().copyWith(uiLanguage: UiLanguage.english);
}

InspectedChapter _chapter(String name) => InspectedChapter(
  path: '$name.xhtml',
  title: name,
  body: '$name excerpt',
  originalHtml: '',
  blocks: [
    for (var i = 1; i <= 4; i++)
      ExtractedBlock(
        id: 'id$i',
        tagName: 'p',
        sourceHtml: '',
        sourceText: '$name paragraph $i',
      ),
  ],
  category: ChapterCategory.content,
  recommendedForTranslation: true,
  includeInTranslation: true,
);

final _book = [
  _chapter('Opening'),
  _chapter('First').copyWith(
    degradedBlockCount: 2,
    warningBlockIds: const ['id4', 'id2', 'id2', 'missing'],
  ),
  _chapter('Middle'),
  _chapter('Last').copyWith(reviewWarningBlockCount: 1),
];

Future<ProviderContainer> _open(
  WidgetTester tester, {
  String location = '/preview?warnings=1',
  Size size = const Size(1200, 1000),
  List<InspectedChapter>? chapters,
  Future<void>? recovery,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      settingsStoreProvider.overrideWithValue(_EnglishSettings()),
      jobHistoryStoreProvider.overrideWithValue(MemoryJobHistoryStore()),
      sessionPathStoreProvider.overrideWithValue(MemorySessionPathStore()),
      if (recovery != null)
        previewRecoveryProvider.overrideWith((ref) => recovery),
    ],
  );
  addTearDown(container.dispose);
  final controller = container.read(translationDashboardProvider.notifier);
  controller.state = controller.state.copyWith(
    inspectedChapters: chapters ?? _book,
  );
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: '/preview',
        pageBuilder: (_, _) =>
            const NoTransitionPage<void>(child: Scaffold(body: PreviewPage())),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  for (final size in [const Size(360, 740), const Size(1200, 900)]) {
    testWidgets(
      'explicit first warning opens the flagged passage once at $size',
      (tester) async {
        final recovery = Completer<void>();
        await _open(
          tester,
          location: '/preview?warnings=1&focus=block',
          size: size,
          recovery: recovery.future,
        );
        expect(find.byType(Dialog), findsOneWidget);
        expect(find.text('First paragraph 2'), findsOneWidget);
        await tester.binding.handlePopRoute();
        recovery.complete();
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsNothing);
        expect(find.text('View flagged block'), findsOneWidget);
      },
    );
  }
  testWidgets('a missing warning translation only describes that passage', (
    tester,
  ) async {
    final mixed = _book[1];
    final translated = mixed.blocks.first;
    await _open(
      tester,
      location: '/preview?warnings=1&focus=block',
      chapters: [
        mixed.copyWith(
          blocks: [
            translated.copyWith(translatedHtml: '<p>Translated opening</p>'),
            ...mixed.blocks.skip(1),
          ],
        ),
      ],
    );
    final missing = find.text('No translation is available for this passage.');
    expect(missing, findsOneWidget);
    await tester.tap(find.byTooltip('Previous block'));
    await tester.pumpAndSettle();
    expect(find.text('Translated opening'), findsOneWidget);
    expect(missing, findsNothing);
  });

  testWidgets('first warning skips a chapter with no matching paragraph', (
    tester,
  ) async {
    final c = await _open(
      tester,
      location: '/preview?warnings=1&focus=block',
      chapters: [_book.first, _book.last, _book[1]],
    );
    expect(c.read(previewSelectedIndexProvider), 2);
    expect(find.text('First paragraph 2'), findsOneWidget);
  });

  testWidgets('warning reader steps across chapters in both directions', (
    tester,
  ) async {
    final c = await _open(
      tester,
      location: '/preview?warnings=1&focus=block',
      chapters: [
        ..._book.take(3),
        _book.last.copyWith(
          warningBlockIds: const ['id3'],
          warningReasons: const {
            'id3': {BlockWarningReason.consistency},
          },
        ),
      ],
    );
    Future<void> step(String tooltip) async {
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byTooltip(tooltip),
        ),
      );
      await tester.pumpAndSettle();
    }

    expect(find.text('Flagged block 1 of 3'), findsOneWidget);
    expect(find.textContaining('Translation checks failed'), findsOneWidget);
    await step('Next warning');
    expect(find.text('First paragraph 4'), findsOneWidget);
    await step('Next warning');
    expect(c.read(previewSelectedIndexProvider), 3);
    expect(find.text('Last paragraph 3'), findsOneWidget);
    expect(find.text('Flagged block 3 of 3'), findsOneWidget);
    expect(find.textContaining('Check consistency'), findsOneWidget);
    await step('Previous warning');
    expect(find.text('First paragraph 4'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(c.read(previewSelectedIndexProvider), 1);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('unknown warning ids only select the relevant chapter', (
    tester,
  ) async {
    final c = await _open(
      tester,
      location: '/preview?warnings=1&focus=block',
      chapters: [
        _book.first,
        _book.last.copyWith(warningBlockIds: const ['unknown']),
      ],
    );
    expect(c.read(previewSelectedIndexProvider), 1);
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Browse blocks'), findsOneWidget);
  });
  testWidgets('direct link filters once and steps over clean chapters', (
    tester,
  ) async {
    final recovery = Completer<void>();
    final container = await _open(tester, recovery: recovery.future);
    expect(tester.widget<FilterChip>(find.byType(FilterChip)).selected, isTrue);
    expect(find.byType(Checkbox), findsNWidgets(2));
    expect(container.read(previewSelectedIndexProvider), 1);
    expect(find.text('First excerpt'), findsOneWidget);
    IconButton arrow(String label) => tester.widget<IconButton>(
      find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == label,
      ),
    );
    expect(arrow('Previous warning').onPressed, isNull);
    await tester.tap(find.byTooltip('Next warning'));
    await tester.pumpAndSettle();
    expect(container.read(previewSelectedIndexProvider), 3);
    expect(find.text('Last excerpt'), findsOneWidget);
    expect(find.text('View flagged block'), findsNothing);
    expect(find.text('Browse blocks'), findsOneWidget);
    expect(arrow('Next warning').onPressed, isNull);
    await tester.tap(find.text('Warnings only'));
    recovery.complete();
    await tester.pumpAndSettle();
    expect(container.read(previewSelectedIndexProvider), 3);
    expect(
      tester.widget<FilterChip>(find.byType(FilterChip)).selected,
      isFalse,
    );
    await tester.tap(find.byTooltip('Previous warning'));
    await tester.pumpAndSettle();
    expect(container.read(previewSelectedIndexProvider), 1);
    expect(
      container
          .read(translationDashboardProvider)
          .inspectedChapters
          .every((c) => c.includeInTranslation),
      isTrue,
    );
  });

  testWidgets('narrow preview opens flagged blocks in reading order', (
    tester,
  ) async {
    await _open(tester, size: const Size(360, 740));
    await tester.tap(find.text('View flagged block'));
    await tester.pumpAndSettle();
    expect(find.text('First paragraph 2'), findsOneWidget);
    expect(find.text('Block 2 of 4'), findsOneWidget);
    expect(find.text('Flagged block 1 of 2'), findsOneWidget);
    Finder inDialog(String tooltip) => find.descendant(
      of: find.byType(Dialog),
      matching: find.byTooltip(tooltip),
    );
    await tester.tap(inDialog('Next warning'));
    await tester.pumpAndSettle();
    expect(find.text('First paragraph 4'), findsOneWidget);
    await tester.tap(inDialog('Previous block'));
    await tester.pumpAndSettle();
    expect(find.text('First paragraph 3'), findsOneWidget);
    await tester.tap(inDialog('Previous warning'));
    await tester.pumpAndSettle();
    expect(find.text('First paragraph 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('clean book stays browsable until warnings arrive', (
    tester,
  ) async {
    final container = await _open(tester, chapters: [_book.first]);
    expect(find.text('Opening excerpt'), findsOneWidget);
    expect(find.byType(Checkbox), findsOneWidget);
    expect(find.byTooltip('Next warning'), findsNothing);
    final controller = container.read(translationDashboardProvider.notifier);
    controller.state = controller.state.copyWith(inspectedChapters: _book);
    await tester.pumpAndSettle();
    expect(container.read(previewSelectedIndexProvider), 1);
    expect(find.text('First excerpt'), findsOneWidget);
  });

  testWidgets('normal preview and manual filtering preserve selection', (
    tester,
  ) async {
    final container = await _open(tester, location: '/preview');
    expect(find.text('Opening excerpt'), findsOneWidget);
    expect(
      tester.widget<FilterChip>(find.byType(FilterChip)).selected,
      isFalse,
    );
    await tester.tap(find.text('Warnings only'));
    await tester.pumpAndSettle();
    expect(container.read(previewSelectedIndexProvider), 0);
    expect(find.text('Opening excerpt'), findsOneWidget);
  });
}
