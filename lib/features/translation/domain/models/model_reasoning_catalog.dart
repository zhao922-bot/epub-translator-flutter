part of 'model_capability_profile.dart';

/// Only a finite set of short effort identifiers crosses the catalog boundary.
/// Never accept parameter names, free-form bodies or arbitrary request fields.
class ModelEffortInfo {
  const ModelEffortInfo._(
    this.levels,
    this.mandatory, {
    required this.defaultLevel,
    required this.offByDefault,
    required this.supportsRouterBudget,
  });

  final List<String> levels;
  final bool mandatory;
  final String? defaultLevel;
  final bool offByDefault;
  final bool supportsRouterBudget;

  static final _value = RegExp(r'^[a-z][a-z0-9_-]{0,23}$');
  static bool validValue(String value) =>
      _value.hasMatch(value) &&
      !value.startsWith('sk-') &&
      !const {
        'custom',
        'automatic',
        'on',
        'off',
        'no_thinking',
        'no-thinking',
        'enabled',
        'disabled',
        'persistent',
        'null',
        'true',
        'false',
      }.contains(value);

  static ModelEffortInfo? _parse(
    Object? raw,
    bool mandatory, {
    bool allowNone = true,
    Object? defaultLevel,
    bool offByDefault = false,
    bool supportsRouterBudget = false,
  }) {
    final levels = <String>{};
    if (raw is List && raw.length <= 32) {
      for (final entry in raw) {
        final value = entry is Map ? entry['effort'] : entry;
        if (value is! String || !validValue(value)) continue;
        if (value == 'none' && (mandatory || !allowNone)) continue;
        levels.add(value);
      }
    } else if (!mandatory && !supportsRouterBudget) {
      return null;
    }
    return ModelEffortInfo._(
      List.unmodifiable(levels),
      mandatory,
      defaultLevel:
          defaultLevel is String &&
              defaultLevel != 'none' &&
              levels.contains(defaultLevel)
          ? defaultLevel
          : null,
      offByDefault:
          !mandatory && (offByDefault || (allowNone && defaultLevel == 'none')),
      supportsRouterBudget: supportsRouterBudget,
    );
  }

  /// Use the selected provider's schema only. Returning an ID, a generic
  /// reasoning flag or a supported parameter name does not prove any level.
  static ModelEffortInfo? fromModel(Uri endpoint, Map<dynamic, dynamic> model) {
    if (_NativeReasoning.isDeepSeek(endpoint)) {
      final effort = model['effort'];
      if (effort is! Map) return null;
      return _parse(
        effort['supported_levels'],
        false,
        allowNone: false,
        defaultLevel: effort['default_level'],
      );
    }
    if (_NativeReasoning.isOpenRouter(endpoint)) {
      // https://openrouter.ai/docs/guides/best-practices/reasoning-tokens
      final reasoning = model['reasoning'];
      if (reasoning is! Map) return null;
      // Missing means no effort selector, explicit null means all gateway levels.
      final values = reasoning['supported_efforts'];
      final allLevels =
          values == null && reasoning.containsKey('supported_efforts');
      return _parse(
        allLevels
            ? [for (final e in ModelReasoningEffort.wireValues) e.name]
            : values,
        reasoning['mandatory'] == true,
        defaultLevel: reasoning['default_effort'],
        offByDefault: reasoning['default_enabled'] == false,
        supportsRouterBudget: reasoning['supports_max_tokens'] == true,
      );
    }
    // Some compatible gateways explicitly advertise their Chat Completions
    // efforts, as strings or as objects with an effort and a description.
    return _parse(
      model['supported_reasoning_efforts'],
      model['reasoning_required'] == true,
    );
  }

  Map<String, Object> toJson() => {
    'levels': levels,
    'mandatory': mandatory,
    'defaultLevel': ?defaultLevel,
    if (offByDefault) 'offByDefault': true,
    if (supportsRouterBudget) 'supportsRouterBudget': true,
  };

  static ModelEffortInfo? fromJson(Object? value) =>
      value is Map && value['mandatory'] is bool
      ? _parse(
          value['levels'],
          value['mandatory'] as bool,
          defaultLevel: value['defaultLevel'],
          offByDefault: value['offByDefault'] == true,
          supportsRouterBudget: value['supportsRouterBudget'] == true,
        )
      : null;
}

/// Encodes only verified Chat Completions contracts. Similar model names on
/// third-party gateways are not evidence of a compatible request shape.
class _NativeReasoning {
  const _NativeReasoning({
    this.efforts = const {},
    this.thinkingField,
    this.usesCompletionTokenLimit = false,
    this.contextWindowTokens,
    this.mandatory = false,
  });

  final Set<ModelReasoningEffort> efforts;
  final CustomReasoningField? thinkingField;
  final bool usesCompletionTokenLimit;
  final int? contextWindowTokens;
  final bool mandatory;

  static bool _official(Uri uri, String host, String path) =>
      uri.scheme == 'https' &&
      uri.port == 443 &&
      uri.host == host &&
      uri.path == path;
  static bool isDeepSeek(Uri uri) => _official(uri, 'api.deepseek.com', '/v1');
  static bool isOpenRouter(Uri uri) =>
      _official(uri, 'openrouter.ai', '/api/v1');

