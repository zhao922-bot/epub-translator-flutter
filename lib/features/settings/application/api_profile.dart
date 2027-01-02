import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../../translation/domain/models/chat_api_endpoint.dart';
import '../../translation/domain/models/translation_config.dart';

/// Safe to show in a confirmation dialog. The key is read from the secure
/// record again after the user confirms this exact revision.
class ApiProfile {
  ApiProfile._(
    this.name,
    this.provider,
    this.endpoint,
    this.model,
    this.streaming,
    this.effort,
    this.thinking,
    this.parameters,
    this.maxOutputTokens,
    this.keyless,
    this._credential,
  );

  final String name;
  final ApiProviderSelection provider;
  final String endpoint;
  final String model;
  final bool streaming;
  final ModelReasoningEffort effort;
  final ModelThinkingMode thinking;
  final CustomReasoningParameters? parameters;
  final int maxOutputTokens;
  final bool keyless;
  // Only used for local comparisons, never serialized or shown in the UI.
  final Digest _credential;
  bool matches(ApiProfile? current) =>
      current != null &&
      _credential == current._credential &&
      jsonEncode(toJson()..remove('name')) ==
          jsonEncode(current.toJson()..remove('name'));

  static bool validName(String name) =>
      name.isNotEmpty &&
      name == name.trim() &&
      name.length <= 64 &&
      !_unsafe.hasMatch(name);

  static final _unsafe = RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');

  static ApiProfile? preview(TranslationConfig config) =>
      _capture(null, config);

  static ApiProfile? capture(String name, TranslationConfig config) =>
      validName(name) ? _capture(name, config) : null;

  static ApiProfile? _capture(String? name, TranslationConfig config) {
    final endpoint = config.apiBaseUrl.trim();
    final model = config.model.trim();
    final key = config.apiKey.trim();
    final custom = config.apiProviderSelection == ApiProviderSelection.custom;
    if (model.isEmpty ||
        _unsafe.hasMatch(model) ||
        _unsafe.hasMatch(endpoint) ||
        _unsafe.hasMatch(key) ||
        !config.hasApiCredential ||
        config.maxOutputTokens < 512 ||
        config.maxOutputTokens > 32768 ||
        [
          ?name,
          endpoint,
          model,
        ].any((v) => v == key || (key.length >= 8 && v.contains(key)))) {
      return null;
    }
    try {
      TranslationConfig.validateApiUrl(endpoint);
      final uri = normalizedChatApiBaseUri(endpoint);
      if (uri == null ||
          uri.host.isEmpty ||
          !{'http', 'https'}.contains(uri.scheme) ||
          uri.port < 1 ||
          uri.port > 65535 ||
          uri.hasFragment ||
          RegExp(r'[\s\\]').hasMatch(endpoint) ||
          uri.userInfo.isNotEmpty) {
        return null;
      }
      if (custom) {
        if (config.customApiBaseUrl.trim() != endpoint ||
            config.customApiKey.trim() != key) {
          return null;
        }
      } else if (uri.origin != 'https://api.deepseek.com' ||
          config.deepseekApiKey.trim() != key) {
        return null;
      }
    } on FormatException {
      return null;
    }
    final parameters = config.customReasoning?.matches(endpoint, model) == true
        ? config.customReasoning
        : null;
    // A custom field for a previous route must not become active later.
    final effort =
        config.reasoningEffort == ModelReasoningEffort.custom &&
            parameters == null
        ? ModelReasoningEffort.providerDefault
        : config.reasoningEffort;
    return ApiProfile._(
      name ?? '',
      config.apiProviderSelection,
      endpoint,
      model,
      config.useStreamingApi,
      effort,
      config.thinkingMode,
      parameters,
      config.maxOutputTokens,
      key.isEmpty,
      sha256.convert(utf8.encode(key)),
    );
  }

  Map<String, Object> toJson() => {
    'name': name,
    'apiProviderSelection': provider.name,
    'apiBaseUrl': endpoint,
    'model': model,
    'useStreamingApi': streaming,
    'reasoningEffort': effort.name,
    'thinkingMode': thinking.name,
    'maxOutputTokens': maxOutputTokens,
    if (parameters != null) 'customReasoning': parameters!.toJson(),
  };

  TranslationConfig applyTo(TranslationConfig current, String key) {
    final custom = provider == ApiProviderSelection.custom;
    return current
        .copyWith(
          apiProviderSelection: provider,
          apiBaseUrl: endpoint,
          apiKey: key,
          model: model,
          customApiBaseUrl: custom ? endpoint : null,
          customApiKey: custom ? key : null,
          customModel: custom ? model : null,
          deepseekApiKey: custom ? null : key,
          useStreamingApi: streaming,
          reasoningEffort: effort,
          thinkingMode: thinking,
          customReasoning: parameters,
          clearCustomReasoning: parameters == null,
          maxOutputTokens: maxOutputTokens,
        )
        .selectReasoningFrom(current, explicitProfile: true);
  }
}
