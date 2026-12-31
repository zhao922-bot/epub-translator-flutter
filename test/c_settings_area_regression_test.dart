import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:epub_translator_flutter/features/settings/application/reasoning_probe.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/model_catalog.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/reasoning_probe_client.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/reasoning_probe_store.dart';
import 'package:epub_translator_flutter/features/settings/application/custom_endpoint_template.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/settings/presentation/pages/settings_page.dart';
import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/api_provider_preset.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:epub_translator_flutter/shared/logging/app_logger.dart';
import 'package:epub_translator_flutter/shared/platform/native_platform_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';

import 'helpers/memory_session_path_store.dart';

class _Secrets implements SettingsSecretStore {
  final values = <SettingsSecretSlot, String>{};
  final writeErrors = <SettingsSecretSlot, Object>{};
  final readErrors = <SettingsSecretSlot, Object>{};
  int writes = 0;
  Future<String?> read(SettingsSecretSlot slot) async {
    if (readErrors[slot] case final error?) throw error;
    return values[slot];
  }

  Future<void> write(SettingsSecretSlot slot, String? value) async {
    writes++;
    if (writeErrors[slot] case final error?) throw error;
    if (value == null) {
      values.remove(slot);
    } else {
      values[slot] = value;
    }
  }

  @override
  Future<String?> readApiKey() => read(SettingsSecretSlot.legacy);
  @override
  Future<String?> readDeepSeekApiKey() => read(SettingsSecretSlot.deepSeek);
  @override
  Future<String?> readCustomApiKey() => read(SettingsSecretSlot.custom);
  @override
  Future<String?> readProxyAuthentication() => read(SettingsSecretSlot.proxy);
  @override
  Future<void> writeApiKey(String value) =>
      write(SettingsSecretSlot.legacy, value);
  @override
  Future<void> writeDeepSeekApiKey(String value) =>
      write(SettingsSecretSlot.deepSeek, value);
  @override
  Future<void> writeCustomApiKey(String value) =>
      write(SettingsSecretSlot.custom, value);
  @override
  Future<void> writeProxyAuthentication(String value) =>
      write(SettingsSecretSlot.proxy, value);
  @override
  Future<void> deleteApiKey() => write(SettingsSecretSlot.legacy, null);
  @override
  Future<void> deleteDeepSeekApiKey() =>
      write(SettingsSecretSlot.deepSeek, null);
  @override
  Future<void> deleteCustomApiKey() => write(SettingsSecretSlot.custom, null);
  @override
  Future<void> deleteProxyAuthentication() =>
      write(SettingsSecretSlot.proxy, null);
}

class _Catalog extends ModelCatalog {
  final requests = <TranslationConfig>[];
  final tokens = <CancelToken?>[];
  final results = <Completer<List<AvailableModel>>>[];
  @override
  Future<List<AvailableModel>> fetch(
    TranslationConfig config, {
    CancelToken? cancelToken,
  }) {
    requests.add(config);
    tokens.add(cancelToken);
    return results.removeAt(0).future;
  }
}

class _Probe extends ReasoningProbeClient {
  final runs = <ProbePlan>[];
  final tokens = <CancelToken>[];
  final results = <Completer<ProbeReport?>>[];

  @override
  Future<ProbeReport?> run(
    ProbePlan plan, {
    required Iterable<ProbeChoice> selected,
    required CancelToken cancelToken,
    void Function(int, int)? onProgress,
  }) {
    runs.add(plan);
    tokens.add(cancelToken);
    final chosen = plan.select(selected);
    onProgress?.call(1, 2 * chosen.length);
    if (results.isNotEmpty) return results.removeAt(0).future;
    return Future.value(
      ProbeReport(DateTime.utc(2026, 12, 28, 3, 45), [
        for (final option in chosen)
          ProbeRow(
            option,
            List.filled(
              2,
              ProbeSample.count(
                option.off
                    ? 0
                    : option.value == 'low'
                    ? 23
                    : 121,
              ),
            ),
          ),
      ]),
    );
  }
}

class _ProbeHistory extends ReasoningProbeStore {
  final saved = <String, ProbeReport>{};
  bool failWrite = false;
  @override
  Future<ProbeReport?> load(TranslationConfig config) async =>
      saved[config.reasoningRoute];
  @override
  Future<void> save(TranslationConfig config, ProbeReport report) async {
    if (failWrite) throw StateError('secret storage path');
    saved[config.reasoningRoute] = report;
  }

  @override
  Future<void> clear(TranslationConfig config) async {
    saved.remove(config.reasoningRoute);
  }
}

class _DelayedStore extends SettingsStore {
  final loading = Completer<TranslationConfig>();
  final saved = <TranslationConfig>[];
  @override
  Future<TranslationConfig> load() => loading.future;
  @override
  Future<void> save(
    TranslationConfig config, {
    Set<SettingsSecretSlot>? explicitSecretMutations,
  }) async {
    saved.add(config);
  }
}

class _History extends JobHistoryStore {
  @override
  Future<({List<TranslationJob> jobs, int clearedAt})>
  loadWithTombstone() async => (jobs: <TranslationJob>[], clearedAt: 0);
}

