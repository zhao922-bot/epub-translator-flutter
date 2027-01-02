class BatchActionStrings {
  const BatchActionStrings(this.isChinese);
  final bool isChinese;

  String get unlimited => isChinese ? '不限' : 'Unlimited';

  String get automatic => isChinese ? '自动选择' : 'Automatic';

  String get endpointChanged => isChinese
      ? '模型或 API 地址已变更，将使用当前设置。'
      : 'Model or API endpoint changed. Current settings will apply.';

  String get setupApi =>
      isChinese ? '启动前请补全 API 设置。' : 'Complete API setup before starting.';

  String get outputChanged => isChinese ? '输出目录已变更。' : 'Output folder changed.';

  String currentOutput(String folder) =>
      isChinese ? '当前输出目录 · $folder' : 'Current output · $folder';

  String get folderUnavailable => isChinese
      ? '找不到该目录，请在启动前重新选择。'
      : 'Folder unavailable. Choose another before starting.';

  String get bookLimitChanged =>
      isChinese ? '单书预算已变更。' : 'Per-book limit changed.';

  String limits(String book, String queue) => isChinese
      ? '单书上限 $book · 队列上限 $queue'
      : 'Per book $book · Queue limit $queue';

  String lastUsage(int spent) => isChinese
      ? '上次记录约 $spent Token，可能未计入中断前的请求。'
      : 'Last recorded usage: ~$spent tokens. Recent requests may be missing.';

  String get exhausted => isChinese ? '队列预算已用完。' : 'Queue budget exhausted.';

  String get draftOmissions => isChinese
      ? '恢复后，草稿只保留加入的书籍。'
      : 'Only added books will remain in the draft.';

  String get draftChanged => isChinese
      ? '队列或设置已变更，请重新检查。'
      : 'Queue or settings changed. Review the draft again.';

  String get draftReadFailed => isChinese
      ? '无法读写队列草稿，请检查本机存储。'
      : 'Could not read or update the draft. Check local storage.';

  String get reviewDraft => isChinese ? '检查上次的队列草稿' : 'Review saved queue';

  String get restoreDraft => isChinese
      ? '已保留上次草稿，当前队列为空时可恢复。'
      : 'A draft is saved. Restore it when the current queue is empty.';

  String get removeDraft => isChinese ? '移除本机草稿' : 'Remove saved draft';

  String get keepQueue =>
      isChinese ? '在本机保留未完成队列' : 'Keep pending queue on this device';

  String get keepQueueHint => isChinese
      ? '保存路径、预算和模型标识。恢复需确认，不会自动开译。'
      : 'Saves paths, limits and a model identifier. Review the draft before starting.';

  String importSummary(int total, int ready, int duplicate, int unavailable) =>
      isChinese
      ? '共 $total 项 · 可加入 $ready · 重复 $duplicate · 不可用 $unavailable'
      : '$total ${total == 1 ? 'file' : 'files'} · $ready ready · $duplicate ${duplicate == 1 ? 'duplicate' : 'duplicates'} · $unavailable unavailable';

  String get addToQueue => isChinese ? '加入批量队列' : 'Add to batch queue';

  String get reviewDraftAction => isChinese ? '检查队列草稿' : 'Review saved queue';

  String get importHint => isChinese
      ? '只加入可用的 EPUB，不会自动翻译。'
      : 'Only available EPUBs will be added. Translation will not start.';

  String get ready => isChinese ? '可加入' : 'Ready to add';

  String get duplicate => isChinese ? '重复文件' : 'Duplicate';

  String get invalidEpub => isChinese ? '不是 EPUB 文件' : 'Not an EPUB';

  String get unavailable => isChinese ? '文件不可用' : 'File unavailable';

  String addBooks(int ready) =>
      isChinese ? '加入 $ready 本' : 'Add $ready to queue';
}
