class SettingsOptionsStrings {
  const SettingsOptionsStrings(this.isChinese);
  final bool isChinese;

  String get changeEndpoint => isChinese ? '更换接口地址？' : 'Change API endpoint?';

  String get clearCustomKey =>
      isChinese ? '切换并清空自定义密钥' : 'Switch and clear custom key';

  String get profiles => isChinese ? '模型配置' : 'Model profiles';

  String get fullWidthCharacters => isChinese
      ? '地址中有全角标点，请改用半角的 : / .'
      : 'This address contains full-width punctuation. Use : / . instead.';

  String get systemLanguage => isChinese ? '跟随系统语言' : 'Follow system language';

  String get systemFontSize => isChinese ? '使用系统字号' : 'Use system text size';

  String get concurrentSettings => isChinese
      ? '另一实例修改了设置，当前页面的值可能已过期，保存会失败。请重新加载后再试。'
      : 'Another instance changed the settings; this page may show stale values and saves will fail. Reload and try again.';

  String get reload => isChinese ? '重新加载' : 'Reload';

  String pendingCredentials(int count) => isChinese
      ? '有 $count 个凭据修改因服务地址变更被暂缓，等待确认。确认为当前地址后将继续保存，放弃则丢弃这些修改。'
      : '$count credential change(s) are held back because the service address changed. Confirm to save them against the current address, or discard them.';

  String get apply => isChinese ? '确认应用' : 'Apply';

  String get discard => isChinese ? '放弃' : 'Discard';

  String get noLevels => isChinese
      ? '此模型未提供可调的思考档位。'
      : 'No adjustable reasoning levels for this model.';

  String get reasoningTokens => isChinese
      ? '仅为当前模型分配思考 Token。实际预算会为正文输出保留空间。'
      : 'Set reasoning tokens for this model. The request leaves room for the answer.';

  String get customLevel => isChinese ? '其他档位…' : 'Other level…';

  String get documentedLevel =>
      isChinese ? '文档中的档位名称' : 'Documented effort value';

  String get effortFormat => isChinese
      ? '小写英文开头，可含数字、连字符和下划线。'
      : 'Use lowercase letters, digits, hyphens or underscores.';

  String outputLimit(int value) =>
      isChinese ? '单次输出上限 $value tokens' : 'Output limit $value tokens';

  String outputLimitValue(int value) =>
      isChinese ? '单次输出上限：$value tokens' : 'Output limit: $value tokens';

  String get semanticReview =>
      isChinese ? '译文语义复核' : 'Semantic translation review';

  String get semanticReviewHint => isChinese
      ? '检查事实、数字、币种与术语，再请求模型复核。默认仅提出建议；可在下方开启自动修正。额外请求会产生 API 费用。'
      : 'Check facts, numbers, currencies and terms, then request model review. Suggestions only by default; automatic correction can be enabled below. Additional API calls incur costs.';

  String get applyVerified =>
      isChinese ? '自动应用已验证的修正' : 'Automatically apply verified corrections';

  String get applyVerifiedHint => isChinese
      ? '仅应用有原文证据、通过结构检查且经另一独立请求复核确认的修正；保留修改记录，其余留为建议。需要开启语义复核，会增加 API 请求。'
      : 'Apply only source-supported, structurally valid corrections approved by a separate model review. Retain an audit trail and leave other proposals as suggestions. Requires semantic review and additional API calls.';

  String get retryRejected =>
      isChinese ? '重试上次未通过的复核' : 'Retry previously rejected reviews';

  String get retryRejectedHint => isChinese
      ? '默认保留结果和原因，不重复请求。开启后下次翻译会补审，可能增加 API 费用；仅导出已有译文请使用结果页的本地导出。'
      : 'Normally retain rejected results and reasons. Enable to retry on the next run; additional API costs may apply. Use local export to reuse existing text.';

  String get reviewScope => isChinese ? '复核范围' : 'Review scope';

  String get riskScope =>
      isChinese ? '风险段落与少量抽查（推荐）' : 'Risks and spot checks (recommended)';

  String get fullScope =>
      isChinese ? '全部段落（受预算限制）' : 'All paragraphs (within budget)';

  String reviewBudget(int value) => isChinese
      ? '复核预估 token 预算：$value'
      : 'Estimated review token budget: $value';

  String get reviewBudgetHint => isChinese
      ? '按输入字节和最大输出保守预留预算；达到任一上限即停止新增复核，保留原译文。实际账单由服务商计费。'
      : 'Conservatively reserves input bytes and maximum output. Either limit stops new reviews and keeps drafts. Provider billing may differ.';

  String reviewRequests(int value) => isChinese
      ? '语义复核最多 $value 次请求'
      : 'Maximum semantic review requests $value';

  String extraRequests(int value) => isChinese
      ? '语义复核最多额外请求：$value 次'
      : 'Maximum extra review requests: $value';

  String chunkSize(int value) =>
      isChinese ? '分块大小 $value 字符' : 'Chunk size $value characters';

  String concurrency(int value) =>
      isChinese ? '并发数 $value' : 'Concurrency $value';

  String timeout(int value) =>
      isChinese ? '超时 $value 秒' : 'Timeout $value seconds';

  String retryDelay(int value) =>
      isChinese ? '重试间隔 $value 秒' : 'Retry delay $value seconds';

  String get glossaryLibraries => isChinese ? '管理跨书术语库' : 'Glossary libraries';

  String get profile => isChinese ? '翻译方案' : 'Translation profile';

  String get economy => isChinese ? '经济' : 'Economy';

  String get balanced => isChinese ? '均衡' : 'Balanced';

  String get quality => isChinese ? '高质量' : 'High quality';

  String get custom => isChinese ? '自定义' : 'Custom';

  String get economyHint => isChinese
      ? '精简请求，保留残留检查，跳过风格分析和语义复核。'
      : 'Use compact prompts and check for untranslated text. Skip style analysis and semantic review.';

  String get balancedHint => isChinese
      ? '分析书籍风格，复核风险段落并进行少量抽查。'
      : 'Analyze the book’s style, review risky passages and spot-check others.';

  String get qualityHint => isChinese
      ? '分析书籍风格，在预算内复核全部段落。'
      : 'Analyze the book’s style and review all paragraphs within budget.';

  String get customHint => isChinese
      ? '保留当前设置。可在翻译设置和高级参数中逐项调整。'
      : 'Keep your settings. Customize individual options in Translation and Advanced parameters.';

  String get on => isChinese ? '开启' : 'On';

  String get off => isChinese ? '关闭' : 'Off';

  String get allParagraphs => isChinese ? '全部段落' : 'All paragraphs';

  String get risks => isChinese ? '风险段落与抽查' : 'Risks and spot checks';

  String get staleProfile => isChinese
      ? '设置已更新，请重新预览方案。'
      : 'Settings changed. Preview the profile again.';

  String get changes => isChinese ? '将更改以下设置' : 'Changes';

  String get extraCost => isChinese
      ? '风格分析和语义复核会增加 API 请求和费用。复核仅提供建议。'
      : 'Style analysis and semantic review incur extra API costs. Review provides suggestions only.';

  String get preservedSettings =>
      isChinese ? '保留当前速度、模型和预算。' : 'Speed, model and budgets stay unchanged.';

  String get customize => isChinese ? '手动调整' : 'Customize in settings';

  String get applyProfile => isChinese ? '应用方案' : 'Apply profile';
}
