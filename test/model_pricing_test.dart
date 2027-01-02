import 'dart:convert';

import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/settings/presentation/widgets/model_price_button.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/model_pricing.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_run_estimate.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_token_usage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store extends SettingsStore {
  var config = TranslationConfig.defaults().copyWith(
    uiLanguage: UiLanguage.english,
  );
  int writes = 0;

  @override
  Future<TranslationConfig> load() async => config;

  @override
  Future<void> save(
    TranslationConfig value, {
    Set<SettingsSecretSlot>? explicitSecretMutations,
  }) async {
    expect(explicitSecretMutations, isEmpty);
    writes++;
    config = TranslationConfig.fromJson(
      jsonDecode(jsonEncode(value.toJson())) as Map<String, dynamic>,
    );
  }
}

void main() {
  const rates = ModelPricing(
    currency: 'USD',
    input: 2,
    output: 8,
    cachedInput: 0.5,
  );
  final config = TranslationConfig.defaults();
  test('prices are isolated by endpoint and model and survive JSON', () {
    expect(config.toJson(), isNot(contains('modelPrices')));
    final raw = config.copyWith(prices: {config.pricingKey: rates}).toJson();
    expect(jsonEncode(raw['modelPrices']), isNot(contains(config.apiBaseUrl)));
    final saved = TranslationConfig.fromJson(
      jsonDecode(jsonEncode(raw)) as Map<String, dynamic>,
    );
    expect(saved.pricing?.toJson(), rates.toJson());
    expect(saved.copyWith(model: 'other').pricing, isNull);
    expect(saved.copyWith(apiBaseUrl: 'https://other.invalid').pricing, isNull);
    expect(
      saved
          .copyWith(
            apiBaseUrl: ' ${saved.apiBaseUrl}/ ',
            model: ' ${saved.model} ',
          )
          .pricing,
      same(saved.pricing),
    );
    expect(saved.copyWith(apiKey: 'changed').pricing, same(saved.pricing));
  });

  test('bad settings cannot affect a valid price entry', () {
    final key = config.pricingKey;
    for (final invalid in [
      null,
      'invalid',
      -1,
      double.nan,
      double.infinity,
      1e10,
    ]) {
      expect(ModelPricing.validRate(invalid is num ? invalid : null), isFalse);
      final values = ModelPricing.readAll({
        key: rates.toJson(),
        'not-a-key': rates.toJson(),
        ModelPricing.keyFor('a', 'b'): {...rates.toJson(), 'input': invalid},
        ModelPricing.keyFor('c', 'd'): {...rates.toJson(), 'output': invalid},
        ModelPricing.keyFor('e', 'f'): {
          ...rates.toJson(),
          'cachedInput': invalid ?? 'invalid',
        },
        ModelPricing.keyFor('g', 'h'): {...rates.toJson(), 'currency': 'other'},
      });
      expect(values.keys, [key]);
    }
    expect(ModelPricing.readAll('corrupt'), isEmpty);
  });

  test('cached input is part of the prompt and reasoning part of output', () {
    const usage = TranslationTokenUsage({
      'promptTokens': 1000000,
      'completionTokens': 500000,
      'cachedPromptTokens': 500000,
      'reasoningTokens': 100000,
    });
    expect(rates.reportedCost(usage), 5.25);
    expect(rates.cost(1000000, 0, cached: 1200000), 0.5);
    expect(rates.cost(1000000, 0, cached: -5), 2);
    const noDiscount = ModelPricing(currency: 'CNY', input: 2, output: 8);
    expect(noDiscount.reportedCost(usage), 6);
    expect(noDiscount.toJson(), isNot(contains('cachedInput')));
    expect(noDiscount.amount(0.000001), 'CNY <0.0001');
    expect(rates.amount(5.25), 'USD 5.25');
    const work = TranslationRunEstimate(
      selectedChapters: 2,
      totalBlocks: 150,
      estimatedApiBatches: 10,
      bookTokensLow: 1000000,
      bookTokensHigh: 2000000,
    );
    expect(rates.estimate(work), (low: 0.5, high: 16.0));
  });

  testWidgets('validate, save and clear rates for only the selected model', (
    tester,
  ) async {
    final store = _Store();
    final container = ProviderContainer(
      overrides: [settingsStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    final controller = container.read(settingsProvider.notifier);
    await controller.ready;
    final other = ModelPricing.keyFor('https://other.invalid', 'other');
    await controller.setModelPrice(other, rates);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: ModelPriceButton(enabled: true)),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('Model prices');
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.first, '-1');
    await tap('Save');
    expect(store.writes, 1);
    expect(find.textContaining('Enter a price'), findsNWidgets(2));
    await tester.enterText(fields.first, '2');
    await tester.enterText(fields.at(1), '8');
    await tester.enterText(fields.last, '0');
    await tap('Save');
    expect(store.config.pricing?.cachedInput, 0);
    await tap('Model prices · CNY 2.0 / 8.0');
    await tap('Clear prices');
    expect(store.config.pricing, isNull);
    expect(store.config.prices.keys, [other]);
    expect(store.writes, 3);
  });
}
