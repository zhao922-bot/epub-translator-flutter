import 'package:epub_translator_flutter/features/settings/application/glossary_library_service.dart'
    show glossaryFilesProvider;
import 'package:epub_translator_flutter/features/settings/infrastructure/glossary_files.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/glossary_library_store.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/settings/presentation/widgets/glossary_library_dialog.dart';
import 'package:epub_translator_flutter/features/settings/presentation/widgets/settings_translation_section.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSettingsStore extends SettingsStore {
  _FakeSettingsStore(TranslationConfig initial) : config = initial;
  TranslationConfig config;
  bool failNextSave = false;

  @override
  Future<TranslationConfig> load() async => config;

  @override
  Future<void> save(
    TranslationConfig value, {
    Set<SettingsSecretSlot>? explicitSecretMutations,
  }) async {
    if (failNextSave) {
      failNextSave = false;
      throw StateError('Simulated save failure');
    }
    config = value;
  }
}

class _FakeGlossaryLibraryStore extends GlossaryLibraryStore {
  final List<GlossaryLibrary> items = [];
  int _seq = 1;

  @override
  Future<List<GlossaryLibrary>> list() async => List.unmodifiable(items);

  @override
  Future<GlossaryLibrary> save({
    required String name,
    required String content,
    String? id,
  }) async {
    final lower = name.trim().toLowerCase();
    for (final existing in items) {
      if (existing.id != id && existing.name.toLowerCase() == lower) {
        throw GlossaryLibraryError.duplicate;
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (id != null) {
      final index = items.indexWhere((item) => item.id == id);
      if (index < 0) throw GlossaryLibraryError.notFound;
      final updated = GlossaryLibrary(
        id: id,
        name: name.trim(),
        content: content.trim(),
        updatedAtMs: now,
      );
      items[index] = updated;
      return updated;
    }
    final created = GlossaryLibrary(
      id: (_seq++).toRadixString(16).padLeft(32, '0'),
      name: name.trim(),
      content: content.trim(),
      updatedAtMs: now,
    );
    items.add(created);
    return created;
  }

  @override
  Future<void> delete(String id) async {
    final before = items.length;
    items.removeWhere((item) => item.id == id);
    if (items.length == before) throw GlossaryLibraryError.notFound;
  }
}

class _NoRequests implements TranslationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected repository call');
}

class _Portable extends GlossaryFiles {
  GlossaryFormat? exported;
  @override
  Future<ImportedGlossary?> pick() async =>
      (name: 'Imported', content: 'name => 名字');
  @override
  Future<String?> save(GlossaryLibrary library, GlossaryFormat format) async {
    exported = format;
    return 'saved.tsv';
  }
}

void main() {
  late _Portable portable;
  Future<({_FakeSettingsStore settings, _FakeGlossaryLibraryStore libraries})>
  mount(WidgetTester tester, TranslationConfig initial) async {
    tester.view.physicalSize = const Size(1024, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final settings = _FakeSettingsStore(initial);
    final libraries = _FakeGlossaryLibraryStore();
    portable = _Portable();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(settings),
          glossaryLibraryStoreProvider.overrideWithValue(libraries),
          glossaryFilesProvider.overrideWithValue(portable),
          translationDashboardProvider.overrideWith(
            (ref) => TranslationDashboardController(repository: _NoRequests()),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: SettingsTranslationSection()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (settings: settings, libraries: libraries);
  }

  Future<void> press(WidgetTester tester, Finder button) async {
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'import requires confirmation and export does not change the active glossary',
    (tester) async {
      final env = await mount(
        tester,
        TranslationConfig.defaults().copyWith(
          uiLanguage: UiLanguage.english,
          lockedGlossary: 'active => 已有',
        ),
      );
      await press(tester, find.byType(ExpansionTile));
      await press(
        tester,
        find.byKey(const ValueKey('settings-glossary-libraries')),
      );
      await press(tester, find.byKey(const ValueKey('glossary-import')));
      expect(env.libraries.items, isEmpty);
      await press(
        tester,
        find.byKey(const ValueKey('glossary-library-save-confirm')),
      );
      expect(env.libraries.items.single.content, 'name => 名字');
      expect(env.libraries.items.single.name, 'Imported');
      await press(tester, find.byIcon(Icons.file_download_outlined));
      await press(tester, find.text('TSV'));
      expect(portable.exported, GlossaryFormat.tsv);
      expect(env.settings.config.lockedGlossary, 'active => 已有');
    },
  );

  testWidgets(
    'Chinese flow flushes pending glossary, saves, searches, edits, and deletes without clearing active glossary',
    (tester) async {
      final env = await mount(
        tester,
        TranslationConfig.defaults().copyWith(uiLanguage: UiLanguage.chinese),
      );
      await press(tester, find.byType(ExpansionTile));
      final field = find.byKey(const ValueKey('settings-locked-glossary'));
      await tester.ensureVisible(field);
      await tester.enterText(field, 'Frodo => 弗罗多');
      await tester.pump();

      await press(
        tester,
        find.byKey(const ValueKey('settings-glossary-libraries')),
      );
      expect(env.settings.config.lockedGlossary, 'Frodo => 弗罗多');

      await press(
        tester,
        find.byKey(const ValueKey('glossary-library-save-current')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('glossary-library-name-input')),
        '魔戒',
      );
      await press(
        tester,
        find.byKey(const ValueKey('glossary-library-save-confirm')),
      );
      expect(find.text('魔戒'), findsOneWidget);
      expect(env.libraries.items.single.content, 'Frodo => 弗罗多');

      await tester.enterText(
        find.byKey(const ValueKey('glossary-library-search')),
        '不存在',
      );
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的术语库。'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('glossary-library-search')),
        '魔戒',
      );
      await tester.pumpAndSettle();
      expect(find.text('1 条术语 · 0 条说明'), findsOneWidget);
      expect(find.text('魔戒'), findsNWidgets(2));

      await press(tester, find.text('编辑'));
      await tester.enterText(
        find.byKey(const ValueKey('glossary-library-name-input')),
        '中土世界',
      );
      await press(
        tester,
        find.byKey(const ValueKey('glossary-library-save-confirm')),
      );
      expect(env.libraries.items.single.name, '中土世界');

      await tester.enterText(
        find.byKey(const ValueKey('glossary-library-search')),
        '',
      );
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('删除术语库'));
      await press(
        tester,
        find.byKey(const ValueKey('glossary-library-delete-confirm')),
      );
      expect(env.libraries.items, isEmpty);
      expect(env.settings.config.lockedGlossary, 'Frodo => 弗罗多');
      await press(tester, find.text('关闭'));
    },
  );

  testWidgets(
    'English flow shows conflict preview, applies merge preferring library, and updates field',
    (tester) async {
      final env = await mount(
        tester,
        TranslationConfig.defaults().copyWith(
          uiLanguage: UiLanguage.english,
          lockedGlossary: 'Alice => 爱丽丝\nKeep formal',
        ),
      );
      await env.libraries.save(
        name: 'Series A',
        content: 'Alice => 阿丽丝\nBob => 鲍勃',
      );
      await press(tester, find.byType(ExpansionTile));
      await press(
        tester,
        find.byKey(const ValueKey('settings-glossary-libraries')),
      );
      await press(tester, find.text('Apply'));

      expect(find.textContaining('1 conflicting'), findsOneWidget);
      expect(find.textContaining('Alice: 爱丽丝 → 阿丽丝'), findsOneWidget);

      await press(tester, find.byKey(const ValueKey('glossary-merge-mode')));
      await press(tester, find.text('Merge (prefer library)').last);
      await press(
        tester,
        find.byKey(const ValueKey('glossary-library-apply-confirm')),
      );

      expect(find.byType(GlossaryLibraryDialog), findsNothing);
      expect(env.settings.config.lockedGlossary, contains('Alice => 阿丽丝'));
      expect(env.settings.config.lockedGlossary, contains('Bob => 鲍勃'));
      expect(env.settings.config.lockedGlossary, contains('Keep formal'));
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('settings-locked-glossary')),
            )
            .controller!
            .text,
        contains('Alice => 阿丽丝'),
      );
    },
  );

  testWidgets('apply failure displays inline error and keeps dialog open', (
    tester,
  ) async {
    final env = await mount(
      tester,
      TranslationConfig.defaults().copyWith(uiLanguage: UiLanguage.english),
    );
    await env.libraries.save(name: 'Fallback', content: 'Term => 术语');
    env.settings.failNextSave = true;

    await press(tester, find.byType(ExpansionTile));
    await press(
      tester,
      find.byKey(const ValueKey('settings-glossary-libraries')),
    );
    await press(tester, find.text('Apply'));
    await press(
      tester,
      find.byKey(const ValueKey('glossary-library-apply-confirm')),
    );

    expect(find.byType(GlossaryLibraryDialog), findsOneWidget);
    expect(
      find.text('Could not save the locked glossary. Please try again.'),
      findsOneWidget,
    );
    expect(env.settings.config.lockedGlossary, isEmpty);
    final field = tester.widget<TextFormField>(
      find.byKey(const ValueKey('settings-locked-glossary')),
    );
    expect(field.controller!.text, isEmpty);
    // Retrying after the transient failure succeeds without polluted preview.
    await press(tester, find.text('Apply'));
    expect(find.textContaining('1 new'), findsOneWidget);
    await press(
      tester,
      find.byKey(const ValueKey('glossary-library-apply-confirm')),
    );
    expect(find.byType(GlossaryLibraryDialog), findsNothing);
    expect(env.settings.config.lockedGlossary, 'Term => 术语');
  });
}
