import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'chat_api_endpoint.dart';

part 'model_reasoning_catalog.dart';

enum ModelReasoningEffort {
  automatic,
  low,
  high,
  max,
  providerDefault,
  none,
  minimal,
  medium,
  xhigh,
  custom;

  static const wireValues = [none, minimal, low, medium, high, xhigh, max];
}

enum ModelThinkingMode { automatic, enabled, disabled }

/// Each choice writes only the named reasoning field. No arbitrary JSON can
/// override the model, messages, transport, or other request parameters.
enum CustomReasoningField {
  effort('reasoning_effort'),
  thinkingType('thinking.type'),
  enableThinking('enable_thinking'),
  thinkingBudget('thinking_budget'),
  routerEffort('reasoning.effort'),
  routerEnabled('reasoning.enabled'),
  routerBudget('reasoning.max_tokens');

  const CustomReasoningField(this.wireLabel);

  final String wireLabel;

  bool get isEffort => this == effort || this == routerEffort;
  bool get isBudget => this == thinkingBudget || this == routerBudget;

  String? normalizeValue(String value) {
    if (isEffort) {
      return ModelEffortInfo.validValue(value) ? value : null;
    }
    if (isBudget) {
      final budget = int.tryParse(value, radix: 10);
      return budget != null && budget >= 1 && budget <= 32768
          ? '$budget'
          : null;
    }
    return const {'enabled', 'disabled'}.contains(value) ? value : null;
  }

  /// Encode a preselected, validated value (also used by capability checks).
  Map<String, Object> parametersFor(String value) {
    if (normalizeValue(value) != value) {
      throw ArgumentError('Invalid reasoning value');
    }
    return _parameters(value);
  }

  Map<String, Object> _parameters(String value) => switch (this) {
    effort => {'reasoning_effort': value},
    thinkingType => {
      'thinking': Map<String, Object>.unmodifiable({'type': value}),
    },
    enableThinking => {'enable_thinking': value == 'enabled'},
    thinkingBudget => {'thinking_budget': int.parse(value)},
    routerEffort => {
      'reasoning': Map<String, Object>.unmodifiable({'effort': value}),
    },
    routerEnabled => {
      'reasoning': Map<String, Object>.unmodifiable({
        'enabled': value == 'enabled',
      }),
    },
    routerBudget => {
      'reasoning': Map<String, Object>.unmodifiable({
        'max_tokens': int.parse(value),
      }),
    },
  };
}

/// A user-declared parameter applies only to the endpoint/model they configured.
/// The route digest avoids persisting a second copy of the base URL.
class CustomReasoningParameters {
  const CustomReasoningParameters._(this._route, this.field, this.value);

  static CustomReasoningParameters? forEndpoint({
    required String baseUrl,
    required String model,
    required CustomReasoningField field,
    required String value,
  }) {
    final normalized = field.normalizeValue(value.trim());
    if (normalized == null || baseUrl.trim().isEmpty || model.trim().isEmpty) {
      return null;
    }
    return CustomReasoningParameters._(
      routeKey(baseUrl, model),
      field,
      normalized,
    );
  }

  final String _route;
  final CustomReasoningField field;
  final String value;

  static String routeKey(String baseUrl, String model) => sha256
      .convert(utf8.encode(jsonEncode([baseUrl.trim(), model.trim()])))
      .toString();

  bool matches(String baseUrl, String model) =>
      _route == routeKey(baseUrl, model);

  Map<String, String> toJson() => {
    'route': _route,
    'field': field.name,
    'value': value,
  };

  static CustomReasoningParameters? fromJson(Object? json) {
    if (json is! Map) return null;
    final route = json['route'];
    final value = json['value'];
    if (route is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(route) ||
        value is! String) {
      return null;
    }
    for (final field in CustomReasoningField.values) {
      if (field.name != json['field']) continue;
      final normalized = field.normalizeValue(value);
      if (normalized != null) {
        return CustomReasoningParameters._(route, field, normalized);
      }
    }
    return null;
  }
}

/// Resolved from the active Chat Completions endpoint and model identifier.
class ModelCapabilityProfile {
  const ModelCapabilityProfile._({
    required this.normalizedHost,
    required this.normalizedModel,
    required this.isGlm53,
    required this.supportedEfforts,
    required this.thinkingField,
    required this.requiresThinking,
    required this.acceptsSavedCustom,
    required this.supportsRouterBudget,
    required this.effortField,
    required this.additionalEfforts,
    required this.contextWindowTokens,
    required this.reasoningParameters,
    required this.ordinaryBodyReasoningParameters,
    required this.bodyUsesLowerReasoning,
    required this.bodyThinksByDefault,
    required this.forceProviderDefaults,
    required this.automaticThinkingDisabled,
    required this.needsReasoningHeadroom,
    required this.usesCompletionTokenLimit,
    required this.reasoningCacheIdentity,
  });

