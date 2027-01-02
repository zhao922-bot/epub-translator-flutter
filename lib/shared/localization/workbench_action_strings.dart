class WorkbenchActionStrings {
  const WorkbenchActionStrings(this.isChinese);
  final bool isChinese;

  String get inspectLocal => isChinese ? '仅本地检查' : 'Inspect locally only';

  String get inspectionPrivacy => isChinese
      ? '本地检查不调用 API。分析风格会发送书摘，可能产生费用。'
      : 'Local inspection stays on this device. Style analysis sends excerpts to your API provider and may incur charges.';

  String get analyzeStyle =>
      isChinese ? '检查并分析风格（API）' : 'Inspect and analyze style (API)';

  String get chooseChapters => isChinese ? '选择章节' : 'Choose chapters';

  String get generalStyle => isChinese ? '使用通用风格' : 'Use general style';

  String get generalStyleHint => isChinese
      ? '通用风格不用填写档案，也不会调用 API。'
      : 'General style needs no form or API call.';

  String get reviewStyle => isChinese ? '查看并确认风格' : 'Review book style';

  String get inspectFirst => isChinese
      ? '可在本机检查、选章和编辑风格。翻译前请设置 API 地址、密钥和模型。'
      : 'Inspect, select chapters and edit the style locally. Set the API URL, key and model before translating.';

  String get setupApi => isChinese ? '配置 API' : 'Set up API';

  String feeHint(bool enlarged) => isChinese
      ? '试译和翻译会发送内容，可能计费，计入本书预算。'
      : enlarged
      ? 'Both actions send text and may incur API fees.'
      : 'Trial and translation send text to your provider and may count toward charges and your book budget.';

  String get resumeQueue => isChinese ? '继续队列' : 'Resume queue';

  String get continueTranslation => isChinese ? '继续翻译' : 'Continue translation';

  String get translateAgain => isChinese ? '再次翻译' : 'Translate again';

  String get reviewRetry => isChinese
      ? '已选仅本次补审。确认风格后开始翻译将补做未完成的复核，可能产生 API 费用。更改设置或章节选择会取消补审。'
      : 'One-time review retry selected. After confirming the style, starting translation will retry incomplete reviews and may incur API charges. Changing settings or chapters cancels this retry.';

  String confirmChapters(int count) => isChinese
      ? '确认 $count 章并返回'
      : 'Confirm $count ${count == 1 ? 'chapter' : 'chapters'}';

  String compactSummary(int count, int total, int blocks) => isChinese
      ? '$count/$total 章 · $blocks 块'
      : '$count/$total ch · $blocks ${blocks == 1 ? 'block' : 'blocks'}';
}
