import 'package:epub_translator_flutter/features/settings/application/settings_controller.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/settings_store.dart';
import 'package:epub_translator_flutter/features/settings/presentation/widgets/translation_profile_selector.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_profile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store extends SettingsStore {
  _Store(this.initial);
  final TranslationConfig initial;
  final saved = <TranslationConfig>[];

  @override
  Future<TranslationConfig> load() async => initial;

  @override
  Future<void> save(
    TranslationConfig config, {
    Set<SettingsSecretSlot>? explicitSecretMutations,
  }) async {
    expect(explicitSecretMutations, isEmpty);
    saved.add(config);
  }
}

void main() {
  final defaults = TranslationConfig.defaults();
  test(
    'profiles use persisted options without migrating defaults or manual edits',
    () {
      expect(defaults.translationProfile, TranslationProfile.custom);
      expect(TranslationProfile.custom.applyTo(defaults), same(defaults));
      final economy = TranslationProfile.economy.applyTo(defaults);
      expect(economy.tokenSavingMode, isTrue);
      expect(economy.styleProfileEnabled, isFalse);
      expect(economy.semanticQualityCheck, isFalse);
      expect(economy.capabilities.bodyUsesLowerReasoning, isTrue);
      final balanced = TranslationProfile.balanced.applyTo(economy);
      expect(balanced.tokenSavingMode, isFalse);
      expect(balanced.styleProfileEnabled, isTrue);
      expect(balanced.semanticQualityCheck, isTrue);
      expect(balanced.semanticReviewScope, SemanticReviewScope.risksOnly);
      final high = TranslationProfile.highQuality.applyTo(balanced);
      expect(high.semanticQualityCheck, isTrue);
      expect(high.semanticReviewScope, SemanticReviewScope.all);
      expect(
        high.copyWith(styleProfileEnabled: false).translationProfile,
        TranslationProfile.custom,
      );
      expect(
        high.copyWith(autoApplyVerifiedCorrections: true).translationProfile,
        TranslationProfile.custom,
      );
      expect(
        TranslationTuningPreset.stable.applyTo(high).translationProfile,
        TranslationProfile.highQuality,
      );
    },
  );

  const endpoint = 'https://example.org/v1';
  const model = 'custom-model';
  final custom = CustomReasoningParameters.forEndpoint(
    baseUrl: endpoint,
    model: model,
    field: CustomReasoningField.routerBudget,
    value: '750',
  )!;
  final original = TranslationTuningPreset.fast
      .applyTo(defaults)
      .copyWith(
        apiProviderSelection: ApiProviderSelection.custom,
        apiBaseUrl: endpoint,
        customApiBaseUrl: endpoint,
        model: model,
        customModel: model,
        apiKey: 'active',
        deepseekApiKey: 'saved',
        customApiKey: 'active',
        httpProxy: 'http://user:pw@example.org:1234',
        reasoningEffort: ModelReasoningEffort.custom,
        customReasoning: custom,
        maxBookTokens: 12345,
        maxSemanticReviewTokens: 48000,
        maxSemanticReviewRequests: 2,
        maxOutputTokens: 2048,
        lockedGlossary: 'a => b',
        bilingual: true,
        useStreamingApi: true,
        residualQualityCheck: false,
        autoApplyVerifiedCorrections: true,
        retryIncompleteReviews: true,
      );
  for (final profile in TranslationProfile.values.where(
    (p) => p != TranslationProfile.custom,
  )) {
    test(
      '${profile.name} respects budgets, credentials, speed and reasoning',
      () {
        final result = profile.applyTo(original);
        expect(result.translationProfile, profile);
        expect(
          TranslationConfig.fromJson(result.toJson()).translationProfile,
          profile,
        );
        expect(result.residualQualityCheck, isTrue);
        expect(result.autoApplyVerifiedCorrections, isFalse);
        expect(result.retryIncompleteReviews, isFalse);
        expect(result.apiKey, original.apiKey);
        expect(result.deepseekApiKey, original.deepseekApiKey);
        expect(result.customApiKey, original.customApiKey);
        expect(result.httpProxy, original.httpProxy);
        expect(
          result.capabilities.reasoningParameters,
          original.capabilities.reasoningParameters,
        );
        expect(
          profile
              .applyTo(
                original.copyWith(
                  reasoningEffort: ModelReasoningEffort.automatic,
                ),
              )
              .capabilities
              .ordinaryBodyReasoningParameters,
          isEmpty,
        );
        for (final key in [
          'apiBaseUrl',
          'model',
          'customApiBaseUrl',
          'customModel',
          'apiProviderSelection',
          'lockedGlossary',
          'bilingual',
          'useStreamingApi',
          'reasoningEffort',
          'customReasoning',
          'maxOutputTokens',
          'maxBookTokens',
          'maxSemanticReviewTokens',
          'maxSemanticReviewRequests',
        ]) {
          expect(result.toJson()[key], original.toJson()[key], reason: key);
        }
        expect(TranslationTuningPreset.fast.matches(result), isTrue);
      },
    );
  }

  for (final language in UiLanguage.values) {
    testWidgets('${language.name} preview can cancel or apply in one save', (
      tester,
    ) async {
      final store = _Store(defaults.copyWith(uiLanguage: language));
      final container = ProviderContainer(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
      );
      addTearDown(container.dispose);
      final controller = container.read(settingsProvider.notifier);
      await controller.ready;
      await controller.applyTranslationProfile(TranslationProfile.custom);
      final zh = language == UiLanguage.chinese;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(body: TranslationProfileSelector(enabled: true)),
          ),
        ),
      );
      Future<void> tap(String key) async {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }

      expect(
        find.text(zh ? '翻译方案 · 自定义' : 'Translation profile · Custom'),
        findsOneWidget,
      );
      await tap('settings-translation-profile');
      await tap('translation-profile-balanced');
      expect(
        find.textContaining(zh ? '增加 API 请求和费用' : 'extra API costs'),
        findsOneWidget,
      );
      expect(find.textContaining(zh ? '关闭 → 开启' : 'Off → On'), findsOneWidget);
      await tester.tap(find.text(zh ? '取消' : 'Cancel'));
      await tester.pumpAndSettle();
      expect(store.saved, isEmpty);
      await tap('settings-translation-profile');
      await tap('translation-profile-highQuality');
      expect(
        find.textContaining(zh ? '→ 全部段落' : '→ All paragraphs'),
        findsOneWidget,
      );
      await tap('translation-profile-apply');
      expect(
        store.saved.single.translationProfile,
        TranslationProfile.highQuality,
      );
      expect(
        find.text(zh ? '翻译方案 · 高质量' : 'Translation profile · High quality'),
        findsOneWidget,
      );
      await controller.setResidualQualityCheck(false);
      await tester.pumpAndSettle();
      expect(
        find.text(zh ? '翻译方案 · 自定义' : 'Translation profile · Custom'),
        findsOneWidget,
      );
    });
  }
}