  final String normalizedHost;
  final String normalizedModel;
  final bool isGlm53;
  final Set<ModelReasoningEffort> supportedEfforts;
  final CustomReasoningField? thinkingField;
  bool get supportsThinkingSwitch => thinkingField != null;
  final bool requiresThinking;
  final bool acceptsSavedCustom;
  final bool supportsRouterBudget;
  final CustomReasoningField effortField;
  final List<String> additionalEfforts;
  final int? contextWindowTokens;
  final Map<String, Object> reasoningParameters;
  final Map<String, Object> ordinaryBodyReasoningParameters;
  final bool forceProviderDefaults;
  final bool automaticThinkingDisabled;
  final bool needsReasoningHeadroom;
  final bool usesCompletionTokenLimit;
  final String? reasoningCacheIdentity;
  final bool bodyUsesLowerReasoning;
  final bool bodyThinksByDefault;

  bool bodyNeedsReasoningHeadroom({required bool preferLowReasoning}) =>
      (needsReasoningHeadroom || bodyThinksByDefault) &&
      !(preferLowReasoning && bodyUsesLowerReasoning);

  bool get supportsSseStreaming => true;
  String? get effectiveReasoningEffort =>
      reasoningParameters['reasoning_effort'] as String?;

  static final RegExp _glm53Pattern = RegExp(r'(^|/)glm-5\.3(?:-flash)?$');
  static const _noReasoningFields = <String, Object>{};
  static const _thinkingDisabled = <String, Object>{
    'thinking': {'type': 'disabled'},
  };

