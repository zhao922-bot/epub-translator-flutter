class TranslationProgressStrings {
  const TranslationProgressStrings(this.isChinese);
  final bool isChinese;

  String get taskInterrupted => isChinese ? '上次任务已中断' : 'Last task interrupted';

  String get translationStopped =>
      isChinese ? '上次翻译已停止' : 'Last translation stopped';

  String lastRecord(Object? recorded, Object? total) => isChinese
      ? '上次记录 $recorded / $total 块，尚未核实。'
      : 'Last record: $recorded / $total blocks, not yet verified.';

  String get cacheHint => isChinese
      ? '仅检查原书和本地缓存，确认后才继续翻译。'
      : 'Check the book and cache locally. Translation waits for your confirmation.';

  String get checkCache => isChinese ? '检查本地缓存' : 'Check local cache';

  String get missingUsage => isChinese
      ? '服务商未提供可计价的输入和输出用量。'
      : 'Provider input and output usage unavailable.';

  String get reportedCost =>
      isChinese ? '已报告用量按当前单价估算' : 'Reported usage at current rates';

  String get partialUsage => isChinese ? '部分用量未知' : 'some usage unknown';

  String get change => isChinese ? '换书' : 'Change';

  String get downloadsHint => isChinese
      ? '先保存在应用内，完成后可另存到下载'
      : 'Saved in the app. Copy to Downloads after export.';

  String get checkBeforeResume => isChinese
      ? '可先检查本地缓存，再继续翻译。'
      : 'Check local cache before continuing to see what can be reused.';

  String get insufficientBudget => isChinese
      ? '队列剩余额度不足，请在批量翻译中调整队列上限。'
      : 'Insufficient queue budget. Adjust the limit under Batch translation.';

  String estimate(String range, bool compact) => isChinese
      ? '预估 $range（未扣除缓存命中）'
      : compact
      ? 'Est. $range before cache savings'
      : 'Rough cost at current rates $range before cache savings';

  String get setPrices =>
      isChinese ? '设置模型单价以估算费用' : 'Set model prices to estimate cost';

  String get checkingCache => isChinese ? '正在检查缓存…' : 'Checking cache…';

  String get checkCacheAction => isChinese ? '预检查缓存（仅本地）' : 'Check local cache';

  String get cacheError => isChinese
      ? '无法核实缓存。请确认原书可读，重新检查书籍后再试。'
      : 'Cache check failed. Make sure the original is readable and inspect it again.';

  String estimatedReuse(int hits, int total, int remaining) => isChinese
      ? '预计可复用 $hits / $total 块，剩余 $remaining 块。实际复用以运行时校验为准，复核等步骤仍可能使用 API。'
      : 'Estimated reuse $hits / $total blocks, $remaining remaining. Rechecked at run time. Review and other steps may still use the API.';

  String netCost(String range) => isChinese
      ? '扣除缓存后预估 $range（按剩余块数折算，保留风格与复核余量）'
      : 'After local reuse: $range based on remaining blocks, including allowance for style and review.';

  String get cacheStale => isChinese
      ? '模型、风格、原文或选章变化都可能减少可复用块数。'
      : 'Model, style, source or chapter changes can reduce reuse.';

  String get completedChapters => isChinese ? '已完成章节' : 'Chapters done';

  String get elapsed => isChinese ? '已用时' : 'Elapsed';

  String get blocksPerMinute => isChinese ? '块/分钟' : 'blocks/min';

  String requestsWithoutUsage(int count) => isChinese
      ? '本次 API：$count 次 · 未报告用量'
      : 'API requests: $count · Usage unavailable';

  String get reportedEstimate =>
      isChinese ? '本次已报告用量估算费用' : 'Est. cost for reported usage this run';

  String progressStalled(String duration) => isChinese
      ? '已 $duration未收到进度更新，仍在等待…'
      : 'Waiting for progress · No update for $duration';

  String get firstProgress =>
      isChinese ? '正在等待首批译文…' : 'Waiting for the first translations…';

  String get analyzingStyle =>
      isChinese ? '正在分析书籍风格（API）' : 'Analyzing book style via API…';

  String get reviewExport =>
      isChinese ? '译本已导出 · 待复核' : 'Exported · Review needed';

  String get reviewStyle => isChinese ? '待确认书籍风格' : 'Book style needs review';

  String get configureApi =>
      isChinese ? '请设置翻译 API' : 'Set up the translation API';

  String get readyToResume =>
      isChinese ? '可继续翻译' : 'Ready to resume translation';
}
