import '../../../shared/localization/app_strings.dart';

extension JobsStrings on AppStrings {
  String get searchJobs => isChinese ? '搜索书名或路径' : 'Search title or path';
  String get clearJobSearch => isChinese ? '清除搜索' : 'Clear search';
  String get allJobStatuses => isChinese ? '全部状态' : 'All statuses';
  String get filterJobStatus => isChinese ? '按状态筛选' : 'Filter by status';
  String get noMatchingJobs => isChinese ? '没有匹配的任务' : 'No matching jobs';
  String get resetJobFilters => isChinese ? '重置筛选' : 'Reset filters';
  String get deleteJobEntry => isChinese ? '删除此记录' : 'Delete history entry';
  String get deleteJobTitle =>
      isChinese ? '删除这条任务记录？' : 'Delete this history entry?';
  String get deleteJobBody => isChinese
      ? '仅删除此条历史记录，原书、译本、报告和缓存均会保留。此操作不可撤销。'
      : 'The source book, translation, report and cache will be kept. Removing this entry cannot be undone.';
  String get deleteJobBlocked => isChinese
      ? '请等待当前任务完成后再删除记录。'
      : 'Wait for the current job to finish before deleting an entry.';
  String get deleteJobFailed => isChinese
      ? '无法删除此记录。历史记录可能已更改或正被占用，请重新加载后再试。'
      : 'Could not delete this entry. History may have changed or be in use. Reload and try again.';
}
