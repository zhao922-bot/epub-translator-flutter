class ReviewActionStrings {
  const ReviewActionStrings(this.isChinese);
  final bool isChinese;

  String get saveNext => isChinese ? '保存并核对下一段' : 'Save & next pending';

  String get resumeTranslation => isChinese ? '继续翻译' : 'Resume translation';

  String get pauseTranslation => isChinese ? '暂停翻译' : 'Pause translation';

  String get pausing => isChinese
      ? '已暂停新请求。已发出的请求会正常结算，请保持应用运行。'
      : 'New requests paused. Pending requests can finish. Keep the app open.';

  String get inspectAgain => isChinese ? '重新本地检查' : 'Re-inspect locally';

  String get inspectReset => isChinese
      ? '重新检查会重置选章和已编辑的风格档案。已有译本和缓存会保留。'
      : 'Inspecting again resets your chapter selection and edited style. Existing EPUBs and cache are kept.';

  String get selectionRestored => isChinese
      ? '已恢复这本书的上次选章。'
      : 'Restored your last chapter selection for this book.';

  String get selectionStale => isChinese
      ? '书籍或目录有变化，未沿用旧的选章和风格。请重新确认。'
      : 'The book or its chapters changed. Review the new selection and style before continuing.';

  String get selectionSaveFailed => isChinese
      ? '本次选章已生效，但未能保存到本机。'
      : 'Selection applied, but it could not be saved locally.';

  String get styleUsesApi => isChinese
      ? '自动生成风格会调用 API，可能产生费用。也可手动填写。'
      : 'Generating a style profile uses the API and may incur charges. You can also fill it in manually.';

  String get noPending =>
      isChinese ? '当前范围内没有待核对段落。' : 'No pending paragraphs in this selection.';

  String get allParagraphs => isChinese ? '全部段落' : 'All paragraphs';

  String get allChapters => isChinese ? '全部章节' : 'All chapters';

  String get exportLocally => isChinese
      ? '返回复核页后，点击本地导出生成新的译本。'
      : 'Export locally on the review page to create a new edition.';

  String get exportUnrecorded => isChinese
      ? 'EPUB 已导出，但未能存入译本列表。请保留下方路径。'
      : 'EPUB exported. Could not add it to Editions. Keep the path below.';

  String get chooseChapter => isChinese ? '选择复核章节' : 'Choose a chapter';

  String paragraphCount(int count) =>
      isChinese ? '$count 段' : '$count paragraphs';

  String get cancel => isChinese ? '取消' : 'Cancel';

  String get stopTaskBeforeReview => isChinese
      ? '请等待当前任务结束，确认原任务、章节范围和目标语言仍然可用。'
      : 'Finish any active task and check the original job, chapters and target language.';

  String get retryReview => isChinese ? '补做复核' : 'Retry review';

  String retryReviewHint(
    Object? count,
    Object? model,
    Object? requests,
    Object? tokens,
  ) => isChinese
      ? '尚有 $count 段未完成复核。将按原章节范围和当前模型 $model 重新运行，仅本次开启补审。复核上限为 $requests 次请求、$tokens Token。未命中缓存的内容可能重新翻译，另计 API 费用。请先导出需要保留的人工修改。'
      : '$count blocks were not reviewed. Rerun the original chapters with $model, retrying reviews for this run only. Review limits are $requests requests and $tokens tokens. Cache misses may require additional paid translation. Export any manual edits you want to keep first.';

  String get retryNow => isChinese ? '确认补审' : 'Retry now';

  String get exportReplaced => isChinese
      ? '上次导出的文件已被覆盖或修改。'
      : 'The last export was replaced or modified.';

  String get paidReview =>
      isChinese ? '补做复核（使用 API）' : 'Retry review (uses API)';
}
