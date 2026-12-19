import 'translation_config.dart';

/// Only the settings owned by a translation profile. Speed, budgets, model
/// capabilities and endpoint-specific reasoning choices remain independent.
typedef TranslationProfileSettings = ({
  bool tokenSavingMode,
  bool residualQualityCheck,
  bool styleProfileEnabled,
  bool semanticQualityCheck,
  SemanticReviewScope semanticReviewScope,
  bool autoApplyVerifiedCorrections,
  bool retryIncompleteReviews,
});

extension TranslationProfileConfig on TranslationConfig {
  TranslationProfileSettings get profileSettings => (
    tokenSavingMode: tokenSavingMode,
    residualQualityCheck: residualQualityCheck,
    styleProfileEnabled: styleProfileEnabled,
    semanticQualityCheck: semanticQualityCheck,
    semanticReviewScope: semanticReviewScope,
    autoApplyVerifiedCorrections: autoApplyVerifiedCorrections,
    retryIncompleteReviews: retryIncompleteReviews,
  );

  // Derive the label so manual changes and older settings never go stale.
  TranslationProfile get translationProfile {
    final current = profileSettings;
    return TranslationProfile.values.firstWhere(
      (profile) => profile.settings == current,
      orElse: () => TranslationProfile.custom,
    );
  }
}

enum TranslationProfile {
  economy,
  balanced,
  highQuality,
  custom;

  TranslationProfileSettings? get settings => this == custom
      ? null
      : (
          tokenSavingMode: this == economy,
          residualQualityCheck: true,
          styleProfileEnabled: this != economy,
          semanticQualityCheck: this != economy,
          semanticReviewScope: this == highQuality
              ? SemanticReviewScope.all
              : SemanticReviewScope.risksOnly,
          autoApplyVerifiedCorrections: false,
          retryIncompleteReviews: false,
        );

  TranslationConfig applyTo(TranslationConfig config) {
    final values = settings;
    if (values == null) return config;
    return config.copyWith(
      tokenSavingMode: values.tokenSavingMode,
      residualQualityCheck: values.residualQualityCheck,
      styleProfileEnabled: values.styleProfileEnabled,
      semanticQualityCheck: values.semanticQualityCheck,
      semanticReviewScope: values.semanticReviewScope,
      autoApplyVerifiedCorrections: values.autoApplyVerifiedCorrections,
      retryIncompleteReviews: values.retryIncompleteReviews,
    );
  }
}
