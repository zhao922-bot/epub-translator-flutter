import 'dart:io';

import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/preview/application/preview_block_reader.dart';
import 'package:epub_translator_flutter/features/preview/application/preview_provider.dart';
import 'package:epub_translator_flutter/features/preview/application/preview_reading_store.dart';
import 'package:epub_translator_flutter/features/preview/presentation/pages/preview_page.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_inspector.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_html_extractor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/memory_session_path_store.dart';
import 'support/epub_fixture_factory.dart';

class _TestSettingsStore extends SettingsStore {
  _TestSettingsStore(this.language);
  final UiLanguage language;

  @override
  Future<TranslationConfig> load() async =>
      TranslationConfig.defaults().copyWith(uiLanguage: language);
}

class _TestHistoryStore extends JobHistoryStore {
  @override
  Future<({List<TranslationJob> jobs, int clearedAt})>
  loadWithTombstone() async => (jobs: const <TranslationJob>[], clearedAt: 0);
}

InspectedChapter _chapter(String title, String source) =>
    const EpubHtmlExtractor().inspectChapterBytes(
      chapterPath: '$title.xhtml',
      bytes:
          '<html><head><title>$title</title></head><body>$source</body></html>'
              .codeUnits,
    );

Future<ProviderContainer> _openPreview(
  WidgetTester tester,
  List<InspectedChapter> chapters, {
  Size size = const Size(1200, 1000),
  UiLanguage language = UiLanguage.english,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      previewReadingProvider.overrideWith((_) => PreviewReadingStore()),
      settingsStoreProvider.overrideWithValue(_TestSettingsStore(language)),
      sessionPathStoreProvider.overrideWithValue(MemorySessionPathStore()),
      jobHistoryStoreProvider.overrideWithValue(_TestHistoryStore()),
    ],
  );
  addTearDown(container.dispose);
  final controller = container.read(translationDashboardProvider.notifier);
  controller.state = controller.state.copyWith(inspectedChapters: chapters);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: PreviewPage())),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  test('released block sources are loaded only when requested', () async {
    final dir = await Directory.systemTemp.createTemp('folio_preview_');
    addTearDown(() => dir.delete(recursive: true));
    final book = await makeBook(
      dir,
      'source',
      '<html xmlns="$ns"><body><p>Original</p></body></html>',
    );
    final result = await EpubInspector().inspect(
      inputPath: book.path,
      outputDirectory: dir.path,
      cancelToken: CancelToken(),
    );
    final chapter = result.chapters.firstWhere(
      (chapter) => chapter.path == 'OPS/c.xhtml',
    );
    final released = chapter.copyWith(
      originalHtml: '',
      translatedBody: 'Translation',
      blocks: [
        chapter.blocks.single.copyWith(
          sourceHtml: '',
          sourceText: '',
          translatedHtml: '<p>Translation</p>',
        ),
      ],
    );
    final reader = PreviewBlockReader(released, () => false);
    expect(await reader.read(0), (
      source: 'Original',
      translation: 'Translation',
    ));
    await book.delete();
    final missing = PreviewBlockReader(released, () => false);
    expect(await missing.read(0), (source: '', translation: 'Translation'));
  });
  testWidgets('narrow title opens the checklist and swipes respect book ends', (
    tester,
  ) async {
    final container = await _openPreview(tester, [
      _chapter('First story', '<p>First passage.</p>'),
      _chapter('Second story', '<p>Second passage.</p>'),
    ], size: const Size(360, 740));
    expect(find.byType(Checkbox), findsNothing);
    await tester.tap(find.text('First story'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Search chapters'),
      'Second',
    );
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsOneWidget);
    await tester.tap(find.text('Second story'));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('Second passage.'), findsOneWidget);
    Future<void> swipe(double dx) async {
      await tester.dragFrom(const Offset(180, 450), Offset(dx, 0));
      await tester.pumpAndSettle();
    }

    await swipe(-130);
    expect(container.read(previewSelectedIndexProvider), 1);
    await swipe(130);
    expect(find.text('First passage.'), findsOneWidget);
    await swipe(130);
    expect(container.read(previewSelectedIndexProvider), 0);
    await swipe(-130);
    expect(find.text('Second passage.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reader restores the passage per archive and preserves excerpt search',
    (tester) async {
      InspectedChapter story(String id) =>
          _chapter('Story', '<p>Opening.</p><p>Later.</p>').copyWith(
            sourceIdentity: EpubSourceIdentity(
              inputPath: 'same.epub',
              sha256: id,
            ),
          );
      final first = story('a');
      final second = story('b');
      final container = await _openPreview(tester, [
        first,
      ], size: const Size(360, 740));
      final dashboard = container.read(translationDashboardProvider.notifier);
      await tester.tap(find.byTooltip('Next passage'));
      await tester.pumpAndSettle();
      expect(find.text('Later.'), findsOneWidget);
      await tester.tap(find.text('Story'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Story'));
      await tester.pumpAndSettle();
      expect(find.text('Later.'), findsOneWidget);
      await tester.tap(find.byTooltip('Search excerpt'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Search excerpt'),
        'absent',
      );
      await tester.pumpAndSettle();
      expect(find.text('No matching text.'), findsOneWidget);
      await tester.tap(find.byTooltip('Read chapter'));
      await tester.pumpAndSettle();
      expect(find.text('Later.'), findsOneWidget);
      dashboard.state = dashboard.state.copyWith(inspectedChapters: [second]);
      await tester.pumpAndSettle();
      expect(find.text('Opening.'), findsOneWidget);
      dashboard.state = dashboard.state.copyWith(inspectedChapters: [first]);
      await tester.pumpAndSettle();
      expect(find.text('Later.'), findsOneWidget);
      await tester.tap(find.byTooltip('Previous passage'));
      await tester.pumpAndSettle();
      expect(find.text('Opening.'), findsOneWidget);
    },
  );

  testWidgets(
    'reading modes fall back for untranslated passages and retain typography',
    (tester) async {
      final chapter = _chapter('Story', '<p>Opening.</p><p>Later.</p>');
      await _openPreview(tester, [
        chapter.copyWith(
          translatedBody: 'Translated.',
          blocks: [
            chapter.blocks.first.copyWith(translatedHtml: '<p>Translated.</p>'),
            chapter.blocks.last,
          ],
        ),
      ], size: const Size(360, 740));
      expect(find.text('Opening.'), findsOneWidget);
      expect(find.text('Translated.'), findsOneWidget);
      await tester.tap(find.byTooltip('Reading settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Translation'));
      await tester.pumpAndSettle();
      final sliders = find.byType(Slider);
      tester.widget<Slider>(sliders.first).onChanged!(22);
      tester.widget<Slider>(sliders.last).onChanged!(20);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.text('Opening.'), findsNothing);
      expect(find.text('Translated.'), findsOneWidget);
      final style = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .style!;
      expect(style.fontSize, 22);
      expect(style.height, 2);
      await tester.tap(find.byTooltip('Next passage'));
      await tester.pumpAndSettle();
      expect(find.text('Later.'), findsOneWidget);
      await tester.tap(find.byTooltip('Previous passage'));
      await tester.pumpAndSettle();
      expect(find.text('Opening.'), findsNothing);
      expect(find.text('Translated.'), findsOneWidget);
    },
  );

  testWidgets(
    'Chinese reader pages past the excerpt and hides unavailable modes',
    (tester) async {
      final prefix = 'x' * previewPageSize;
      await _openPreview(
        tester,
        [_chapter('Story', '<p>$prefix final words.</p>')],
        size: const Size(360, 740),
        language: UiLanguage.chinese,
      );
      expect(find.text(prefix), findsOneWidget);
      await tester.tap(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('第 2 页'), findsOneWidget);
      expect(find.text(' final words.'), findsOneWidget);
      await tester.tap(find.byTooltip('阅读设置'));
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.textContaining('字号'), findsOneWidget);
      expect(find.textContaining('行距'), findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('chapter filters keep the selected index and inclusion', (
    tester,
  ) async {
    final container = await _openPreview(tester, [
      _chapter('First story', '<p>First passage.</p>'),
      _chapter(
        'Second story',
        '<p>Second passage.</p>',
      ).copyWith(degradedBlockCount: 1, reviewWarningBlockCount: 1),
    ]);
    expect(find.text('First passage.'), findsOneWidget);
    await tester.tap(find.text('Warnings only'));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsOneWidget);
    expect(container.read(previewSelectedIndexProvider), 0);
    expect(find.text('First passage.'), findsOneWidget);
    await tester.tap(find.text('Second story'));
    await tester.pumpAndSettle();
    expect(container.read(previewSelectedIndexProvider), 1);
    expect(find.text('Second passage.'), findsOneWidget);
    expect(find.text('1 degraded block'), findsWidgets);
    expect(find.text('1 block needs review'), findsWidgets);

    final search = find.widgetWithText(TextField, 'Search chapters');
    await tester.enterText(search, 'no such chapter');
    await tester.pumpAndSettle();
    expect(find.text('No matching chapters.'), findsOneWidget);
    expect(container.read(previewSelectedIndexProvider), 1);
    expect(find.text('Second passage.'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  });

  testWidgets('excerpt and bounded block pages highlight literal matches', (
    tester,
  ) async {
    final prefix = 'a' * 4000;
    final chapter = _chapter(
      'Long story',
      '<p>$prefix A+B ${'x' * 2200}</p>',
    ).copyWith(translatedBody: 'Translated A+B');
    final translated = chapter.copyWith(
      blocks: [
        chapter.blocks.single.copyWith(translatedHtml: '<p>Translated A+B</p>'),
      ],
    );
    await _openPreview(tester, [translated]);
    await tester.enterText(
      find.widgetWithText(TextField, 'Search excerpt'),
      'a+b',
    );
    await tester.pumpAndSettle();
    int highlightedMatches() => tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .expand((widget) => widget.textSpan?.children ?? const <InlineSpan>[])
        .whereType<TextSpan>()
        .where(
          (span) => span.text == 'A+B' && span.style?.backgroundColor != null,
        )
        .length;
    expect(highlightedMatches(), 2);

    await tester.tap(find.text('Browse blocks'));
    await tester.pumpAndSettle();
    expect(find.text('Block 1 of 1'), findsOneWidget);
    expect(find.text(prefix), findsOneWidget);
    await tester.tap(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    expect(find.text('Page 2'), findsOneWidget);
    final dialog = find.byType(Dialog);
    final passages = find.descendant(
      of: dialog,
      matching: find.byType(SelectableText),
    );
    final visibleBody = tester.widget<SelectableText>(passages.first).textSpan!;
    expect(visibleBody.toPlainText(), startsWith(' A+B'));
    expect(
      visibleBody.children!.whereType<TextSpan>().any(
        (span) => span.text == 'A+B' && span.style?.backgroundColor != null,
      ),
      isTrue,
    );
  });

  testWidgets(
    'narrow reader preserves search text across pinned height threshold',
    (tester) async {
      await _openPreview(tester, [
        _chapter('Story', '<p>Opening searchable text.</p>'),
      ], size: const Size(360, 740));
      await tester.tap(find.byTooltip('Search excerpt'));
      await tester.pumpAndSettle();
      final search = find.widgetWithText(TextField, 'Search excerpt');
      await tester.enterText(search, 'searchable');
      await tester.pumpAndSettle();
      // Shrink height below 220 * scale (simulating soft keyboard opening).
      tester.view.physicalSize = const Size(360, 180);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, 'searchable');
      tester.view.physicalSize = const Size(360, 740);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, 'searchable');
    },
  );
}
