import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:epub_translator_flutter/features/settings/application/api_profile.dart';
import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/api_profile_store.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/model_pricing.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:flutter_test/flutter_test.dart';

class _Vault implements SettingsSecretStore, VersionedSettingsSecretStore {
  final records = <String, String>{};
  String? fail;
  bool ignoreWrites = false;
  Completer<void>? hold;
  final staging = Completer<void>();

  @override
  Future<String?> readCredential(String name) async => records[name];
  @override
  Future<void> writeCredential(String name, String value) async {
    if (fail != null && name.contains(fail!)) throw StateError(value);
    if (hold != null && name.contains('credential_custom_')) {
      staging.complete();
      await hold!.future;
    }
    if (!ignoreWrites) records[name] = value;
  }

  @override
  Future<void> deleteCredential(String name) async {
    records.remove(name);
  }

  @override
  Future<String?> readApiKey() async => null;
  @override
  Future<String?> readDeepSeekApiKey() async => null;
  @override
  Future<String?> readCustomApiKey() async => null;
  @override
  Future<String?> readProxyAuthentication() async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected unversioned write');
}

TranslationConfig _custom(String host, String key) {
  final endpoint = 'https://$host.example/v1';
  final model = 'model-$host';
  return TranslationConfig.defaults().copyWith(
    apiProviderSelection: ApiProviderSelection.custom,
    apiBaseUrl: endpoint,
    customApiBaseUrl: endpoint,
    apiKey: key,
    customApiKey: key,
    model: model,
    customModel: model,
    thinkingMode: ModelThinkingMode.enabled,
    reasoningEffort: ModelReasoningEffort.custom,
    customReasoning: CustomReasoningParameters.forEndpoint(
      baseUrl: endpoint,
      model: model,
      field: CustomReasoningField.routerBudget,
      value: '1024',
    ),
    useStreamingApi: true,
    maxOutputTokens: 4096,
  );
}

