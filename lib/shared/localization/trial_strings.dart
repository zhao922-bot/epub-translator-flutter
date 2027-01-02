class TrialStrings {
  const TrialStrings(this.isChinese);
  final bool isChinese;

  String get trial => isChinese ? '试译' : 'Trial translation';

  String get chooseRange => isChinese ? '自选试译范围' : 'Choose trial range';

  String get trialPrivacy => isChinese
      ? '试译会将片段发送给 API 服务商，可能产生费用，计入本书预算。不会导出 EPUB。'
      : 'Trial excerpts go to your API provider. Charges may apply and count toward the book budget. No EPUB is exported.';

  String firstBlocks(int count) => isChinese
      ? '试译前 $count 块'
      : 'Try first $count ${count == 1 ? 'block' : 'blocks'}';

  String get chapter => isChinese ? '章节' : 'Chapter';

  String get firstBlock => isChinese ? '起始块' : 'First block';

  String get lastBlock => isChinese ? '结束块' : 'Last block';

  String wholeChapter(int length) =>
      isChinese ? '整章（$length 块）' : 'Whole chapter ($length)';

  String invalidRange(int length) => isChinese
      ? '请输入 1–$length 之间的有效范围。'
      : 'Enter an ordered range from 1 to $length.';

  String runTrial(int count) =>
      isChinese ? '试译 $count 块' : 'Run trial ($count)';

  String get usageError => isChinese
      ? '无法读取或记录本书用量，请稍后重试。'
      : 'Cannot access book usage. Please try again later.';

  String get cancelled => isChinese ? '试译已取消。' : 'Trial cancelled.';

  String get cancelling => isChinese ? '正在取消…' : 'Cancelling…';

  String trialUsage(int cached, int tokens) => isChinese
      ? '命中缓存 $cached 块 · 本次约 $tokens Token'
      : '$cached cached · ~$tokens tokens this trial';

  String get trialWarnings => isChinese
      ? '部分译文未能缓存，继续翻译可能再次计费。'
      : 'Some translations could not be cached and may be billed again.';

  String get continueSelected =>
      isChinese ? '继续翻译已选章节' : 'Continue with selected chapters';

  String get validationFailed => isChinese
      ? '译文未通过检查，可能保留了原文。'
      : 'Translation failed validation. Source text may remain.';

  String get incompleteReview =>
      isChinese ? '语义复核未完成。' : 'Semantic review incomplete.';
}
