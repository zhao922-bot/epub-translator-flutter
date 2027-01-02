import 'package:epub_translator_flutter/features/settings/application/api_profile.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/api_profile_store.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/settings/presentation/widgets/api_profiles_dialog.dart';
import 'package:epub_translator_flutter/features/settings/presentation/widgets/settings_api_section.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Settings extends SettingsStore {
  _Settings(UiLanguage language)
    : config = TranslationConfig.defaults().copyWith(
        uiLanguage: language,
        apiKey: 'current-fixture',
        deepseekApiKey: 'current-fixture',
      );
  TranslationConfig config;
  @override
  Future<TranslationConfig> load() async => config;
  @override
  Future<void> save(
    TranslationConfig value, {
    Set<SettingsSecretSlot>? explicitSecretMutations,
  }) async {
    config = value;
  }
}

class _Profiles extends ApiProfileStore {
  final entries = <String, ApiProfile>{};
  int activations = 0;
  int resolutions = 0;
  @override
  Future<TranslationConfig> resolve(
    String id,
    ApiProfile confirmed,
    TranslationConfig current,
  ) async {
    if (entries[id] != confirmed) throw ApiProfileError.changed;
    resolutions++;
    return confirmed.applyTo(current, 'other-fixture');
  }

  String? savedKey;
  @override
  Future<Map<String, ApiProfile?>> list() async => Map.of(entries);
  @override
  Future<String> save(
    String name,
    TranslationConfig config, {
    String? replace,
  }) async {
    final id = replace ?? 'new';
    savedKey = config.apiKey;
    entries[id] = ApiProfile.capture(name, config)!;
    return id;
  }

  @override
  Future<void> delete(String id) async {
    entries.remove(id);
  }

  bool failActivateWithReload = false;
  @override
  Future<void> activate({
    required SettingsStore settings,
    required TranslationConfig current,
    required String id,
    required ApiProfile confirmed,
    required bool Function() canCommit,
  }) async {
    if (failActivateWithReload) {
      failActivateWithReload = false;
      throw ApiProfileError.reload;
    }
    if (!canCommit() || entries[id] != confirmed) throw ApiProfileError.changed;
    activations++;
    await settings.save(confirmed.applyTo(current, 'other-fixture'));
  }
}

class _NoRequests implements TranslationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected repository call');
}

class _ConnectionOnly extends _NoRequests {
  final probes = <TranslationConfig>[];
  @override
  Future<String> testConnection({required TranslationConfig config}) async {
    probes.add(config);
    return config.apiKey;
  }
}