void main() {
  const proxyValue = 'test-proxy-auth';
  late Directory dir;
  late File index;
  late File settings;
  late _Vault vault;
  late ApiProfileStore profiles;
  final a = _custom('one', 'private-key-one');
  final b = _custom('two', 'private-key-two');
  final priceKey = ModelPricing.keyFor(a.apiBaseUrl, a.model);
  const price = ModelPricing(currency: 'USD', input: 1.25, output: 2.5);
  final deep = TranslationConfig.defaults().copyWith(
    apiKey: 'private-deep',
    deepseekApiKey: 'private-deep',
  );
  SettingsStore open() => SettingsStore(
    settingsFileProvider: () async => settings,
    secretStore: vault,
  );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('folio_api_profiles_');
    index = File('${dir.path}/profiles.json');
    settings = File('${dir.path}/settings.json');
    vault = _Vault();
    profiles = ApiProfileStore(indexFile: index, secrets: vault);
  });
  tearDown(() async => dir.delete(recursive: true));

  test(
    'a different key cannot be used after confirming the same public fields',
    () async {
      final id = await profiles.save('Saved', a);
      final saved = (await profiles.list())[id]!;
      final key = vault.records.keys.single;
      final record = jsonDecode(vault.records[key]!) as Map<String, dynamic>;
      record['key'] = 'replacement-fixture';
      vault.records[key] = jsonEncode(record);
      await expectLater(
        profiles.resolve(id, saved, a),
        throwsA(ApiProfileError.changed),
      );
    },
  );

  test(
    'only opaque IDs leave the vault, stale updates and switches are rejected',
    () async {
      final id = await profiles.save('  工作  ', a);
      final old = (await profiles.list())[id]!;
      expect(old.name, '工作');
      expect(jsonDecode(await index.readAsString()), [id]);
      expect(jsonEncode(old.toJson()), isNot(contains(a.apiKey)));
      await expectLater(
        profiles.save('工作', b),
        throwsA(ApiProfileError.duplicate),
      );
      final newId = await profiles.save('Other', b, replace: id);
      final reopened = ApiProfileStore(indexFile: index, secrets: vault);
      expect((await reopened.list()).keys, [newId]);
      expect(
        vault.records.values.any((value) => value.contains(a.apiKey)),
        isFalse,
      );
      await expectLater(
        reopened.resolve(id, old, a),
        throwsA(ApiProfileError.changed),
      );
      await expectLater(
        reopened.resolve(newId, old, a),
        throwsA(ApiProfileError.changed),
      );
      await expectLater(reopened.delete(id), throwsA(ApiProfileError.changed));
      await reopened.delete(newId);
      expect(await profiles.list(), isEmpty);
      expect(vault.records, isEmpty);
    },
  );

  test(
    'invalid endpoints, missing keys and inconsistent provider slots fail closed',
    () async {
      for (final config in [
        a.copyWith(customApiKey: b.apiKey),
        a.copyWith(model: ''),
        _custom('a', ''),
        _custom('user@host', 'some-key'),
        deep.copyWith(apiBaseUrl: a.apiBaseUrl),
        a.copyWith(customApiBaseUrl: b.apiBaseUrl),
      ]) {
        await expectLater(
          profiles.save('test', config),
          throwsA(ApiProfileError.invalid),
        );
      }
      expect(vault.records, isEmpty);
    },
  );

  test(
    'failed vault or index update preserves original after reopening and redacts errors',
    () async {
      final id = await profiles.save('one', a);
      final saved = (await profiles.list())[id]!;
      vault.fail = 'profile_';
      await expectLater(
        profiles.save('one', b, replace: id),
        throwsA(ApiProfileError.unavailable),
      );
      vault.fail = null;
      final broken = ApiProfileStore(
        indexFile: index,
        secrets: vault,
        writeIndex: (_, _) async => throw StateError(b.apiKey),
      );
      await expectLater(
        broken.save('one', b, replace: id),
        throwsA(ApiProfileError.unavailable),
      );
      final restored = await profiles.resolve(id, saved, b);
      expect(restored.apiBaseUrl, a.apiBaseUrl);
      expect(restored.apiKey, a.apiKey);
    },
  );

  test(
    'silent secure storage failure does not create a plaintext fallback',
    () async {
      vault.ignoreWrites = true;
      await expectLater(
        profiles.save('Profile', a),
        throwsA(ApiProfileError.unavailable),
      );
      expect(await index.exists(), isFalse);
    },
  );

  test(
    'swapped or missing secure records cannot borrow the current key',
    () async {
      final first = await profiles.save('one', a);
      final saved = (await profiles.list())[first]!;
      final second = await profiles.save('two', b);
      vault.records['epub_translator_profile_$first'] = vault.records.remove(
        'epub_translator_profile_$second',
      )!;
      expect((await profiles.list()).values, everyElement(isNull));
      await expectLater(
        profiles.resolve(first, saved, deep),
        throwsA(ApiProfileError.unavailable),
      );
    },
  );

  group('active settings transaction', () {
    late SettingsController controller;
    late String id;
    late ApiProfile confirmed;
    late TranslationConfig current;
    bool allowed = true;
    Future<void> activate({ApiProfileStore? using}) =>
        controller.switchApiProfile(
          profiles: using ?? profiles,
          id: id,
          confirmed: confirmed,
          approvedCurrent: current,
          canCommit: () => allowed,
        );
    setUp(() async {
      allowed = true;
      final initial = open();
      await initial.load();
      await initial.save(
        a.copyWith(
          maxBookTokens: 100000,
          maxSemanticReviewTokens: 74000,
          maxSemanticReviewRequests: 11,
          useStreamingApi: false,
          maxOutputTokens: 8192,
          prices: {priceKey: price},
          tokenSavingMode: true,
          deepseekApiKey: deep.apiKey,
          httpProxy: 'http://user:$proxyValue@localhost:8080',
          targetLanguage: 'Japanese',
        ),
      );
      controller = SettingsController(open());
      await controller.ready;
      current = controller.state;
      id = await profiles.save('two', b);
      confirmed = (await profiles.list())[id]!;
    });
    tearDown(() => controller.dispose());

    test(
      'keyless loopback profile survives activation and a relaunch',
      () async {
        const url = 'http://[::1]:11434/v1';
        final local = b.copyWith(
          apiBaseUrl: url,
          customApiBaseUrl: url,
          apiKey: '',
          customApiKey: '',
          clearCustomReasoning: true,
          reasoningEffort: ModelReasoningEffort.automatic,
        );
        id = await profiles.save('Local', local);
        confirmed = (await profiles.list())[id]!;
        await activate();
        final reloaded = await open().load();
        expect(reloaded.hasApiCredential, isTrue);
        expect(reloaded.apiKey, isEmpty);
        expect(reloaded.customApiKey, isEmpty);
        expect(reloaded.apiBaseUrl, url);
        expect(reloaded.deepseekApiKey, deep.apiKey);
      },
    );

    test(
      'manual origin change clears the old custom key on disk and across restarts',
      () async {
        final stale = SettingsController(open());
        await stale.ready;
        addTearDown(stale.dispose);
        expect(await controller.setApiBaseUrl(b.apiBaseUrl), isTrue);
        final restored = await open().load();
        expect(restored.apiBaseUrl, b.apiBaseUrl);
        expect(restored.apiKey, isEmpty);
        expect(restored.customApiKey, isEmpty);
        expect(restored.deepseekApiKey, deep.apiKey);
        await stale.setModel('other');
        final latest = await open().load();
        expect(latest.apiBaseUrl, b.apiBaseUrl);
        expect(latest.apiKey, isEmpty);
      },
    );

    test(
      'one complete publication, independent delete and relaunch, preserving budgets and proxy',
      () async {
        final events = <TranslationConfig>[];
        controller.addListener(events.add, fireImmediately: false);
        await activate();
        expect(events.single.apiKey, b.apiKey);
        expect(events.single.apiBaseUrl, b.apiBaseUrl);
        expect(controller.providerSelectionRevision, 1);
        await profiles.delete(id);
        await controller.setBilingual(true);
        final restored = await open().load();
        expect(restored.apiBaseUrl, b.apiBaseUrl);
        expect(restored.apiKey, b.apiKey);
        expect(restored.customApiKey, b.apiKey);
        expect(restored.model, b.model);
        expect(restored.customModel, b.model);
        expect(restored.deepseekApiKey, deep.apiKey);
        expect(
          restored.customReasoning!.matches(b.apiBaseUrl, b.model),
          isTrue,
        );
        expect(restored.maxOutputTokens, 4096);
        expect(restored.useStreamingApi, isTrue);
        expect(restored.maxBookTokens, 100000);
        expect(restored.maxSemanticReviewTokens, 74000);
        expect(restored.maxSemanticReviewRequests, 11);
        expect(restored.prices[priceKey]?.toJson(), price.toJson());
        expect(restored.reasoningEffort, ModelReasoningEffort.custom);
        expect(restored.thinkingMode, ModelThinkingMode.enabled);
        expect(restored.tokenSavingMode, isTrue);
        expect(restored.bilingual, isTrue);
        expect(restored.targetLanguage, 'Japanese');
        expect(restored.httpProxy, current.httpProxy);
        expect(restored.httpProxy, contains(proxyValue));
        final raw = await settings.readAsString();
        for (final key in [a.apiKey, b.apiKey, deep.apiKey, proxyValue]) {
          expect(raw, isNot(contains(key)));
        }
      },
    );

    for (final failure in [
      'credential_custom_',
      'credential_legacy_',
      'json',
    ]) {
      test(
        'failed $failure commit leaves old route, key and capabilities intact',
        () async {
          final before = await settings.readAsString();
          vault.fail = failure;
          final broken = failure == 'json'
              ? ApiProfileStore(
                  indexFile: index,
                  secrets: vault,
                  writeSettings: (_, _) async => throw StateError(b.apiKey),
                )
              : profiles;
          await expectLater(
            activate(using: broken),
            throwsA(ApiProfileError.unavailable),
          );
          expect(controller.state, same(current));
          expect(await settings.readAsString(), before);
          final restored = await open().load();
          expect(restored.apiKey, a.apiKey);
          expect(restored.apiBaseUrl, a.apiBaseUrl);
          expect(restored.useStreamingApi, isFalse);
          expect(restored.maxOutputTokens, 8192);
          vault.fail = null;
          await activate();
          expect((await open().load()).apiKey, b.apiKey);
        },
      );
    }

    test('concurrent settings edits cannot rebind the previous key', () async {
      final gate = vault.hold = Completer<void>();
      final switching = activate();
      await Future.any([
        switching,
        vault.staging.future,
      ]).timeout(const Duration(seconds: 5));
      expect(controller.state, same(current));
      final theme = controller.setThemeMode(AppThemeMode.light);
      expect(await controller.setApiKey('stale'), isFalse);
      expect(await controller.setApiBaseUrl(a.apiBaseUrl), isFalse);
      gate.complete();
      await switching;
      await theme;
      final restored = await open().load();
      expect(restored.themeMode, AppThemeMode.light);
      expect(restored.apiKey, b.apiKey);
      expect(restored.apiBaseUrl, b.apiBaseUrl);
    });

    test(
      'a key-only profile update invalidates the old confirmation',
      () async {
        await profiles.save(
          'two',
          _custom('two', 'replacement-key'),
          replace: id,
        );
        await expectLater(activate(), throwsA(ApiProfileError.changed));
        expect((await open().load()).apiKey, a.apiKey);
      },
    );

    test(
      'deletion during staging waits for the confirmed revision to commit',
      () async {
        final gate = vault.hold = Completer<void>();
        final switching = activate();
        await Future.any([
          switching,
          vault.staging.future,
        ]).timeout(const Duration(seconds: 5));
        final deletion = ApiProfileStore(
          indexFile: index,
          secrets: vault,
        ).delete(id);
        gate.complete();
        await Future.wait([switching, deletion]);
        expect(await profiles.list(), isEmpty);
        final restored = await open().load();
        expect(restored.apiKey, b.apiKey);
        expect(restored.apiBaseUrl, b.apiBaseUrl);
      },
    );

    test('a run starting during staging cancels publication', () async {
      final gate = vault.hold = Completer<void>();
      final switching = activate();
      await Future.any([
        switching,
        vault.staging.future,
      ]).timeout(const Duration(seconds: 5));
      allowed = false;
      gate.complete();
      await expectLater(switching, throwsA(ApiProfileError.changed));
      expect(controller.state, same(current));
      expect((await open().load()).apiKey, a.apiKey);
    });

    test(
      'missing readback aborts activation and retains old settings',
      () async {
        vault.ignoreWrites = true;
        await expectLater(activate(), throwsA(ApiProfileError.unavailable));
        expect(controller.state, same(current));
        expect((await open().load()).apiKey, a.apiKey);
      },
    );

    test(
      'missing committed credential cannot borrow legacy or previous key',
      () async {
        await activate();
        final data = jsonDecode(await settings.readAsString());
        final version = data['credentialVersions']['custom'];
        vault.records.remove('epub_translator_credential_custom_$version');
        final restored = await open().load();
        expect(restored.apiKey, isEmpty);
        expect(restored.apiBaseUrl, b.apiBaseUrl);
      },
    );

    test(
      'a profile with no matching custom field clears previous parameters',
      () async {
        id = await profiles.save(
          'Other',
          b.copyWith(model: 'other', customModel: 'other'),
        );
        confirmed = (await profiles.list())[id]!;
        await activate();
        final restored = await open().load();
        expect(restored.customReasoning, isNull);
        expect(restored.reasoningEffort, ModelReasoningEffort.providerDefault);
      },
    );

    test(
      'cross-instance settings change requires a new confirmation',
      () async {
        final other = open();
        await other.save((await other.load()).copyWith(maxBookTokens: 12345));
        await expectLater(activate(), throwsA(ApiProfileError.changed));
        await controller.reloadSettings();
        expect(controller.state.maxBookTokens, 12345);
        expect(controller.state.apiKey, a.apiKey);
      },
    );

    test('DeepSeek switch leaves the custom route intact', () async {
      id = await profiles.save('Deep', deep);
      confirmed = (await profiles.list())[id]!;
      await activate();
      final restored = await open().load();
      expect(restored.apiProviderSelection, ApiProviderSelection.deepseek);
      expect(restored.apiKey, deep.apiKey);
      expect(restored.customApiKey, a.apiKey);
      expect(restored.customApiBaseUrl, a.apiBaseUrl);
    });

    test(
      'untrimmed lockedGlossary and empty fallback fields do not trigger false conflict',
      () async {
        final withWhitespace = (await open().load()).copyWith(
          lockedGlossary: 'Alice => 爱丽丝\n',
          outputSuffix: '',
        );
        await open().save(withWhitespace);
        final reloaded = open();
        final c = SettingsController(reloaded);
        await c.ready;
        await c.switchApiProfile(
          profiles: profiles,
          id: id,
          confirmed: confirmed,
          approvedCurrent: c.state,
          canCommit: () => true,
        );
        expect(c.state.apiKey, b.apiKey);
        c.dispose();
      },
    );

    test(
      'clean pre-schema-2 file and missing credentialBindings/secret can still switch',
      () async {
        final raw =
            jsonDecode(await settings.readAsString()) as Map<String, dynamic>;
        raw.remove('credentialSchemaVersion');
        raw.remove('credentialBindings');
        await settings.writeAsString(jsonEncode(raw));
        final reloaded = open();
        final c = SettingsController(reloaded);
        await c.ready;
        expect(reloaded.legacyMigrationComplete, isTrue);
        await c.switchApiProfile(
          profiles: profiles,
          id: id,
          confirmed: confirmed,
          approvedCurrent: c.state,
          canCommit: () => true,
        );
        expect(c.state.apiKey, b.apiKey);
        c.dispose();

        // Simulate external deletion of the custom secret slot.
        final data =
            jsonDecode(await settings.readAsString()) as Map<String, dynamic>;
        final version = data['credentialVersions']['custom'];
        vault.records.remove('epub_translator_credential_custom_$version');
        final afterMissing = open();
        final c2 = SettingsController(afterMissing);
        await c2.ready;
        expect(c2.state.customApiKey, isEmpty);
        await c2.switchApiProfile(
          profiles: profiles,
          id: id,
          confirmed: confirmed,
          approvedCurrent: c2.state,
          canCommit: () => true,
        );
        expect(c2.state.apiKey, b.apiKey);
        c2.dispose();
      },
    );

    test(
      'saving a healthy profile succeeds even if a sibling record is unreadable',
      () async {
        await index.writeAsString(
          jsonEncode([id, 'deadbeefdeadbeefdeadbeefdeadbeef']),
        );
        final savedId = await profiles.save('Healthy', deep);
        final list = await profiles.list();
        expect(list[savedId]?.name, 'Healthy');
        expect(list['deadbeefdeadbeefdeadbeefdeadbeef'], isNull);
      },
    );

    test(
      'applyTo clears stale customReasoning when parameters is null',
      () async {
        final noCustom = ApiProfile.capture(
          'Plain custom',
          a.copyWith(
            reasoningEffort: ModelReasoningEffort.providerDefault,
            clearCustomReasoning: true,
          ),
        )!;
        final applied = noCustom.applyTo(a, 'next-key');
        expect(applied.customReasoning, isNull);
        expect(applied.reasoningEffort, ModelReasoningEffort.providerDefault);
      },
    );
  });

  test(
    'switching retires observed unversioned legacy secret slots without touching absent ones',
    () async {
      final deleted = <String>[];
      final legacyVault = _LegacyDeletingVault(deleted);
      legacyVault.legacySlots['custom'] = 'old-unversioned-key';
      final store = SettingsStore(
        settingsFileProvider: () async => settings,
        secretStore: legacyVault,
      );
      await store.load();
      await settings.writeAsString(
        jsonEncode({
          ...a.toJson(),
          'credentialSchemaVersion': 2,
          'credentialVersions': <String, String>{},
          'credentialBindings': <String, String>{},
        }),
      );
      final store2 = SettingsStore(
        settingsFileProvider: () async => settings,
        secretStore: legacyVault,
      );
      final c = SettingsController(store2);
      await c.ready;
      final profileStore = ApiProfileStore(
        indexFile: index,
        secrets: legacyVault,
      );
      final id = await profileStore.save('Target', b);
      final confirmed = (await profileStore.list())[id]!;
      await c.switchApiProfile(
        profiles: profileStore,
        id: id,
        confirmed: confirmed,
        approvedCurrent: c.state,
        canCommit: () => true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(deleted, contains('custom'));
      expect(deleted, isNot(contains('proxy')));
      c.dispose();
    },
  );
}

