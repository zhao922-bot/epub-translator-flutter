class ModelSetupStrings {
  const ModelSetupStrings(this.isChinese);
  final bool isChinese;

  String get apiAndModel => isChinese ? '接口与模型' : 'API and model';

  String get appearance => isChinese ? '语言与外观' : 'Language and appearance';

  String get translationOptions => isChinese ? '翻译选项' : 'Translation options';

  String get chooseModel => isChinese ? '选择模型' : 'Choose a model';

  String modelResults(int count) => isChinese
      ? '共 $count 个模型，部分可能不支持对话。'
      : '$count results. Some models may not support chat.';

  String get noModels => isChinese ? '没有匹配的模型' : 'No matching models';

  String get searchModels => isChinese ? '搜索模型 ID' : 'Search model IDs';

  String get staleSelection => isChinese
      ? '设置或任务状态已变化，请关闭后重新获取。'
      : 'Settings or task status changed. Close this list and fetch again.';

  String get pickerStillRunning => isChinese
      ? '也可以关闭此窗口，手动填写模型 ID。'
      : 'You can close this window and enter a model ID manually.';

  String get prices => isChinese ? '模型单价' : 'Model prices';

  String get pricesSaveFailed => isChinese
      ? '模型单价保存失败，请重试。'
      : 'Could not save model prices. Please retry.';

  List<String> get pricesLabels => isChinese
      ? ['输入', '输出', '缓存命中输入（可选）']
      : ['Input', 'Output', 'Cached input (optional)'];

  String get pricesHint => isChinese
      ? '填写每百万 Token 的价格。缓存单价留空时按输入价估算。仅供参考，以服务商账单为准。'
      : 'Prices per million tokens. Blank cached input uses the input rate. Estimates may differ from provider bills.';

  String get pricesInvalid =>
      isChinese ? '请输入 0 到 10 亿之间的有效价格' : 'Enter a price from 0 to 1 billion';

  String get clearPrices => isChinese ? '清除单价' : 'Clear prices';

  String get cancel => isChinese ? '取消' : 'Cancel';

  String get save => isChinese ? '保存' : 'Save';
}
