import '../../../../shared/localization/app_strings.dart';
import '../../../translation/application/edition_service.dart';

extension EditionsStrings on AppStrings {
  String get clearMissingEditions =>
      isChinese ? '清理失效记录' : 'Clear missing editions';
  String get removeEdition => isChinese ? '移除失效记录' : 'Remove missing entry';
  String get missingEditionsHelp => isChinese
      ? '仅隐藏确认丢失的译本，不删除书籍、复核报告或任务。文件恢复后记录会重新出现。'
      : 'Hide missing editions only. Books, reports and jobs are kept. Restored files reappear.';
  String get revealEdition => isChinese ? '在资源管理器中显示' : 'Show in Explorer';
  String get reviewEdition => isChinese ? '查看复核报告' : 'View review report';
  String removedEditions(int n) =>
      isChinese ? '已移除 $n 条失效记录' : 'Removed $n missing entries';
  String get editionsTitle => isChinese ? '译本' : 'Editions';
  String get editionsRefreshTooltip => isChinese ? '刷新' : 'Refresh';
  String get editionsLoadFailed => isChinese
      ? '无法读取译本。请刷新重试。'
      : 'Could not load editions. Refresh to retry.';
  String get editionsEmpty => isChinese
      ? '翻译完成或本地导出后，译本会显示在这里。'
      : 'Completed translations and local exports will appear here.';
  String get editionsSearchHint =>
      isChinese ? '搜索原书或译本路径' : 'Search source or edition paths';
  String get editionsClearSearchTooltip => isChinese ? '清除搜索' : 'Clear search';
  String get editionsNoMatches =>
      isChinese ? '没有匹配的译本' : 'No matching editions';
  String get editionLegacyLabel =>
      isChinese ? '历史任务 · 版式未知' : 'Job history · Unknown format';
  String get editionInitialTranslation =>
      isChinese ? '初译版' : 'Initial translation';
  String get editionManuallyEdited => isChinese ? '人工修改版' : 'Manually edited';
  String get editionReviewExport => isChinese ? '复核版' : 'Review export';
  String get editionLocalExport => isChinese ? '本地导出' : 'Local export';
  String editionAcceptedCount(int count) =>
      isChinese ? '采纳 $count 条建议' : '$count suggestions accepted';
  String editionEditedCount(int count) =>
      isChinese ? '人工修改 $count 段' : '$count edited';
  String editionReviewedCount(int count) =>
      isChinese ? '人工核对 $count 段' : '$count manually checked';
  String get editionCheckingFile => isChinese ? '正在核对文件…' : 'Checking file…';

  String? editionStatusWarning(EditionStatus? status) => switch (status) {
    EditionStatus.missing => isChinese ? '文件已移动或丢失' : 'File moved or missing',
    EditionStatus.changed =>
      isChinese ? '文件已被覆盖或修改' : 'File replaced or modified',
    EditionStatus.unavailable => isChinese ? '文件不可用' : 'File unavailable',
    EditionStatus.unverified =>
      isChinese
          ? '无法核实当前文件是否为当时的译本。'
          : 'The current file may differ from the original export.',
    _ => null,
  };
}
