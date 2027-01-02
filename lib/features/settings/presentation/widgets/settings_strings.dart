import '../../../../shared/localization/app_strings.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../application/model_catalog_models.dart';

extension SettingsCopy on AppStrings {
  String get fetchModels => isChinese ? '获取模型' : 'Fetch models';

  String catalogError(ModelCatalogError problem) => switch (problem) {
    ModelCatalogError.address =>
      isChinese ? '请填写有效的接口地址。' : 'Enter a valid API base URL.',
    ModelCatalogError.missingKey =>
      isChinese
          ? '请先填写此接口的 API 密钥。'
          : 'Enter the API key for this endpoint first.',
    ModelCatalogError.credentials =>
      isChinese
          ? '密钥未通过验证，请检查密钥和接口地址。'
          : 'The key was rejected. Check the key and endpoint.',
    ModelCatalogError.denied =>
      isChinese ? '当前密钥无权读取模型列表。' : 'This key cannot access the model list.',
    ModelCatalogError.unsupported =>
      isChinese
          ? '此地址未提供可直接读取的模型列表。'
          : 'No model list is available directly at this endpoint.',
    ModelCatalogError.rateLimited =>
      isChinese ? '查询过于频繁，请稍后再试。' : 'Too many requests. Try again later.',
    ModelCatalogError.invalidResponse =>
      isChinese
          ? '无法识别服务商返回的模型列表。'
          : 'The provider returned an unrecognized model list.',
    ModelCatalogError.empty =>
      isChinese
          ? '接口没有返回可选的模型。'
          : 'The endpoint returned no selectable models.',
    ModelCatalogError.tooLarge =>
      isChinese ? '模型列表过大，已停止读取。' : 'The model list was too large to load.',
    ModelCatalogError.timeout =>
      isChinese
          ? '获取模型超时，请检查网络后重试。'
          : 'The request timed out. Check your connection and try again.',
    ModelCatalogError.proxy =>
      isChinese
          ? '请检查代理地址和认证信息。'
          : 'Check your proxy settings and credentials.',
    ModelCatalogError.cancelled =>
      isChinese ? '已取消获取模型。' : 'Model lookup cancelled.',
    ModelCatalogError.server =>
      isChinese
          ? '服务商暂时无法提供模型列表。'
          : 'The provider could not return a model list.',
    ModelCatalogError.network =>
      isChinese
          ? '无法连接服务商，请检查地址和网络。'
          : 'Cannot reach the provider. Check the address and connection.',
  };

  String reasoningOptions(
    ModelCapabilityProfile caps, {
    ModelEffortInfo? info,
  }) {
    final defaultLevel = info?.offByDefault == true ? null : info?.defaultLevel;
    String label(String name, String display) {
      if (name != defaultLevel) return display;
      return isChinese ? '$display（默认）' : '$display (default)';
    }

    final choices = [
      for (final level in ModelReasoningEffort.wireValues)
        if (caps.supportedEfforts.contains(level))
          label(
            level.name,
            isChinese
                ? reasoningEffortLabel(level).split('（').first
                : level.name,
          ),
      for (final extra in caps.additionalEfforts) label(extra, extra),
    ];
    return [
      if (caps.requiresThinking)
        isChinese ? '始终思考' : 'Thinking required'
      else if (caps.supportsThinkingSwitch)
        isChinese ? '可关闭思考' : 'Thinking on/off',
      if (choices.isNotEmpty) choices.join(isChinese ? '、' : ', '),
      if (caps.supportsRouterBudget) isChinese ? '可设思考预算' : 'Budget available',
      if (!caps.requiresThinking && info?.offByDefault == true)
        isChinese ? '默认关闭' : 'Off by default',
    ].join(' · ');
  }

  String get modelReasoningEffort => isChinese ? '思考强度' : 'Reasoning effort';

  String reasoningEffortLabel(ModelReasoningEffort effort) => switch (effort) {
    ModelReasoningEffort.automatic => isChinese ? '自动（按模型适配）' : 'Automatic',
    ModelReasoningEffort.providerDefault =>
      isChinese ? '服务商默认' : 'Provider default',
    ModelReasoningEffort.none => isChinese ? '关闭（none）' : 'Off (none)',
    ModelReasoningEffort.minimal => isChinese ? '极低（minimal）' : 'Minimal',
    ModelReasoningEffort.low => isChinese ? '较低（low）' : 'Low',
    ModelReasoningEffort.medium => isChinese ? '中等（medium）' : 'Medium',
    ModelReasoningEffort.high => isChinese ? '较高（high）' : 'High',
    ModelReasoningEffort.xhigh =>
      isChinese ? '极高（xhigh）' : 'Extra high (xhigh)',
    ModelReasoningEffort.max => isChinese ? '最高（max）' : 'Maximum (max)',
    ModelReasoningEffort.custom =>
      isChinese ? '自定义推理参数' : 'Custom reasoning parameter',
  };

