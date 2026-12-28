part of 'translation_config.dart';

/// A bounded list of per-route overrides. The active choice stays in the
/// original top-level fields for compatibility with existing installations.
/// Only the selected model's effort metadata is saved, never the full catalog.
class ModelReasoningPreference {
  const ModelReasoningPreference({
    this.effort = ModelReasoningEffort.automatic,
    this.mode = ModelThinkingMode.automatic,
    this.custom,
    this.advertised,
  });

  final ModelReasoningEffort effort;
  final ModelThinkingMode mode;
  final CustomReasoningParameters? custom;
  final ModelEffortInfo? advertised;
  static const maxEntries = 64;

  Map<String, Object> toJson() => {
    'effort': effort.name,
    'mode': mode.name,
    if (custom != null) 'custom': custom!.toJson(),
    if (advertised != null) 'advertised': advertised!.toJson(),
  };

  static Map<String, ModelReasoningPreference> readAll(Object? json) {
    if (json is! Map) return const {};
    final result = <String, ModelReasoningPreference>{};
    final validKey = RegExp(r'^[0-9a-f]{64}$');
    for (final entry in json.entries) {
      final key = entry.key;
      final data = entry.value;
      if (key is! String || !validKey.hasMatch(key) || data is! Map) continue;
      result[key] = ModelReasoningPreference(
        effort: ModelReasoningEffort.values.firstWhere(
          (v) => v.name == data['effort'],
          orElse: () => ModelReasoningEffort.automatic,
        ),
        mode: ModelThinkingMode.values.firstWhere(
          (v) => v.name == data['mode'],
          orElse: () => ModelThinkingMode.automatic,
        ),
        custom: CustomReasoningParameters.fromJson(data['custom']),
        advertised: ModelEffortInfo.fromJson(data['advertised']),
      );
      if (result.length >= maxEntries) break;
    }
    return Map.unmodifiable(result);
  }
}

extension ModelReasoningSelection on TranslationConfig {
  bool sameModelConnection(TranslationConfig other) =>
      apiBaseUrl == other.apiBaseUrl &&
      apiKey == other.apiKey &&
      apiProviderSelection == other.apiProviderSelection &&
      model == other.model &&
      httpProxy == other.httpProxy;

  String get reasoningRoute =>
      CustomReasoningParameters.routeKey(apiBaseUrl, model);
  ModelEffortInfo? get advertisedEfforts => modelReasoning.isEmpty
      ? null
      : modelReasoning[reasoningRoute]?.advertised;

  /// Called only when the user changes a model or endpoint. Ordinary copies
  /// (e.g. request overrides) must not rewrite the saved preferences.
  TranslationConfig selectReasoningFrom(
    TranslationConfig previous, {
    bool explicitProfile = false,
    bool refreshed = false,
    ModelEffortInfo? advertised,
  }) {
    final oldKey = previous.reasoningRoute;
    final newKey = reasoningRoute;
    if (oldKey == newKey && !refreshed && !explicitProfile) return this;
    final saved = {...previous.modelReasoning};
    final old = saved.remove(oldKey);
    final oldCustom = previous.customReasoning;
    final matching =
        oldCustom?.matches(previous.apiBaseUrl, previous.model) == true;
    if (previous.apiBaseUrl.isNotEmpty &&
        previous.model.isNotEmpty &&
        (previous.reasoningEffort != ModelReasoningEffort.automatic ||
            previous.thinkingMode != ModelThinkingMode.automatic ||
            matching ||
            old?.advertised != null)) {
      saved[oldKey] = ModelReasoningPreference(
        effort: previous.reasoningEffort,
        mode: previous.thinkingMode,
        custom: matching ? oldCustom : null,
        advertised: old?.advertised,
      );
    }
    final target = saved.remove(newKey);
    final levels = refreshed ? advertised : target?.advertised;
    if (levels != null) {
      saved[newKey] = ModelReasoningPreference(advertised: levels);
    }
    while (saved.length > ModelReasoningPreference.maxEntries) {
      saved.remove(saved.keys.first);
    }
    final custom = explicitProfile ? customReasoning : target?.custom;
    // A catalog-only level must not turn into a manual override when the
    // next response for this model contains nothing but its ID.
    final lostMetadata =
        refreshed && target?.advertised != null && advertised == null;
    final matchingCustom =
        !lostMetadata && custom?.matches(apiBaseUrl, model) == true;
    final selected = copyWith(
      reasoningEffort: explicitProfile
          ? reasoningEffort
          : target?.effort ?? ModelReasoningEffort.automatic,
      thinkingMode: explicitProfile
          ? thinkingMode
          : target?.mode ?? ModelThinkingMode.automatic,
      customReasoning: matchingCustom ? custom : null,
      clearCustomReasoning: !matchingCustom,
      modelReasoning: Map.unmodifiable(saved),
    );
    // A provider can narrow a model's levels or make thinking mandatory.
    // Never replay an obsolete OFF setting or effort after a refresh.
    final caps = selected.capabilities;
    final effort = selected.reasoningEffort;
    final invalidEffort =
        ModelReasoningEffort.wireValues.contains(effort) &&
        !caps.supportedEfforts.contains(effort);
    final invalidCustom =
        effort == ModelReasoningEffort.custom && !caps.acceptsSavedCustom;
    // Preserve old manual settings, but do not apply the historical GLM
    // alias fallback to a newly selected, unverified gateway.
    final unverifiedAlias =
        !explicitProfile &&
        target == null &&
        caps.isGlm53 &&
        caps.supportedEfforts.isEmpty &&
        !caps.requiresThinking;
    return selected.copyWith(
      reasoningEffort: invalidEffort || invalidCustom || unverifiedAlias
          ? ModelReasoningEffort.providerDefault
          : effort,
      thinkingMode: caps.supportsThinkingSwitch || explicitProfile
          ? selected.thinkingMode
          : ModelThinkingMode.automatic,
      clearCustomReasoning: !caps.acceptsSavedCustom,
    );
  }
}