void main() {
  late _ConnectionOnly connection;
  final entry = find.byKey(const ValueKey('settings-api-profiles'));
  final confirm = find.byKey(const ValueKey('confirm-api-profile'));
  late _Profiles profiles;
  late _Settings settings;
  Future<void> mount(WidgetTester tester, UiLanguage language) async {
    tester.view.physicalSize = const Size(1024, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    settings = _Settings(language);
    profiles = _Profiles();
    connection = _ConnectionOnly();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(settings),
          apiProfileStoreProvider.overrideWithValue(profiles),
          translationRepositoryProvider.overrideWithValue(connection),
          translationDashboardProvider.overrideWith(
            (ref) => TranslationDashboardController(repository: _NoRequests()),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: SettingsApiSection()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, Finder button) async {
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'connection is explicit and a duplicate uses the saved credential without switching',
    (tester) async {
      await mount(tester, UiLanguage.english);
      profiles.entries['active'] = ApiProfile.capture('Home', settings.config)!;
      final other = settings.config.copyWith(
        apiKey: 'other-fixture',
        deepseekApiKey: 'other-fixture',
      );
      profiles.entries['second'] = ApiProfile.capture('Other', other)!;
      await press(tester, entry);
      expect(find.text('In use'), findsOneWidget);
      await press(tester, find.byTooltip('Test connection').last);
      expect(connection.probes, isEmpty);
      await press(tester, find.text('Cancel').last);
      expect(profiles.resolutions, 0);
      await press(tester, find.byTooltip('Test connection').last);
      await press(tester, find.widgetWithText(FilledButton, 'Test connection'));
      expect(find.text('Connected'), findsOneWidget);
      expect(connection.probes.single.apiKey, 'other-fixture');
      expect(find.textContaining('other-fixture'), findsNothing);
      await press(tester, find.byTooltip('Duplicate profile').last);
      await tester.enterText(
        find
            .descendant(
              of: find.byType(Form).last,
              matching: find.byType(TextFormField),
            )
            .last,
        'New name',
      );
      await press(tester, find.widgetWithText(FilledButton, 'Save').last);
      expect(profiles.savedKey, 'other-fixture');
      expect(profiles.entries['new']?.name, 'New name');
      expect(settings.config.apiKey, 'current-fixture');
      expect(connection.probes, hasLength(1));
      expect(profiles.activations, 0);
    },
  );

  testWidgets('switch waits for explicit approval of destination and model', (
    tester,
  ) async {
    await mount(tester, UiLanguage.english);
    const url = 'https://other.example/v1';
    final other = settings.config.copyWith(
      apiProviderSelection: ApiProviderSelection.custom,
      apiBaseUrl: url,
      customApiBaseUrl: url,
      model: 'other-model',
      customModel: 'other-model',
      apiKey: 'other-fixture',
      customApiKey: 'other-fixture',
    );
    await profiles.save('Travel', other);
    expect(find.text('Model profiles'), findsOneWidget);
    final keyField = find.byKey(const ValueKey('settings-api-key'));
    final editable = find.descendant(
      of: keyField,
      matching: find.byType(EditableText),
    );
    await press(
      tester,
      find.descendant(
        of: keyField,
        matching: find.byIcon(Icons.visibility_rounded),
      ),
    );
    expect(tester.widget<EditableText>(editable).obscureText, isFalse);
    await press(tester, entry);
    await press(tester, find.text('Switch'));
    expect(find.text('Switch to “Travel”?'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.data?.contains('Future requests') == true &&
            widget.data!.contains(url) &&
            widget.data!.contains('other-model'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('other-fixture'), findsNothing);
    expect(profiles.activations, 0);
    await press(tester, find.text('Cancel'));
    expect(profiles.activations, 0);
    expect(settings.config.apiKey, 'current-fixture');
    await press(tester, find.text('Switch'));
    await press(tester, confirm);
    expect(profiles.activations, 1);
    expect(settings.config.apiBaseUrl, url);
    expect(settings.config.apiKey, 'other-fixture');
    expect(find.byType(ApiProfilesDialog), findsNothing);
    expect(tester.widget<EditableText>(editable).obscureText, isTrue);
  });

  testWidgets(
    'Chinese save flushes pending key, update and delete leave current settings intact',
    (tester) async {
      await mount(tester, UiLanguage.chinese);
      expect(find.text('模型配置'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('settings-api-key')),
        'pending-fixture',
      );
      await tester.pump();
      await press(tester, entry);
      await press(tester, find.text('保存当前配置'));
      await tester.enterText(find.byType(TextFormField).last, '工作');
      await press(tester, find.text('保存'));
      expect(profiles.savedKey, 'pending-fixture');
      expect(find.text('工作'), findsOneWidget);
      await press(tester, find.text('用当前设置更新'));
      await tester.enterText(find.byType(TextFormField).last, '工作 2');
      await press(tester, find.text('覆盖'));
      expect(profiles.entries.values.single.name, '工作 2');
      await press(tester, find.byTooltip('删除配置'));
      expect(profiles.entries, isNotEmpty);
      await press(tester, confirm);
      expect(profiles.entries, isEmpty);
      expect(settings.config.apiKey, 'pending-fixture');
      expect(profiles.activations, 0);
      await press(tester, find.text('关闭'));
    },
  );

  testWidgets('reload error exposes Reload settings action in dialog', (
    tester,
  ) async {
    await mount(tester, UiLanguage.english);
    await profiles.save('Backup', settings.config);
    profiles.failActivateWithReload = true;
    await press(tester, entry);
    await press(tester, find.text('Switch'));
    await press(tester, confirm);
    expect(
      find.byKey(const ValueKey('reload-api-profile-settings')),
      findsOneWidget,
    );
    await press(
      tester,
      find.byKey(const ValueKey('reload-api-profile-settings')),
    );
    expect(
      find.byKey(const ValueKey('reload-api-profile-settings')),
      findsNothing,
    );
    await press(tester, find.text('Close'));
  });
}