  String savedReasoningChoice(ModelReasoningEffort effort) => isChinese
      ? '已保存（当前接口未验证）：${reasoningEffortLabel(effort)}'
      : '${reasoningEffortLabel(effort)} (saved, unverified for this endpoint)';

  String get thinkingOffBody => isChinese
      ? '已关闭思考。重新开启后可调节强度。'
      : 'Turn thinking on to adjust the effort.';
  String get automaticThinkingOffBody => isChinese
      ? '当前接口默认关闭思考，可选服务商默认来省略此设置。'
      : 'Automatic turns thinking off here. Choose provider default to omit this setting.';
  String get unverifiedReasoningBody => isChinese
      ? '此接口未确认该模型的思考档位。默认沿用服务商设置，也可以按文档手动配置。'
      : 'No verified levels for this model. Use the provider default or configure a documented parameter.';

  String get automaticReasoningBody => isChinese
      ? '节省 Token 模式对普通正文使用当前接口已验证的低推理设置。'
      : 'Token-saving mode uses verified low-reasoning settings for ordinary text.';

  String get providerDefaultReasoningBody => isChinese
      ? '请求省略推理强度、思考开关和思考预算参数。'
      : 'Requests omit reasoning effort, thinking mode, and thinking budget.';

  String get thinkingMode => isChinese ? '思考模式' : 'Thinking mode';

  String thinkingModeLabel(ModelThinkingMode mode) => switch (mode) {
    ModelThinkingMode.automatic => isChinese ? '自动' : 'Automatic',
    ModelThinkingMode.enabled => isChinese ? '开启' : 'Enabled',
    ModelThinkingMode.disabled => isChinese ? '关闭' : 'Disabled',
  };

  String get configureCustomReasoning =>
      isChinese ? '设置自定义推理参数' : 'Configure custom reasoning';

  String customReasoningBody(String model) => isChinese
      ? '选择当前接口为 $model 声明支持的参数和值。设置仅用于此接口和模型。'
      : 'Choose a parameter and value documented for $model. This setting applies to the current endpoint and model.';

  String get reasoningParameter => isChinese ? '请求参数' : 'Request parameter';
  String get reasoningValue => isChinese ? '参数值' : 'Parameter value';
  String get reasoningBudget =>
      isChinese ? '思考预算（Token）' : 'Thinking budget (tokens)';
  String get applyCustomReasoning => isChinese ? '应用参数' : 'Apply parameter';
  String get settingsConflictSnackBar => isChinese
      ? '设置已被其他实例修改，请重新加载后再编辑。'
      : 'Settings changed in another instance; reload before editing.';

  String get endpointTemplates => isChinese ? '接口模板' : 'Endpoint templates';

  String get confirmEndpointChange =>
      isChinese ? '将已保存的密钥用于新接口？' : 'Use the saved key with this endpoint?';

  String savedKeyEndpointChange(String endpoint) => isChinese
      ? '连接测试和翻译请求会将当前自定义 API 密钥发送到 $endpoint。'
      : 'Connection tests and translation requests will send your current Custom API key to $endpoint.';

  String get useEndpoint => isChinese ? '使用此接口' : 'Use endpoint';

  String endpointChangeWithoutKey(String? previous, String? next) {
    final empty = isChinese ? '未设置' : 'Unset';
    final change = '${previous ?? empty} → ${next ?? empty}';
    return isChinese
        ? '$change\n\n新地址不会沿用旧密钥。切换后请重新输入自定义密钥。'
        : '$change\n\nThe previous key will not be sent to the new endpoint. Enter a new custom key after switching.';
  }

  String get insecureEndpointWarning => isChinese
      ? '此远程地址使用未加密的 HTTP，密钥和书籍内容可能暴露。建议使用 HTTPS。'
      : 'This remote HTTP address sends the key and book without encryption. Use HTTPS.';

  String get ollamaKeyHint => isChinese
      ? '连接本机免认证服务时可留空。'
      : 'Leave blank for a local server that does not require a key.';

  String get tokenSavingMode => isChinese ? '节省 Token 模式' : 'Token-saving mode';

  String get tokenSavingModeBody => isChinese
      ? '缩减请求中的上下文，合并合适的请求，并在有需要时局部修复。保留你设置的本地质量检查。'
      : 'Send less context, group suitable requests, and repair only the parts that need it. Keeps your local quality checks.';

  String get streamingApi => isChinese ? '流式 API 响应' : 'Stream API responses';

  String get streamingApiBody => isChinese
      ? '使用支持流式响应的接口逐步接收译文。'
      : 'Receive translations incrementally from compatible endpoints.';

  String editExactValue(String setting) =>
      isChinese ? '输入精确值（$setting）' : 'Enter an exact value ($setting)';

  String numericRange(int min, int max) => '$min–$max';
}
