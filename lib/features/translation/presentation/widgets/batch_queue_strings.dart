import '../../../../shared/localization/app_strings.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../domain/models/translation_job.dart';

extension BatchQueueStrings on AppStrings {
  String get batchRetryOnly => isChinese ? '只重试这本书' : 'Retry this book only';
  String get batchRetryWarning => isChinese
      ? '将按当前设置重试这本书，可能产生 API 费用。其余书籍不会启动。'
      : 'Retry this book with the current settings? API charges may apply. Other books will stay queued.';
  String get batchOpenResult => isChinese ? '打开或分享译本' : 'Open or share edition';
  String get batchTitle => isChinese ? '批量翻译' : 'Batch translation';
  String get batchLimitUnlimited => isChinese ? '不限' : 'Unlimited';
  String get batchAddEpubs => isChinese ? '添加 EPUB' : 'Add EPUBs';
  String get batchAddCurrentBook => isChinese ? '加入当前书籍' : 'Add current book';
  String batchTokenLimitLabel(String limit) =>
      isChinese ? '队列 Token 上限 · $limit' : 'Queue token limit · $limit';
  String get batchClearQueue => isChinese ? '清空队列' : 'Clear queue';
  String get batchQueueHelp => isChinese
      ? '所有书籍共用当前输出目录。启动队列会按当前设置调用 API，可能产生费用。'
      : 'Books share the current output folder. Starting the queue may incur API charges with your current settings.';
  String batchApproxTokensUsed(int spent) =>
      isChinese ? '已计入约 $spent Token' : 'Approx. $spent tokens used';
  String batchQueueFinishedBanner(String summary) =>
      isChinese ? '队列已完成 · $summary' : 'Queue finished · $summary';
  String get batchResumeQueue => isChinese ? '继续队列' : 'Resume queue';
  String get batchPauseAll => isChinese ? '全部暂停' : 'Pause all';
  String get batchStopQueue => isChinese ? '停止队列' : 'Stop queue';
  String get batchReviewBookStyle => isChinese ? '查看书籍风格' : 'Review book style';
  String get batchStartQueue => isChinese ? '开始队列' : 'Start queue';
  String get batchQueueProgressLabel => isChinese ? '队列进度' : 'Queue progress';
  String batchManageBook(String name) =>
      isChinese ? '管理 $name' : 'Manage $name';
  String get batchMoveUp => isChinese ? '上移' : 'Move up';
  String get batchMoveDown => isChinese ? '下移' : 'Move down';
  String get batchRemoveFromQueue => isChinese ? '移出队列' : 'Remove from queue';
  String get batchTokenLimitDialogTitle =>
      isChinese ? '队列 Token 上限' : 'Queue token limit';
  String get batchTokenLimitHelper =>
      isChinese ? '输入 0 表示不限制队列总用量' : 'Enter 0 for an unlimited queue';
  String get batchTokenLimitValidationError =>
      isChinese ? '请输入非负整数。' : 'Enter a whole number of 0 or more.';
  String get batchSave => isChinese ? '保存' : 'Save';

  String batchSummary({
    required int complete,
    required int total,
    required int warnings,
    required int skipped,
  }) => [
    isChinese ? '已翻译 $complete/$total 本' : '$complete/$total translated',
    if (warnings > 0)
      isChinese ? '其中 $warnings 本有警告' : '$warnings with warnings',
    if (skipped > 0) isChinese ? '已跳过 $skipped 本' : '$skipped skipped',
  ].join(' · ');

  String batchStageLabel(BatchStage stage) => switch (stage) {
    BatchStage.waiting => isChinese ? '等待中' : 'Waiting',
    BatchStage.inspecting => stepInspecting,
    BatchStage.style => isChinese ? '待确认书籍风格' : 'Style review',
    BatchStage.translating => stepTranslating,
    BatchStage.done => jobStatusLabel(TranslationJobStatus.completed),
    BatchStage.warnings => jobStatusLabel(
      TranslationJobStatus.completedWithWarnings,
    ),
    BatchStage.failed => jobStatusLabel(TranslationJobStatus.failed),
    BatchStage.stopped => isChinese ? '已停止' : 'Stopped',
    BatchStage.bookBudget => isChinese ? '单本预算不足' : 'Book budget reached',
    BatchStage.queueBudget => isChinese ? '队列预算不足' : 'Queue budget reached',
    BatchStage.skipped => isChinese ? '已跳过' : 'Skipped',
  };

  String? batchNoticeMessage(
    BatchNotice notice, {
    required bool review,
  }) => switch (notice) {
    BatchNotice.none => null,
    BatchNotice.collision =>
      isChinese
          ? '输出路径冲突。请移除冲突的书籍或更改输出设置。'
          : 'Output paths conflict. Remove conflicting books or change the output settings.',
    BatchNotice.settingsChanged =>
      isChinese
          ? '设置已更改。请检查翻译设置后继续。'
          : 'Settings changed. Check your translation settings before continuing.',
    BatchNotice.missingApi =>
      isChinese
          ? '请在设置中配置翻译 API 后继续。'
          : 'Set up the translation API in Settings to continue.',
    BatchNotice.pickFailed =>
      isChinese ? '无法选择文件，请重试。' : 'Could not select files. Try again.',
    BatchNotice.invalidPath =>
      isChinese
          ? '请检查本地 EPUB 文件路径和输出目录。'
          : 'Check the local EPUB paths and output folder.',
    BatchNotice.finished => isChinese ? '队列已完成。' : 'Queue finished.',
    BatchNotice.paused =>
      isChinese
          ? '队列已暂停。已提交的请求仍可能产生费用。'
          : 'Queue paused. Pending requests may still incur charges.',
    BatchNotice.cancelled =>
      isChinese
          ? '队列已停止。可继续或跳过当前书籍。'
          : 'Queue stopped. Resume or skip this book.',
    BatchNotice.failed =>
      isChinese
          ? '处理失败。请检查当前书籍后重试，或跳过此书。'
          : 'Check the current book and retry, or skip it.',
    BatchNotice.bookBudget =>
      isChinese
          ? '请在设置中调整单本 Token 预算后继续，或跳过此书。'
          : 'Adjust the whole-book token budget in Settings and resume, or skip this book.',
    BatchNotice.queueBudget =>
      isChinese
          ? '请调整队列 Token 上限后继续，或跳过此书。'
          : 'Adjust the queue token limit and resume, or skip this book.',
    BatchNotice.style =>
      review
          ? (isChinese
                ? '请先在下方确认书籍风格，再返回这里继续队列。'
                : 'Confirm the book style below, then return here to resume the queue.')
          : null,
  };
}