class _Repository implements TranslationRepository {
  final tested = <TranslationConfig>[];
  @override
  Future<String> testConnection({required TranslationConfig config}) async {
    tested.add(config);
    return 'Connected';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<File> _file() async {
  final dir = await Directory.systemTemp.createTemp('c_settings_');
  addTearDown(() => dir.delete(recursive: true));
  return File('${dir.path}/settings.json');
}

ProviderContainer _container(
  SettingsStore store, {
  _Repository? repository,
  ModelCatalog? catalog,
  _Probe? probe,
  _ProbeHistory? probeHistory,
}) {
  final container = ProviderContainer(
    overrides: [
      settingsStoreProvider.overrideWithValue(store),
      jobHistoryStoreProvider.overrideWithValue(_History()),
      sessionPathStoreProvider.overrideWithValue(MemorySessionPathStore()),
      if (catalog != null) modelCatalogProvider.overrideWithValue(catalog),
      if (probe != null) reasoningProbeClientProvider.overrideWithValue(probe),
      if (probeHistory != null)
        reasoningProbeStoreProvider.overrideWithValue(probeHistory),
      if (repository != null)
        settingsRepositoryProvider.overrideWithValue(repository),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> _page(WidgetTester tester, ProviderContainer container) =>
    tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: SettingsPage())),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'connection fields keep typed identifiers and flag full-width URL punctuation',
    (tester) async {
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(uiLanguage: UiLanguage.english),
        );
      final repository = _Repository();
      final container = _container(store, repository: repository);
      await container.read(settingsProvider.notifier).ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      Finder field(String name) => find.byKey(ValueKey('settings-$name'));
      EditableText editable(String name) => tester.widget<EditableText>(
        find.descendant(of: field(name), matching: find.byType(EditableText)),
      );
      for (final name in ['api-base-url', 'model', 'api-key', 'http-proxy']) {
        final input = editable(name);
        expect(
          input.keyboardType,
          name == 'api-key' ? TextInputType.visiblePassword : TextInputType.url,
        );
        expect(input.autocorrect, isFalse);
        expect(input.enableSuggestions, isFalse);
        expect(input.smartDashesType, SmartDashesType.disabled);
        expect(input.smartQuotesType, SmartQuotesType.disabled);
      }
      const typed = 'https：／／example。test／v1';
      await tester.enterText(field('api-base-url'), typed);
      await tester.pumpAndSettle();
      expect(find.textContaining('full-width punctuation'), findsOneWidget);
      expect(editable('api-base-url').controller.text, typed);
      await tester.enterText(field('api-base-url'), 'https://example.test/v1');
      await tester.pumpAndSettle();
      expect(find.textContaining('full-width punctuation'), findsNothing);
      expect(repository.tested, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'model changes remember reasoning by endpoint and ID across a settings round trip',
    () async {
      final store = _DelayedStore()
        ..loading.complete(TranslationConfig.defaults());
      final container = _container(store);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      await controller.setReasoningEffort(ModelReasoningEffort.max);
      await controller.setThinkingMode(ModelThinkingMode.enabled);
      await controller.setModel('unseen');
      expect(store.saved.last.reasoningEffort, ModelReasoningEffort.automatic);
      expect(store.saved.last.thinkingMode, ModelThinkingMode.automatic);
      expect(store.saved.last.capabilities.reasoningParameters, isEmpty);
      await controller.setApiBaseUrl('https://other.example/v1');
      await controller.setModel('deepseek-v4-flash');
      expect(store.saved.last.capabilities.reasoningParameters, isEmpty);
      final custom = CustomReasoningParameters.forEndpoint(
        baseUrl: store.saved.last.apiBaseUrl,
        model: store.saved.last.model,
        field: CustomReasoningField.thinkingBudget,
        value: '2048',
      )!;
      await controller.setCustomReasoning(custom);
      await controller.applyApiProviderPreset(ApiProviderPreset.deepseek);
      expect(store.saved.last.model, 'unseen');
      expect(store.saved.last.reasoningEffort, ModelReasoningEffort.automatic);
      await controller.setModel('deepseek-flash');
      expect(store.saved.last.reasoningEffort, ModelReasoningEffort.max);
      expect(store.saved.last.thinkingMode, ModelThinkingMode.enabled);
      final json = store.saved.last.toJson();
      expect(
        jsonEncode(json['modelReasoning']),
        isNot(contains('other.example')),
      );
      final loaded = _DelayedStore()
        ..loading.complete(TranslationConfig.fromJson(json));
      final restored = _container(loaded).read(settingsProvider.notifier);
      await restored.ready;
      await restored.applyApiProviderPreset(ApiProviderPreset.custom);
      expect(loaded.saved.last.capabilities.reasoningParameters, {
        'thinking_budget': 2048,
      });
      await restored.setModel('other');
      expect(loaded.saved.last.capabilities.reasoningParameters, isEmpty);
      await restored.setModel('deepseek-v4-flash');
      expect(loaded.saved.last.capabilities.reasoningParameters, {
        'thinking_budget': 2048,
      });
    },
  );

  testWidgets(
    'manual cross-origin change requires a choice and keeps keys off the new route',
    (tester) async {
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(
            apiKey: 'private-demo',
            deepseekApiKey: 'private-demo',
          ),
        );
      final catalog = _Catalog();
      final container = _container(store, catalog: catalog);
      await container.read(settingsProvider.notifier).ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      final url = find.byKey(const ValueKey('settings-api-base-url'));
      await tester.ensureVisible(url);
      await tester.enterText(url, 'https://other.example/v1');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('https://other.example'), findsWidgets);
      expect(catalog.requests, isEmpty);
      await tester.tap(find.byKey(const ValueKey('endpoint-cancel')));
      await tester.pumpAndSettle();
      expect(
        container.read(settingsProvider).apiBaseUrl,
        'https://api.deepseek.com',
      );
      expect(container.read(settingsProvider).apiKey, 'private-demo');
      await tester.enterText(url, 'https://other.example/v1');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('endpoint-without-key')));
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).apiKey, isEmpty);
      expect(container.read(settingsProvider).customApiKey, isEmpty);
      expect(container.read(settingsProvider).deepseekApiKey, 'private-demo');
      expect(catalog.requests, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'path changes preserve credentials but scheme, host and port changes detach them',
    () async {
      final store = _DelayedStore()
        ..loading.complete(TranslationConfig.defaults());
      final container = _container(store);
      final settings = container.read(settingsProvider.notifier);
      await settings.ready;
      await settings.setApiBaseUrl('https://a.test:443/prefix');
      await settings.setApiKey('demo');
      await settings.setApiBaseUrl('https://A.test/other');
      expect(settings.state.apiKey, 'demo');
      for (final address in [
        'http://a.test',
        'http://a.test:8080',
        'http://b.test:8080',
      ]) {
        await settings.setApiKey('demo');
        await settings.setApiBaseUrl(address);
        expect(settings.state.apiKey, isEmpty, reason: address);
      }
    },
  );

  testWidgets(
    'fetch is explicit, uses pending URL and key, filters and applies an unseen model',
    (tester) async {
      final catalog = _Catalog();
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(
            apiProviderSelection: ApiProviderSelection.custom,
            model: '',
          ),
        );
      final container = _container(store, catalog: catalog);
      await container.read(settingsProvider.notifier).ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      final fetch = find.byKey(const ValueKey('settings-fetch-models'));
      final url = find.byKey(const ValueKey('settings-api-base-url'));
      final key = find.byKey(const ValueKey('settings-api-key'));
      expect(find.byType(DropdownButton<ModelReasoningEffort>), findsOneWidget);
      expect(catalog.requests, isEmpty);
      await tester.enterText(url, 'https://openrouter.ai/api/v1');
      await tester.enterText(key, 'fixture-key');
      final data = Completer<List<AvailableModel>>();
      catalog.results.add(data);
      await tester.ensureVisible(fetch);
      await tester.tap(fetch);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(catalog.requests.single.apiKey, 'fixture-key');
      expect(
        catalog.requests.single.apiBaseUrl,
        'https://openrouter.ai/api/v1',
      );
      expect(catalog.requests.single.model, isEmpty);
      final info = ModelEffortInfo.fromModel(
        Uri.parse(catalog.requests.single.apiBaseUrl),
        {
          'reasoning': {
            'supported_efforts': ['low', 'high', 'ultra'],
            'mandatory': true,
          },
        },
      );
      data.complete([
        const AvailableModel('older-model'),
        AvailableModel('lab/Future', effortInfo: info),
      ]);
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('settings-model-search'));
      await tester.enterText(search, 'fUTU');
      await tester.pumpAndSettle();
      expect(find.text('older-model'), findsNothing);
      await tester.tap(find.text('lab/Future'));
      await tester.pumpAndSettle();
      final active = container.read(settingsProvider);
      expect(active.model, 'lab/Future');
      expect(active.customModel, 'lab/Future');
      expect(find.text('lab/Future'), findsOneWidget);
      expect(active.capabilities.requiresThinking, isTrue);
      expect(find.byType(DropdownButton<ModelThinkingMode>), findsNothing);
      final allLevels = find.byType(DropdownButton<Object>);
      await tester.ensureVisible(allLevels);
      await tester.tap(allLevels);
      await tester.pumpAndSettle();
      expect(find.text('Low'), findsWidgets);
      expect(find.text('Disabled'), findsNothing);
      await tester.tap(find.text('ultra').last);
      await tester.pumpAndSettle();
      expect(store.saved.last.capabilities.reasoningParameters, {
        'reasoning': {'effort': 'ultra'},
      });
      expect(tester.takeException(), isNull);
      expect(catalog.requests, hasLength(1));
    },
  );

  testWidgets(
    'closing discovery cancels it and late results never change the model',
    (tester) async {
      final catalog = _Catalog();
      final pending = Completer<List<AvailableModel>>();
      catalog.results.add(pending);
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(apiKey: 'fake'),
        );
      final container = _container(store, catalog: catalog);
      await container.read(settingsProvider.notifier).ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      final fetch = find.byKey(const ValueKey('settings-fetch-models'));
      await tester.ensureVisible(fetch);
      await tester.tap(fetch);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(catalog.requests, hasLength(1));
      await tester.tap(find.byKey(const ValueKey('settings-close-models')));
      await tester.pumpAndSettle();
      expect(catalog.tokens.single!.isCancelled, isTrue);
      pending.complete([const AvailableModel('late')]);
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).model, 'deepseek-flash');
      expect(find.text('late'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  Future<void> probeTap(WidgetTester tester, String name) async {
    final finder = find.byKey(ValueKey('probe-$name'));
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a paid reasoning probe requires confirmation every time and reopens saved evidence offline',
    (tester) async {
      tester.view.physicalSize = const Size(340, 735);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.25;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final probe = _Probe();
      final history = _ProbeHistory();
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(
            uiLanguage: UiLanguage.chinese,
            model: 'deepseek-flash',
            apiKey: 'offline-key-12345',
          ),
        );
      final container = _container(store, probe: probe, probeHistory: history);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      expect(probe.runs, isEmpty);
      await probeTap(tester, 'open');
      expect(probe.runs, isEmpty);
      expect(find.textContaining('最多 6 次'), findsOneWidget);
      expect(find.textContaining('可能产生费用'), findsWidgets);
      expect(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.textContaining('offline-key-12345'),
        ),
        findsNothing,
      );
      final keyInput = find.byWidgetPredicate(
        (widget) =>
            widget is EditableText &&
            widget.controller.text == 'offline-key-12345',
      );
      expect(tester.widget<EditableText>(keyInput).obscureText, isTrue);
      await probeTap(tester, 'close');
      expect(probe.runs, isEmpty);
      await probeTap(tester, 'open');
      await probeTap(tester, 'choice-max');
      expect(find.textContaining('最多 4 次'), findsOneWidget);
      await probeTap(tester, 'choice-high');
      expect(probe.runs, isEmpty);
      await probeTap(tester, 'confirm');
      expect(probe.runs, hasLength(1));
      expect(history.saved, hasLength(1));
      expect(find.textContaining('已验证'), findsWidgets);
      expect(find.textContaining('0 / 0'), findsWidgets);
      expect(find.textContaining('121 / 121'), findsWidgets);
      expect(find.byKey(const ValueKey('probe-confirm')), findsNothing);
      await probeTap(tester, 'close');
      await probeTap(tester, 'open');
      expect(probe.runs, hasLength(1));
      expect(find.textContaining('已验证'), findsWidgets);
      await probeTap(tester, 'again');
      expect(find.textContaining('可能产生费用'), findsWidgets);
      expect(probe.runs, hasLength(1));
      await probeTap(tester, 'close');
      await controller.setModel('deepseek-v4-pro');
      await tester.pumpAndSettle();
      await probeTap(tester, 'open');
      expect(find.byKey(const ValueKey('probe-again')), findsNothing);
      expect(probe.runs, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'paid checks cancel on dismissal or connection changes, ignoring late results',
    (tester) async {
      final probe = _Probe();
      final history = _ProbeHistory();
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(
            uiLanguage: UiLanguage.english,
            model: 'deepseek-flash',
            apiKey: 'fake-key',
          ),
        );
      final container = _container(store, probe: probe, probeHistory: history);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      for (final action in ['cancel', 'back', 'credentials']) {
        final delayed = Completer<ProbeReport?>();
        probe.results.add(delayed);
        await probeTap(tester, 'open');
        expect(find.textContaining('may incur charges'), findsWidgets);
        await probeTap(tester, 'confirm');
        expect(find.byKey(const ValueKey('probe-confirm')), findsNothing);
        final plan = probe.runs.last;
        if (action == 'cancel') {
          await probeTap(tester, 'cancel');
        } else if (action == 'back') {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        } else {
          await controller.setApiKey('a-new-key');
          await tester.pumpAndSettle();
          await controller.setApiKey('fake-key');
          await tester.pumpAndSettle();
        }
        expect(probe.tokens.last.isCancelled, isTrue);
        delayed.complete(
          ProbeReport(DateTime.now(), [
            for (final c in plan.defaults)
              ProbeRow(c, List.filled(2, const ProbeSample.count(0))),
          ]),
        );
        await tester.pumpAndSettle();
        expect(history.saved, isEmpty);
        final close = find.byKey(const ValueKey('probe-close'));
        if (close.evaluate().isNotEmpty) await probeTap(tester, 'close');
      }
      expect(probe.runs, hasLength(3));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unknown trial protocols are opt-in and retrying a failed save never rebills',
    (tester) async {
      final probe = _Probe();
      final history = _ProbeHistory()..failWrite = true;
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(
            uiLanguage: UiLanguage.chinese,
            apiProviderSelection: ApiProviderSelection.custom,
            apiBaseUrl: 'https://relay.example/v1?region=hidden',
            model: 'unlisted-test',
            apiKey: 'offline-key-5678',
          ),
        );
      final container = _container(store, probe: probe, probeHistory: history);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      await probeTap(tester, 'open');
      expect(find.byKey(const ValueKey('probe-confirm')), findsNothing);
      expect(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.textContaining('region=hidden'),
        ),
        findsNothing,
      );
      final trial = find.byType(DropdownButton<ProbeDialect>);
      await tester.ensureVisible(trial);
      await tester.tap(trial);
      await tester.pumpAndSettle();
      await tester.tap(find.text('enable_thinking').last);
      await tester.pumpAndSettle();
      expect(probe.runs, isEmpty);
      await probeTap(tester, 'confirm');
      expect(find.textContaining('secret storage path'), findsNothing);
      expect(history.saved, isEmpty);
      history.failWrite = false;
      await probeTap(tester, 'save');
      expect(history.saved, hasLength(1));
      expect(probe.runs, hasLength(1));
      await probeTap(tester, 'clear');
      expect(history.saved, hasLength(1));
      await probeTap(tester, 'clear-confirm');
      expect(history.saved, isEmpty);
      expect(probe.runs, hasLength(1));
      expect(
        container.read(settingsProvider).capabilities.reasoningParameters,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'model picker retries, fits a narrow screen and rejects stale results',
    (tester) async {
      tester.view.physicalSize = const Size(340, 730);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final catalog = _Catalog();
      final failed = Completer<List<AvailableModel>>();
      final retried = Completer<List<AvailableModel>>();
      catalog.results.addAll([failed, retried]);
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(uiLanguage: UiLanguage.chinese),
        );
      final container = _container(store, catalog: catalog);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      final fetch = find.byKey(const ValueKey('settings-fetch-models'));
      await tester.ensureVisible(fetch);
      await tester.tap(fetch);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      failed.completeError(ModelCatalogError.timeout);
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试'));
      await tester.pump();
      retried.complete(const [
        AvailableModel('deepseek-flash'),
        AvailableModel('deepseek-v4-pro'),
      ]);
      await tester.pumpAndSettle();
      expect(catalog.requests, hasLength(2));
      expect(
        tester
            .getSize(
              find
                  .descendant(
                    of: find.byType(Dialog),
                    matching: find.byType(Material),
                  )
                  .first,
            )
            .height,
        lessThan(490),
      );
      final search = find.byKey(const ValueKey('settings-model-search'));
      await tester.enterText(search, 'pro');
      tester.view.viewInsets = const FakeViewPadding(bottom: 382);
      await tester.pumpAndSettle();
      expect(find.text('deepseek-v4-pro'), findsOneWidget);
      await controller.setApiKey('replacement-fixture');
      await tester.pumpAndSettle();
      expect(find.text('deepseek-v4-pro'), findsNothing);
      expect(find.textContaining('重新获取'), findsOneWidget);
      expect(container.read(settingsProvider).model, isNot('deepseek-v4-pro'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shows only a switch on a switch-only route and no off for mandatory R1',
    (tester) async {
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(
            apiProviderSelection: ApiProviderSelection.custom,
            apiBaseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
            model: 'qwen3.6-plus',
            uiLanguage: UiLanguage.english,
          ),
        );
      final container = _container(store);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      final mode = find.byType(DropdownButton<ModelThinkingMode>);
      expect(mode, findsOneWidget);
      expect(find.byType(DropdownButton<ModelReasoningEffort>), findsNothing);
      await tester.ensureVisible(mode);
      await tester.tap(mode);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Disabled').last);
      await tester.pumpAndSettle();
      expect(
        container.read(settingsProvider).capabilities.reasoningParameters,
        {'enable_thinking': false},
      );
      await controller.setModel('deepseek-r1-distill-qwen-32b');
      await tester.pumpAndSettle();
      expect(mode, findsNothing);
      expect(find.text('Thinking required'), findsOneWidget);
      expect(find.text('Configure custom reasoning'), findsNothing);
      expect(
        container.read(settingsProvider).capabilities.reasoningParameters,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('new router models can declare a budget without an off switch', (
    tester,
  ) async {
    final store = _DelayedStore()
      ..loading.complete(
        TranslationConfig.defaults().copyWith(
          apiProviderSelection: ApiProviderSelection.custom,
          apiBaseUrl: 'https://openrouter.ai/api/v1',
          model: 'test/next',
          uiLanguage: UiLanguage.english,
        ),
      );
    final container = _container(store);
    final controller = container.read(settingsProvider.notifier);
    await controller.ready;
    final cfg = container.read(settingsProvider);
    await controller.setModel(
      cfg.model,
      fetchedFor: cfg,
      advertised: ModelEffortInfo.fromModel(Uri.parse(cfg.apiBaseUrl), {
        'reasoning': {'mandatory': true, 'supports_max_tokens': true},
      }),
    );
    await _page(tester, container);
    await tester.pumpAndSettle();
    expect(find.byType(DropdownButton<ModelThinkingMode>), findsNothing);
    final budget = find.byKey(const ValueKey('settings-reasoning-budget'));
    await tester.ensureVisible(budget);
    await tester.tap(budget);
    await tester.pumpAndSettle();
    expect(find.byType(DropdownButton<CustomReasoningField>), findsNothing);
    final input = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextFormField),
    );
    await tester.enterText(input, '1024');
    await tester.pump();
    await tester.tap(find.text('Apply parameter'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).capabilities.reasoningParameters, {
      'reasoning': {'max_tokens': 1024},
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an ID-only model accepts a documented future level scoped to that ID',
    (tester) async {
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(
            apiProviderSelection: ApiProviderSelection.custom,
            apiBaseUrl: 'https://custom.example/v1',
            model: 'unknown',
            uiLanguage: UiLanguage.english,
          ),
        );
      final container = _container(store);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      final custom = find.text('Configure custom reasoning');
      await tester.ensureVisible(custom);
      await tester.tap(custom);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(DropdownButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Other level…').last);
      await tester.pumpAndSettle();
      final input = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(input, 'ultra_next');
      await tester.pump();
      await tester.tap(find.text('Apply parameter'));
      await tester.pumpAndSettle();
      final active = container.read(settingsProvider);
      expect(active.capabilities.reasoningParameters, {
        'reasoning_effort': 'ultra_next',
      });
      await controller.setModel('unknown', fetchedFor: active);
      expect(
        container.read(settingsProvider).capabilities.reasoningParameters,
        {'reasoning_effort': 'ultra_next'},
      );
      await controller.setModel('other');
      expect(
        container.read(settingsProvider).capabilities.reasoningParameters,
        isEmpty,
      );
      await controller.setModel('unknown');
      await tester.pumpAndSettle();
      expect(
        container.read(settingsProvider).capabilities.reasoningParameters,
        {'reasoning_effort': 'ultra_next'},
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an explicitly empty list cannot offer ignored manual controls', (
    tester,
  ) async {
    final store = _DelayedStore()
      ..loading.complete(
        TranslationConfig.defaults().copyWith(
          apiProviderSelection: ApiProviderSelection.custom,
          apiBaseUrl: 'https://openrouter.ai/api/v1',
          model: 'lab/fixed',
          uiLanguage: UiLanguage.english,
        ),
      );
    final container = _container(store);
    final controller = container.read(settingsProvider.notifier);
    await controller.ready;
    final cfg = container.read(settingsProvider);
    await controller.setModel(
      cfg.model,
      fetchedFor: cfg,
      advertised: ModelEffortInfo.fromModel(Uri.parse(cfg.apiBaseUrl), {
        'reasoning': {'supported_efforts': []},
      }),
    );
    await _page(tester, container);
    await tester.pumpAndSettle();
    expect(find.byType(DropdownButton<ModelReasoningEffort>), findsNothing);
    expect(find.text('Configure custom reasoning'), findsNothing);
    expect(find.textContaining('No adjustable reasoning'), findsOneWidget);
  });

  testWidgets(
    'switching thinking off hides effort and restores the chosen level when enabled',
    (tester) async {
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(
            model: 'deepseek-v4-pro',
            reasoningEffort: ModelReasoningEffort.max,
            uiLanguage: UiLanguage.english,
          ),
        );
      final container = _container(store);
      await container.read(settingsProvider.notifier).ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      final mode = find.byType(DropdownButton<ModelThinkingMode>);
      final level = find.byType(DropdownButton<ModelReasoningEffort>);
      for (final value in ['Disabled', 'Enabled']) {
        await tester.ensureVisible(mode);
        await tester.tap(mode);
        await tester.pumpAndSettle();
        await tester.tap(find.text(value).last);
        await tester.pumpAndSettle();
        expect(level, value == 'Disabled' ? findsNothing : findsOneWidget);
        final parameters = container
            .read(settingsProvider)
            .capabilities
            .reasoningParameters;
        expect(parameters['thinking'], {'type': value.toLowerCase()});
        expect(
          parameters['reasoning_effort'],
          value == 'Disabled' ? null : 'max',
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('settings saves opt-in mode and shows model-specific reasoning', (
    tester,
  ) async {
    final store = _DelayedStore()
      ..loading.complete(
        TranslationConfig.defaults().copyWith(
          apiBaseUrl: 'https://api.openai.com/v1',
          model: 'gpt-5.4',
          apiProviderSelection: ApiProviderSelection.custom,
        ),
      );
    final container = _container(store);
    final controller = container.read(settingsProvider.notifier);
    await controller.ready;
    await _page(tester, container);
    await tester.pumpAndSettle();

    final saving = find.byKey(const ValueKey('settings-token-saving-mode'));
    await tester.ensureVisible(saving);
    expect(tester.widget<SwitchListTile>(saving).value, isFalse);
    await tester.tap(saving);
    await tester.pumpAndSettle();
    expect(store.saved.last.tokenSavingMode, isTrue);
    expect(store.saved.last.residualQualityCheck, isTrue);
    expect(
      container.read(translationDashboardProvider).config.tokenSavingMode,
      isTrue,
    );

    final advanced = find.byType(ExpansionTile);
    await tester.ensureVisible(advanced);
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    final choices = find.byType(DropdownButton<ModelReasoningEffort>);
    await tester.ensureVisible(choices);
    await tester.tap(choices);
    await tester.pumpAndSettle();
    expect(find.text('Medium'), findsWidgets);
    expect(find.text('Extra high (xhigh)'), findsWidgets);
    expect(find.text('Maximum (max)'), findsNothing);
    expect(find.text('Thinking mode'), findsNothing);
    await tester.tap(find.text('Provider default').last);
    await tester.pumpAndSettle();
    expect(
      store.saved.last.reasoningEffort,
      ModelReasoningEffort.providerDefault,
    );

    await controller.setModel('unregistered-model');
    await tester.pumpAndSettle();
    await tester.ensureVisible(choices);
    await tester.tap(choices);
    await tester.pumpAndSettle();
    expect(find.text('Medium'), findsNothing);
    expect(find.text('Extra high (xhigh)'), findsNothing);
    expect(find.text('Provider default'), findsWidgets);
    await tester.tap(find.text('Provider default').last);
    await tester.pumpAndSettle();

    final custom = find.text('Configure custom reasoning');
    await tester.ensureVisible(custom);
    await tester.tap(custom);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Apply parameter'));
    await tester.pumpAndSettle();
    expect(store.saved.last.reasoningEffort, ModelReasoningEffort.custom);
    expect(store.saved.last.capabilities.reasoningParameters, {
      'reasoning_effort': 'low',
    });
    await controller.setUseStreamingApi(true);
    await controller.setThinkingMode(ModelThinkingMode.enabled);
    final dashboardConfig = container.read(translationDashboardProvider).config;
    expect(dashboardConfig.useStreamingApi, isTrue);
    expect(dashboardConfig.thinkingMode, ModelThinkingMode.enabled);
    expect(dashboardConfig.customReasoning, isNotNull);
    expect(dashboardConfig.capabilities.reasoningParameters, {
      'reasoning_effort': 'low',
    });
    expect(await controller.reloadSettings(), isTrue);
    expect(
      container.read(translationDashboardProvider).config.customReasoning,
      isNull,
    );
    expect(
      container.read(translationDashboardProvider).config.tokenSavingMode,
      isFalse,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('successful save and reopening settings never shows a failure', (
    tester,
  ) async {
    final file = (await tester.runAsync(_file))!;
    final container = _container(
      SettingsStore(
        settingsFileProvider: () async => file,
        secretStore: _Secrets(),
      ),
    );
    await tester.runAsync(
      () => container.read(settingsProvider.notifier).ready,
    );
    final controller = container.read(settingsProvider.notifier);
    await tester.runAsync(() => controller.setApiKey('saved-key'));
    expect(container.read(settingsSaveErrorProvider), isNull);
    // Also accept an empty event left by older state owners.
    container.read(settingsSaveErrorProvider.notifier).state = (
      id: 1,
      message: null,
      settingsFileLocked: false,
    );
    await _page(tester, container);
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _page(tester, container);
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(container.read(settingsProvider).apiKey, 'saved-key');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'an existing genuine save failure uses the selected UI language',
    (tester) async {
      final file = (await tester.runAsync(_file))!;
      final container = _container(
        SettingsStore(
          settingsFileProvider: () async => file,
          secretStore: _Secrets(),
        ),
      );
      await tester.runAsync(
        () => container.read(settingsProvider.notifier).ready,
      );
      final controller = container.read(settingsProvider.notifier);
      await tester.runAsync(() => controller.setUiLanguage(UiLanguage.chinese));
      container.read(settingsSaveErrorProvider.notifier).state = (
        id: 1,
        message: 'private error details',
        settingsFileLocked: false,
      );
      await _page(tester, container);
      await tester.pumpAndSettle();
      expect(
        find.text(const AppStrings(UiLanguage.chinese).settingsSaveFailed),
        findsOneWidget,
      );
      expect(find.text('private error details'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'C-03 failed proxy migration survives theme save and restart, then migrates securely',
    () async {
      final file = await _file();
      const proxy = 'http://old-user:old-password@proxy.example:8080';
      await file.writeAsString(jsonEncode({'httpProxy': proxy}));
      final secrets = _Secrets()
        ..writeErrors[SettingsSecretSlot.proxy] = StateError('locked');
      SettingsStore store() => SettingsStore(
        settingsFileProvider: () async => file,
        secretStore: secrets,
      );
      final first = store();
      final loaded = await first.load();
      await first.save(loaded.copyWith(themeMode: AppThemeMode.light));
      expect(jsonDecode(await file.readAsString())['httpProxy'], proxy);
      expect((await store().load()).httpProxy, proxy);
      secrets.writeErrors.clear();
      final recovered = await store().load();
      expect(recovered.httpProxy, proxy);
      expect(await file.readAsString(), isNot(contains('old-password')));
      expect((await store().load()).httpProxy, proxy);
    },
  );

  for (final value in [
    double.nan,
    double.infinity,
    double.negativeInfinity,
    'NaN',
    'Infinity',
    '-Infinity',
    '1e999',
  ]) {
    test('C-05 non-finite $value restores each numeric default and logs', () {
      final events = <OutputEvent>[];
      void listener(OutputEvent event) => events.add(event);
      Logger.addOutputListener(listener);
      addTearDown(() => Logger.removeOutputListener(listener));
      final defaults = TranslationConfig.defaults();
      final numeric = [
        'textScale',
        'chunkSize',
        'maxConcurrent',
        'timeoutSeconds',
        'maxRetries',
        'retryDelaySeconds',
      ];
      final config = TranslationConfig.fromJson({
        for (final field in numeric) field: value,
      });
      for (final field in numeric) {
        expect(config.toJson()[field], defaults.toJson()[field], reason: field);
      }
      expect(
        events.where((event) => event.lines.join().contains('Non-finite')),
        hasLength(numeric.length),
      );
      expect(() => jsonEncode(config.toJson()), returnsNormally);
    });
  }

  test(
    'C-05 settings file overflowing JSON number preserves other settings',
    () async {
      final file = await _file();
      await file.writeAsString(
        '{"textScale":1e999,"chunkSize":-1e999,"themeMode":"light"}',
      );
      final store = SettingsStore(
        settingsFileProvider: () async => file,
        secretStore: _Secrets(),
      );
      final config = await store.load();
      expect(config.textScale, 1);
      expect(config.chunkSize, 3000);
      expect(config.themeMode, AppThemeMode.light);
      expect(store.didCorruptReset, isFalse);
    },
  );

  testWidgets(
    'C-06 read failures are visible, distinct from missing and configured credentials',
    (tester) async {
      final file = (await tester.runAsync(_file))!;
      final secrets = _Secrets()
        ..readErrors[SettingsSecretSlot.deepSeek] = StateError('unavailable')
        ..readErrors[SettingsSecretSlot.proxy] = StateError('unavailable');
      final store = SettingsStore(
        settingsFileProvider: () async => file,
        secretStore: secrets,
      );
      final container = _container(store);
      await tester.runAsync(
        () => container.read(settingsProvider.notifier).ready,
      );
      await _page(tester, container);
      await tester.pumpAndSettle();
      const strings = AppStrings(UiLanguage.english);
      expect(find.text(strings.credentialReadFailed), findsNWidgets(2));
      expect(
        const AppStrings(UiLanguage.chinese).credentialReadFailed,
        contains('读取失败'),
      );
      secrets.readErrors.clear();
      expect(
        await tester.runAsync(
          () => container.read(settingsProvider.notifier).setApiKey('restored'),
        ),
        isTrue,
      );
      await tester.runAsync(
        () => container.read(settingsProvider.notifier).setHttpProxy(''),
      );
      await tester.pumpAndSettle();
      expect(find.text(strings.credentialReadFailed), findsNothing);
      expect(store.secretReadFailed(SettingsSecretSlot.deepSeek), isFalse);
      expect(container.read(settingsProvider).apiKey, 'restored');
      expect(container.read(settingsProvider).httpProxy, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'C-07 unrelated successful save keeps unresolved key save notice until explicit retry',
    () async {
      final file = await _file();
      final secrets = _Secrets();
      final container = _container(
        SettingsStore(
          settingsFileProvider: () async => file,
          secretStore: secrets,
        ),
      );
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      secrets.writeErrors[SettingsSecretSlot.deepSeek] = StateError('failed');
      expect(await controller.setApiKey('new-key'), isFalse);
      final notice = container.read(settingsSaveErrorProvider);
      expect(notice?.message, contains('DeepSeek'));
      // The implicit retry during a theme save may succeed, but is not the
      // user's explicit resolution of the key failure.
      secrets.writeErrors.clear();
      await controller.setThemeMode(AppThemeMode.light);
      expect(container.read(settingsSaveErrorProvider), notice);
      expect(await controller.setApiKey('new-key'), isTrue);
      expect(container.read(settingsSaveErrorProvider)?.message, isNull);
    },
  );

  test(
    'C-08 unsupported wrapped migration stops retrying, transient failures retry',
    () async {
      for (final unsupported in [true, false]) {
        final file = await _file();
        await file.writeAsString(jsonEncode({'apiKey': 'legacy'}));
        final secrets = _Secrets()
          ..writeErrors[SettingsSecretSlot.deepSeek] = unsupported
              ? UnsupportedError('no backend')
              : StateError('temporarily locked');
        final store = SettingsStore(
          settingsFileProvider: () async => file,
          secretStore: secrets,
        );
        await store.load();
        final writes = secrets.writes;
        await store.load();
        expect(secrets.writes, unsupported ? writes : greaterThan(writes));
      }
    },
  );

  test(
    'C-09 all four failures retain slot and original errors without leaking secrets',
    () async {
      final file = await _file();
      final secrets = _Secrets();
      for (final slot in SettingsSecretSlot.values) {
        secrets.writeErrors[slot] = slot == SettingsSecretSlot.proxy
            ? UnsupportedError('private-password')
            : StateError('private-key');
      }
      final store = SettingsStore(
        settingsFileProvider: () async => file,
        secretStore: secrets,
      );
      await store.load();
      try {
        await store.save(
          TranslationConfig.defaults().copyWith(
            apiKey: 'private-key',
            deepseekApiKey: 'private-key',
            customApiKey: 'private-key',
            httpProxy: 'http://user:private-password@host:8080',
          ),
          explicitSecretMutations: SettingsSecretSlot.values.toSet(),
        );
        fail('Expected aggregate failure');
      } on SettingsSecretSaveException catch (error) {
        expect(error.failures.keys.toSet(), SettingsSecretSlot.values.toSet());
        for (final slot in SettingsSecretSlot.values) {
          expect(
            identical(error.failures[slot], secrets.writeErrors[slot]),
            isTrue,
          );
        }
        expect(error.isUnsupported, isTrue);
        for (final label in [
          'API key',
          'DeepSeek key',
          'custom key',
          'proxy authentication',
        ]) {
          expect('$error', contains(label));
        }
        expect('$error', isNot(contains('private-')));
      }
    },
  );

  test(
    'C-10 rotation notice clears only after all rotated credentials recover',
    () async {
      final file = await _file();
      final secrets = _Secrets()
        ..readErrors[SettingsSecretSlot.legacy] =
            const SecretKeyRotatedException()
        ..readErrors[SettingsSecretSlot.deepSeek] =
            const SecretKeyRotatedException();
      final store = SettingsStore(
        settingsFileProvider: () async => file,
        secretStore: secrets,
      );
      final container = _container(store);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      expect(container.read(secretKeyRotatedNoticeProvider), isNotNull);
      await controller.setThemeMode(AppThemeMode.light);
      expect(container.read(secretKeyRotatedNoticeProvider), isNotNull);
      secrets.readErrors.clear();
      secrets.writeErrors[SettingsSecretSlot.deepSeek] = StateError('failed');
      expect(await controller.setApiKey('recovered'), isFalse);
      expect(container.read(secretKeyRotatedNoticeProvider), isNotNull);
      secrets.writeErrors.clear();
      expect(await controller.setApiKey('recovered'), isTrue);
      expect(store.secretKeyRotated, isFalse);
      expect(container.read(secretKeyRotatedNoticeProvider), isNull);
    },
  );

  testWidgets(
    'C-11 slider updates immediately, debounce and drag-end write once',
    (tester) async {
      final store = _DelayedStore()
        ..loading.complete(TranslationConfig.defaults());
      final controller = SettingsController(store);
      addTearDown(controller.dispose);
      await controller.ready;
      unawaited(controller.setTextScale(1.1));
      await tester.pump();
      expect(controller.state.textScale, 1.1);
      await tester.pump(const Duration(milliseconds: 300));
      unawaited(controller.setTextScale(1.2));
      await tester.pump();
      expect(controller.state.textScale, 1.2);
      expect(store.saved, isEmpty);
      await tester.pump(const Duration(milliseconds: 399));
      expect(store.saved, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(store.saved, hasLength(1));
      expect(store.saved.single.textScale, 1.2);
      unawaited(controller.setChunkSize(6000));
      await tester.pump();
      await controller.flushSliderChanges();
      expect(store.saved, hasLength(2));
      await tester.pump(const Duration(milliseconds: 500));
      expect(store.saved, hasLength(2));
    },
  );

  testWidgets(
    'C-11 page slider drag-end flushes latest value without duplicate writes',
    (tester) async {
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(textScale: 1.0),
        );
      final container = _container(store);
      await container.read(settingsProvider.notifier).ready;
      await _page(tester, container);
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(find.byType(Slider).last);
      slider.onChanged!(1.1);
      slider.onChanged!(1.2);
      expect(container.read(settingsProvider).textScale, 1.2);
      expect(store.saved, isEmpty);
      slider.onChangeEnd!(1.2);
      await tester.pump();
      expect(store.saved.single.textScale, 1.2);
      await tester.pump(const Duration(milliseconds: 500));
      expect(store.saved, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'numeric tuning fields save exact values and reject out-of-range input',
    (tester) async {
      final store = _DelayedStore()
        ..loading.complete(TranslationConfig.defaults());
      final container = _container(store);
      await container.read(settingsProvider.notifier).ready;
      await _page(tester, container);
      await tester.ensureVisible(find.byType(ExpansionTile));
      await tester.tap(find.byType(ExpansionTile));
      await tester.pumpAndSettle();

      for (final (name, value) in [
        ('maxOutputTokens', 12345),
        ('maxSemanticReviewTokens', 72345),
        ('chunkSize', 4321),
        ('timeoutSeconds', 127),
      ]) {
        final input = find.byKey(ValueKey('settings-$name'));
        await tester.ensureVisible(input);
        await tester.enterText(input, '$value');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(store.saved.last.toJson()[name], value);
      }
      expect(store.saved, hasLength(4));

      final chunkInput = find.byKey(const ValueKey('settings-chunkSize'));
      await tester.ensureVisible(chunkInput);
      await tester.enterText(chunkInput, '999');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(store.saved, hasLength(4));
      expect(find.text('1000–12000'), findsOneWidget);

      final chunkSlider = find.byWidgetPredicate(
        (widget) => widget is Slider && widget.min == 1000,
      );
      final slider = tester.widget<Slider>(chunkSlider);
      expect(slider.value, 4321);
      slider.onChanged!(5000);
      slider.onChangeEnd!(5000);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(chunkInput).controller?.text, '5000');
      expect(store.saved.last.chunkSize, 5000);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'endpoint templates quick-fill Custom and ask before reusing a key',
    (tester) async {
      final store = _DelayedStore()
        ..loading.complete(TranslationConfig.defaults());
      final container = _container(store);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      await _page(tester, container);
      await tester.pumpAndSettle();

      final templates = find.byKey(
        const ValueKey('settings-endpoint-templates'),
      );
      expect(templates, findsNothing);
      expect(ApiProviderPreset.values, [
        ApiProviderPreset.deepseek,
        ApiProviderPreset.custom,
      ]);
      await tester.tap(find.byKey(const ValueKey('api-provider-custom')));
      await tester.pumpAndSettle();

      Future<void> choose(String label) async {
        await tester.tap(templates);
        await tester.pumpAndSettle();
        for (final name in ['OpenAI', 'SiliconFlow', 'OpenRouter', 'Ollama']) {
          expect(find.text(name), findsOneWidget);
        }
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await choose('OpenAI');
      expect(find.byType(AlertDialog), findsNothing);
      expect(store.saved.last.apiBaseUrl, 'https://api.openai.com/v1');
      expect(store.saved.last.customModel, 'gpt-4o-mini');
      expect(store.saved.last.apiKey, isEmpty);
      expect(await controller.setApiKey('custom-fixture-key'), isTrue);
      await tester.pumpAndSettle();

      await choose('Ollama');
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(store.saved.last.apiBaseUrl, 'https://api.openai.com/v1');
      await choose('Ollama');
      await tester.tap(find.widgetWithText(FilledButton, 'Use endpoint'));
      await tester.pumpAndSettle();
      expect(store.saved.last.apiBaseUrl, 'http://localhost:11434/v1');
      expect(store.saved.last.customApiBaseUrl, 'http://localhost:11434/v1');
      expect(store.saved.last.apiKey, 'custom-fixture-key');
      expect(store.saved.last.deepseekApiKey, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'endpoint approval is scoped to the key and service the user saw',
    () async {
      final store = _DelayedStore()
        ..loading.complete(
          TranslationConfig.defaults().copyWith(
            apiProviderSelection: ApiProviderSelection.custom,
            apiBaseUrl: 'https://old.example/v1',
            customApiBaseUrl: 'https://old.example/v1',
            apiKey: 'old-fixture-key',
            customApiKey: 'old-fixture-key',
          ),
        );
      final container = _container(store);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      final before = container.read(settingsProvider);
      await controller.setApiKey('new-fixture-key');
      await controller.applyCustomEndpointTemplate(
        CustomEndpointTemplate.openAi,
        approvedCredentialConfig: before,
      );
      final current = container.read(settingsProvider);
      expect(current.apiBaseUrl, before.apiBaseUrl);
      expect(current.apiKey, 'new-fixture-key');
    },
  );

  testWidgets('streaming switch persists across a settings store restart', (
    tester,
  ) async {
    final file = (await tester.runAsync(_file))!;
    final secrets = _Secrets();
    SettingsStore openStore() => SettingsStore(
      settingsFileProvider: () async => file,
      secretStore: secrets,
    );
    final store = openStore();
    final container = _container(store);
    await tester.runAsync(
      () => container.read(settingsProvider.notifier).ready,
    );
    await _page(tester, container);
    await tester.pumpAndSettle();

    final streaming = find.byKey(const ValueKey('settings-use-streaming-api'));
    await tester.ensureVisible(streaming);
    expect(tester.widget<SwitchListTile>(streaming).value, isFalse);
    await tester.runAsync(() async {
      await tester.tap(streaming);
      // Saves are queued, so wait for a following benign edit to complete.
      await container
          .read(settingsProvider.notifier)
          .setOutputSuffix('_translated');
    });
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(streaming).value, isTrue);
    final reopened = (await tester.runAsync(openStore().load))!;
    expect(reopened.useStreamingApi, isTrue);
    expect(secrets.writes, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('C-12 proxy credentials start obscured and toggle visibility', (
    tester,
  ) async {
    final store = _DelayedStore()
      ..loading.complete(
        TranslationConfig.defaults().copyWith(
          httpProxy: 'http://user:password@host:8080',
        ),
      );
    final container = _container(store);
    await container.read(settingsProvider.notifier).ready;
    await _page(tester, container);
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('settings-http-proxy'));
    final editable = find.descendant(
      of: field,
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(editable).obscureText, isTrue);
    final toggle = find.descendant(
      of: field,
      matching: find.byType(IconButton),
    );
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable).obscureText, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable).obscureText, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'C-28 final logger text includes stack without exposing FormatException input',
    () {
      final events = <OutputEvent>[];
      void listener(OutputEvent event) => events.add(event);
      Logger.addOutputListener(listener);
      addTearDown(() => Logger.removeOutputListener(listener));
      AppLogger.error(
        'Failed',
        error: const FormatException('password', 'private-key'),
        stackTrace: StackTrace.fromString('settings_store.dart:123'),
      );
      expect(
        events.single.lines.join('\n'),
        contains('settings_store.dart:123'),
      );
      expect(events.single.lines.join('\n'), isNot(contains('private-key')));
      expect('${events.single.origin.error}', isNot(contains('password')));
    },
  );

  testWidgets(
    'C-29 connection button disabled until initial settings load completes',
    (tester) async {
      final store = _DelayedStore();
      final repository = _Repository();
      final container = _container(store, repository: repository);
      await _page(tester, container);
      await tester.pumpAndSettle();
      final button = find.widgetWithText(
        FilledButton,
        const AppStrings(UiLanguage.english).testConnection,
      );
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.tap(button);
      await tester.pump();
      expect(repository.tested, isEmpty);
      store.loading.complete(
        TranslationConfig.defaults().copyWith(
          model: 'persisted-model',
          apiKey: 'persisted-key',
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(repository.tested.single.model, 'persisted-model');
      expect(repository.tested.single.apiKey, 'persisted-key');
      await tester.pumpWidget(const SizedBox());
    },
  );
}