class _LegacyDeletingVault
    implements SettingsSecretStore, VersionedSettingsSecretStore {
  _LegacyDeletingVault(this.deleted);
  final List<String> deleted;
  final Map<String, String> legacySlots = {};
  final Map<String, String> records = {};

  @override
  Future<String?> readCredential(String name) async => records[name];
  @override
  Future<void> writeCredential(String name, String value) async {
    records[name] = value;
  }

  @override
  Future<void> deleteCredential(String name) async {
    records.remove(name);
  }

  @override
  Future<String?> readApiKey() async => legacySlots['legacy'];
  @override
  Future<String?> readDeepSeekApiKey() async => legacySlots['deepSeek'];
  @override
  Future<String?> readCustomApiKey() async => legacySlots['custom'];
  @override
  Future<String?> readProxyAuthentication() async => legacySlots['proxy'];
  @override
  Future<void> writeApiKey(String value) async => legacySlots['legacy'] = value;
  @override
  Future<void> writeDeepSeekApiKey(String value) async =>
      legacySlots['deepSeek'] = value;
  @override
  Future<void> writeCustomApiKey(String value) async =>
      legacySlots['custom'] = value;
  @override
  Future<void> writeProxyAuthentication(String value) async =>
      legacySlots['proxy'] = value;
  @override
  Future<void> deleteApiKey() async {
    deleted.add('legacy');
    legacySlots.remove('legacy');
  }

  @override
  Future<void> deleteDeepSeekApiKey() async {
    deleted.add('deepSeek');
    legacySlots.remove('deepSeek');
  }

  @override
  Future<void> deleteCustomApiKey() async {
    deleted.add('custom');
    legacySlots.remove('custom');
  }

  @override
  Future<void> deleteProxyAuthentication() async {
    deleted.add('proxy');
    legacySlots.remove('proxy');
  }
}
