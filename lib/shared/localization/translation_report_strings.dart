class TranslationReportStrings {
  const TranslationReportStrings(this.isChinese);
  final bool isChinese;

  String get partialRetained =>
      isChinese ? '保留待复核译文' : 'partial translation retained; needs review';

  String get sourceRetained => isChinese ? '保留原文' : 'source retained';

  String get repeatedProse => isChinese
      ? '大量正文与原文完全相同，请核对是否漏译。'
      : 'Much of the prose is identical to the source. Check for untranslated passages.';

  String previewFlags(String detail, int count) => isChinese
      ? '$detail 可在预览中查看 $count 个标记段落。'
      : '$detail See $count flagged passages in Preview.';

  String totals(
    Object? requests,
    String Function() breakdown,
    Object? input,
    Object? output,
    Object? elapsed,
    String Function() json,
  ) => isChinese
      ? 'API 全流程统计：$requests 次请求，${breakdown()}；输入 $input / 输出 $output tokens；累计请求耗时 ${elapsed}ms（含风格、记忆、正文、复核、书名及重试）。'
      : 'API totals: ${json()} (style, memory, body, review, title and retries).';

  String reviewTotals(
    Object? requests,
    Object? suggestions,
    Object? unreviewed,
    Object? path,
  ) => isChinese
      ? '语义复核：$requests 次请求，$suggestions 条待确认建议，$unreviewed 个文本块未完成复核。报告：$path.quality.json'
      : 'Semantic review: $requests requests, $suggestions suggestions awaiting approval, $unreviewed unreviewed blocks. Report: $path.quality.json';

  String get reportFailed => isChinese
      ? '译本已保存，但复核报告无法写入；本次复核报告不可用。'
      : 'The EPUB was saved, but the review report could not be written and is unavailable for this run.';

  String draftsReused(int count) => isChinese
      ? '复用已有草稿 $count 块；这些块仅补做复核，不计为新翻译。'
      : 'Reused $count existing drafts for review; excluded from newly translated blocks.';

  String get fingerprintFailed => isChinese
      ? '译本写入后无法核对文件。请在输出目录中检查该文件，本次不会关联复核报告。'
      : 'The exported EPUB could not be verified. Check the file in the output folder. No review report was attached.';

  String get bookLimitReached => isChinese
      ? '已达到整本令牌预算，已保存完成的工作。'
      : 'Paused at the whole-book token budget. Completed work was saved.';

  String insufficientBalance(Object? statusCode, Object? host) => isChinese
      ? 'HTTP $statusCode，$host 账户余额或可用额度不足。已停止重试，请检查账单。已完成内容保留在缓存中。'
      : 'HTTP $statusCode from $host. Insufficient balance or available credit. Retries stopped. Check billing. Completed work remains cached.';

  String rejectedParameters(String host) => isChinese
      ? 'HTTP 422，$host 拒绝了请求参数，请核对模型和接口设置。'
      : 'HTTP 422 from $host. Check the model and request parameters.';
}