  static const lowHighMax = {
    ModelReasoningEffort.low,
    ModelReasoningEffort.high,
    ModelReasoningEffort.max,
  };
  static const _highMax = {ModelReasoningEffort.high, ModelReasoningEffort.max};
  static const _standard = {
    ModelReasoningEffort.low,
    ModelReasoningEffort.medium,
    ModelReasoningEffort.high,
  };
  static const _minimal = {ModelReasoningEffort.minimal, ..._standard};
  static const _gpt51 = {ModelReasoningEffort.none, ..._standard};
  static const _gpt54 = {..._gpt51, ModelReasoningEffort.xhigh};
  static const _gpt56 = {..._gpt54, ModelReasoningEffort.max};

  static final _regionalDashScope = RegExp(
    r'^[a-z0-9][a-z0-9-]{0,62}\.(cn-beijing|cn-hongkong|ap-southeast-1|us-east-1|eu-central-1|ap-northeast-1)\.maas\.aliyuncs\.com$',
  );

  static _NativeReasoning? lookup(Uri? uri, String model) {
    if (uri == null || uri.scheme != 'https' || uri.port != 443) return null;
    // https://api-docs.deepseek.com/quick_start/pricing
    // https://api-docs.deepseek.com/guides/thinking_mode
    if (isDeepSeek(uri) &&
        const {
          'deepseek-flash',
          'deepseek-v4-flash',
          'deepseek-v4-flash-vision-exp',
          'deepseek-v4-pro',
        }.contains(model)) {
      return const _NativeReasoning(
        efforts: lowHighMax,
        thinkingField: CustomReasoningField.thinkingType,
        contextWindowTokens: 1000000,
      );
    }
    // https://docs.z.ai/guides/capabilities/thinking
    if (uri.host == 'api.z.ai' &&
        const {'/api/paas/v4', '/api/coding/paas/v4'}.contains(uri.path)) {
      return switch (model) {
        'glm-5.4' || 'glm-5.3' => const _NativeReasoning(
          efforts: lowHighMax,
          mandatory: true,
          contextWindowTokens: 1000000,
        ),
        'glm-5.3-flash' => const _NativeReasoning(
          efforts: lowHighMax,
          mandatory: true,
        ),
        'glm-5.2' => const _NativeReasoning(
          efforts: _highMax,
          thinkingField: CustomReasoningField.thinkingType,
        ),
        'glm-5.1' ||
        'glm-5' ||
        'glm-4.7' ||
        'glm-4.6' => const _NativeReasoning(
          thinkingField: CustomReasoningField.thinkingType,
        ),
        _ => null,
      };
    }
    // https://developers.openai.com/api/docs/models
    // Only aliases and snapshots with Chat Completions support.
    if (_official(uri, 'api.openai.com', '/v1')) {
      return switch (model) {
        'gpt-5' ||
        'gpt-5-2025-08-07' ||
        'gpt-5-mini' ||
        'gpt-5-mini-2025-08-07' ||
        'gpt-5-nano' ||
        'gpt-5-nano-2025-08-07' => const _NativeReasoning(
          efforts: _minimal,
          usesCompletionTokenLimit: true,
          contextWindowTokens: 400000,
          mandatory: true,
        ),
        'gpt-5.1' || 'gpt-5.1-2025-11-13' => const _NativeReasoning(
          efforts: _gpt51,
          usesCompletionTokenLimit: true,
          contextWindowTokens: 400000,
        ),
        'gpt-5.2' ||
        'gpt-5.2-2025-12-11' ||
        'gpt-5.4-mini' ||
        'gpt-5.4-mini-2026-03-17' ||
        'gpt-5.4-nano' ||
        'gpt-5.4-nano-2026-03-17' => const _NativeReasoning(
          efforts: _gpt54,
          usesCompletionTokenLimit: true,
          contextWindowTokens: 400000,
        ),
        'gpt-5.4' ||
        'gpt-5.4-2026-03-05' ||
        'gpt-5.5' ||
        'gpt-5.5-2026-04-23' => const _NativeReasoning(
          efforts: _gpt54,
          usesCompletionTokenLimit: true,
          contextWindowTokens: 1050000,
        ),
        'gpt-5.6' || 'gpt-5.6-sol' => const _NativeReasoning(
          efforts: _gpt56,
          usesCompletionTokenLimit: true,
          contextWindowTokens: 1050000,
        ),
        _ => null,
      };
    }
    // https://ai.google.dev/gemini-api/docs/openai
    if (_official(uri, 'generativelanguage.googleapis.com', '/v1beta/openai')) {
      return switch (model) {
        'gemini-3-flash-preview' ||
        'gemini-3.1-flash-lite' ||
        'gemini-3.1-flash-lite-preview' => const _NativeReasoning(
          efforts: _minimal,
          mandatory: true,
        ),
        'gemini-4-carbon' => const _NativeReasoning(
          efforts: _standard,
          mandatory: true,
        ),
        'gemini-4-neon' || 'gemini-4-hydrogen' => const _NativeReasoning(
          efforts: {..._standard, ModelReasoningEffort.xhigh},
          mandatory: true,
        ),
        'gemini-helium' => const _NativeReasoning(
          efforts: {..._minimal, ModelReasoningEffort.xhigh},
          mandatory: true,
        ),
        _ => null,
      };
    }
    // https://help.aliyun.com/zh/model-studio/deep-thinking
    if ((const {
              'dashscope.aliyuncs.com',
              'dashscope-intl.aliyuncs.com',
              'dashscope-us.aliyuncs.com',
            }.contains(uri.host) ||
            _regionalDashScope.hasMatch(uri.host)) &&
        uri.path == '/compatible-mode/v1') {
      return switch (model) {
        // https://help.aliyun.com/zh/model-studio/deepseek-api
        // The unversioned Pro alias on DashScope omits low.
        'deepseek-v4-pro' => const _NativeReasoning(
          efforts: _highMax,
          thinkingField: CustomReasoningField.enableThinking,
        ),
        'deepseek-v4.1-flash' ||
        'deepseek-v4-flash-0731' ||
        'deepseek-v4-pro-0813' => const _NativeReasoning(
          efforts: lowHighMax,
          thinkingField: CustomReasoningField.enableThinking,
        ),
        'deepseek-r1-distill-qwen-1.5b' ||
        'deepseek-r1-distill-qwen-7b' ||
        'deepseek-r1-distill-qwen-14b' ||
        'deepseek-r1-distill-qwen-32b' ||
        'deepseek-r1-distill-llama-8b' ||
        'deepseek-r1-distill-llama-70b' ||
        'siliconflow/deepseek-r1-0528' ||
        'vanchin/deepseek-r1' ||
        'qwen3.7-max-preview' ||
        'qwen3.7-max-2026-05-17' ||
        'kimi-k2.7-code' => const _NativeReasoning(mandatory: true),
        'siliconflow/deepseek-v3.2' ||
        'siliconflow/deepseek-v3.1-terminus' ||
        'vanchin/deepseek-v3.2-think' ||
        'vanchin/deepseek-v3.1-terminus' ||
        'qwen3.5-plus' ||
        'qwen3.5-plus-2026-02-15' ||
        'qwen3.5-flash' ||
        'qwen3.5-flash-2026-02-23' ||
        'qwen3.6-plus' ||
        'qwen3.6-plus-2026-04-02' ||
        'qwen3.6-flash-2026-04-16' ||
        'qwen3.7-plus' ||
        'qwen3.7-plus-2026-05-26' ||
        'qwen3.7-flash' ||
        'qwen3.7-flash-2026-07-15' => const _NativeReasoning(
          thinkingField: CustomReasoningField.enableThinking,
        ),
        // Effective levels, excluding aliases that map to another level.
        // https://help.aliyun.com/zh/model-studio/qwen-api-via-openai-chat-completions/
        'qwen4-max' || 'qwen4-35b-a3b' => const _NativeReasoning(
          efforts: {
            ModelReasoningEffort.none,
            ModelReasoningEffort.low,
            ModelReasoningEffort.high,
            ModelReasoningEffort.xhigh,
          },
        ),
        'qwen3.8-max' ||
        'qwen3.8-max-0902' ||
        'qwen3.8-flash' ||
        'qwen3.8-2.4t-a95b' ||
        'qwen3.8-27b' => const _NativeReasoning(
          efforts: {
            ModelReasoningEffort.none,
            ModelReasoningEffort.low,
            ModelReasoningEffort.medium,
            ModelReasoningEffort.xhigh,
          },
        ),
        'qwen3.6-flash' => const _NativeReasoning(
          efforts: {
            ModelReasoningEffort.low,
            ModelReasoningEffort.medium,
            ModelReasoningEffort.xhigh,
          },
          thinkingField: CustomReasoningField.enableThinking,
        ),
        'minimax/minimax-m4' ||
        'minimax/minimax-m3.1-flash' => const _NativeReasoning(
          efforts: {
            ..._standard,
            ModelReasoningEffort.xhigh,
            ModelReasoningEffort.max,
          },
          mandatory: true,
        ),
        'glm-5.3' ||
        'glm-5.3-prime' ||
        'zhipu/glm-5.3' ||
        'zhipu/glm-5.3-flash' ||
        'zhipu/glm-5.3-flashx' ||
        'zhipu/glm-5.4' ||
        'glm-5.4' => const _NativeReasoning(
          efforts: lowHighMax,
          mandatory: true,
        ),
        _ => null,
      };
    }
    // https://docs.siliconflow.cn/en/api-reference/chat-completions/chat-completions
    if (_official(uri, 'api.siliconflow.cn', '/v1') &&
        const {
          'pro/deepseek-ai/deepseek-v4',
          'deepseek-ai/deepseek-v4-flash',
          'pro/zai-org/glm-5.2',
        }.contains(model)) {
      return const _NativeReasoning(efforts: _highMax);
    }
    return null;
  }
}