  static ModelCapabilityProfile resolve({
    required String apiBaseUrl,
    required String model,
    required ModelReasoningEffort reasoningEffort,
    bool tokenSavingMode = false,
    ModelThinkingMode thinkingMode = ModelThinkingMode.automatic,
    CustomReasoningParameters? customReasoning,
    ModelEffortInfo? advertised,
  }) {
    final uri = normalizedChatApiBaseUri(apiBaseUrl);
    final host = uri?.host ?? '';
    final normalizedModel = model.trim().toLowerCase();
    final isGlm53 = _glm53Pattern.hasMatch(normalizedModel);
    final native = _NativeReasoning.lookup(uri, normalizedModel);
    final mandatory =
        native?.mandatory == true || advertised?.mandatory == true;
    final toggleField = mandatory ? null : native?.thinkingField;
    final canToggleThinking = toggleField != null;
    final effortField = uri != null && _NativeReasoning.isOpenRouter(uri)
        ? CustomReasoningField.routerEffort
        : CustomReasoningField.effort;
    final supportsRouterBudget =
        effortField == CustomReasoningField.routerEffort &&
        advertised?.supportsRouterBudget == true;
    final efforts = advertised == null
        ? native?.efforts ?? const <ModelReasoningEffort>{}
        : Set<ModelReasoningEffort>.unmodifiable(
            ModelReasoningEffort.wireValues.where(
              (effort) =>
                  advertised.levels.contains(effort.name) &&
                  (effort != ModelReasoningEffort.none ||
                      (!mandatory && !canToggleThinking)),
            ),
          );
    final additionalEfforts = advertised == null
        ? const <String>[]
        : List<String>.unmodifiable(
            advertised.levels.where(
              (name) =>
                  !ModelReasoningEffort.wireValues.any((e) => e.name == name),
            ),
          );
    final useCompletionLimit = native?.usesCompletionTokenLimit ?? false;
    final edgefnAlias =
        !mandatory &&
        host == 'api.edgefn.net' &&
        normalizedModel == 'deepseek-v4-flash-0731' &&
        uri?.scheme == 'https' &&
        uri?.port == 443 &&
        uri?.path == '/v1';
    final automatic = reasoningEffort == ModelReasoningEffort.automatic;
    final providerDefault =
        reasoningEffort == ModelReasoningEffort.providerDefault;
    final custom = reasoningEffort == ModelReasoningEffort.custom;
    final legacyAutoLow =
        automatic &&
        isGlm53 &&
        !tokenSavingMode &&
        ((native == null && advertised == null) ||
            efforts.contains(ModelReasoningEffort.low));
    final legacyManual =
        !tokenSavingMode &&
        native == null &&
        advertised == null &&
        _NativeReasoning.lowHighMax.contains(reasoningEffort);
    final automaticThinkingDisabled = automatic && edgefnAlias;
    final normal = <String, Object>{};
    // A change in advertised capabilities must also invalidate a previously
    // saved manual override, even if it was inactive at refresh time.
    final acceptsSavedCustom =
        customReasoning != null &&
        customReasoning.matches(apiBaseUrl, model) &&
        ((native == null && advertised == null) ||
            customReasoning.field == toggleField ||
            (supportsRouterBudget &&
                customReasoning.field == CustomReasoningField.routerBudget) ||
            (customReasoning.field == effortField &&
                (efforts.any((e) => e.name == customReasoning.value) ||
                    additionalEfforts.contains(customReasoning.value))));
    // Catalog levels not present in the enum still use the normal switch.
    final customLevel =
        acceptsSavedCustom && customReasoning.field == effortField;
    final nativeToggle =
        canToggleThinking && !providerDefault && (!custom || customLevel)
        ? thinkingMode
        : ModelThinkingMode.automatic;
    if (nativeToggle != ModelThinkingMode.automatic) {
      normal.addAll(toggleField!._parameters(nativeToggle.name));
    }
    if (custom &&
        acceptsSavedCustom &&
        nativeToggle != ModelThinkingMode.disabled) {
      normal.addAll(customReasoning.field._parameters(customReasoning.value));
    } else if (!providerDefault && !custom) {
      if (automaticThinkingDisabled) normal.addAll(_thinkingDisabled);
      if (nativeToggle != ModelThinkingMode.disabled) {
        if (legacyAutoLow) {
          normal.addAll(effortField._parameters('low'));
        } else if (legacyManual || efforts.contains(reasoningEffort)) {
          normal.addAll(effortField._parameters(reasoningEffort.name));
        }
      }
    }

    Map<String, Object> ordinaryBody = normal;
    if (tokenSavingMode &&
        automatic &&
        nativeToggle == ModelThinkingMode.automatic) {
      if (canToggleThinking) {
        ordinaryBody = toggleField._parameters('disabled');
      } else if (edgefnAlias) {
        ordinaryBody = _thinkingDisabled;
      } else if (efforts.contains(ModelReasoningEffort.low)) {
        final effort = efforts.contains(ModelReasoningEffort.none)
            ? 'none'
            : 'low';
        ordinaryBody = effortField._parameters(effort);
      }
    }

    final disablesThinking =
        nativeToggle == ModelThinkingMode.disabled ||
        automaticThinkingDisabled ||
        normal['reasoning_effort'] == 'none' ||
        normal['enable_thinking'] == false ||
        (normal['thinking'] as Map?)?['type'] == 'disabled' ||
        (normal['reasoning'] as Map?)?['enabled'] == false ||
        (normal['reasoning'] as Map?)?['effort'] == 'none';
    final headroom =
        !disablesThinking &&
        (mandatory ||
            (isGlm53 && (!tokenSavingMode || native != null)) ||
            useCompletionLimit ||
            normal.isNotEmpty);
    final additional = Map.of(normal)..remove('reasoning_effort');
    if (automaticThinkingDisabled) additional.remove('thinking');
    final cacheIdentity =
        additional.isNotEmpty ||
            !identical(ordinaryBody, normal) ||
            (!automaticThinkingDisabled && edgefnAlias) ||
            useCompletionLimit
        ? 'reasoning-v1:${jsonEncode([additional, ordinaryBody, useCompletionLimit])}'
        : null;
    return ModelCapabilityProfile._(
      normalizedHost: host,
      normalizedModel: normalizedModel,
      isGlm53: isGlm53,
      supportedEfforts: efforts,
      thinkingField: toggleField,
      requiresThinking: mandatory,
      acceptsSavedCustom: acceptsSavedCustom,
      supportsRouterBudget: supportsRouterBudget,
      effortField: effortField,
      additionalEfforts: additionalEfforts,
      contextWindowTokens: native?.contextWindowTokens,
      reasoningParameters: normal.isEmpty
          ? _noReasoningFields
          : Map.unmodifiable(normal),
      ordinaryBodyReasoningParameters: Map.unmodifiable(ordinaryBody),
      bodyUsesLowerReasoning: !identical(ordinaryBody, normal),
      bodyThinksByDefault:
          tokenSavingMode &&
          (native != null || advertised != null) &&
          !disablesThinking,
      forceProviderDefaults: providerDefault,
      automaticThinkingDisabled: automaticThinkingDisabled,
      needsReasoningHeadroom: headroom,
      usesCompletionTokenLimit: useCompletionLimit,
      reasoningCacheIdentity: cacheIdentity,
    );
  }
}
