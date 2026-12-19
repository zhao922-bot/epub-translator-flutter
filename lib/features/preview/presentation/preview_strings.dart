import '../../../shared/localization/app_strings.dart';

extension PreviewStrings on AppStrings {
  String get previousChapter => isChinese ? '上一章' : 'Previous chapter';
  String get nextChapter => isChinese ? '下一章' : 'Next chapter';
  String get previousPassage => isChinese ? '上一段' : 'Previous passage';
  String get nextPassage => isChinese ? '下一段' : 'Next passage';
  String passagePosition(int current, int total) =>
      isChinese ? '段落 $current / $total' : 'Passage $current of $total';
  String get readingSettings => isChinese ? '阅读设置' : 'Reading settings';
  String get readingFontSize => isChinese ? '字号' : 'Font size';
  String get readingLineHeight => isChinese ? '行距' : 'Line spacing';
  String get readChapter => isChinese ? '阅读本章' : 'Read chapter';
  String get searchChapters => isChinese ? '搜索章节' : 'Search chapters';
  String get searchExcerpt => isChinese ? '搜索摘录' : 'Search excerpt';
  String get searchBlockPage => isChinese ? '搜索此页文本' : 'Search this page';
  String get clearPreviewSearch => isChinese ? '清除搜索' : 'Clear search';
  String get warningsOnly => isChinese ? '仅显示有警告的章节' : 'Warnings only';
  String get previousWarning => isChinese ? '上一个警告' : 'Previous warning';
  String get nextWarning => isChinese ? '下一个警告' : 'Next warning';
  String get openWarningBlock => isChinese ? '查看警告文本块' : 'View flagged block';
  String warningPosition(int? current, int total, {required bool blocks}) {
    final label = blocks
        ? (isChinese ? '警告文本块' : 'Flagged block')
        : (isChinese ? '警告章节' : 'Flagged chapter');
    if (current == null) {
      return isChinese ? '共 $total 处警告' : 'Warnings: $total';
    }
    return isChinese ? '$label $current / $total' : '$label $current of $total';
  }

  String get noMatchingChapters =>
      isChinese ? '没有匹配的章节。' : 'No matching chapters.';
  String get noMatchingText => isChinese ? '没有匹配的文本。' : 'No matching text.';
  String get browseChapterBlocks => isChinese ? '浏览文本块' : 'Browse blocks';
  String get previousChapterBlock => isChinese ? '上一块' : 'Previous block';
  String get nextChapterBlock => isChinese ? '下一块' : 'Next block';
  String get previousBlockPage => isChinese ? '上一页' : 'Previous page';
  String get nextBlockPage => isChinese ? '下一页' : 'Next page';
  String get previewSourceUnavailable =>
      isChinese ? '此文本块的原文不可用。' : 'Source text is unavailable for this block.';
  String get previewBlockLoadFailed =>
      isChinese ? '无法读取此文本块。' : 'Could not read this block.';

  String chapterBlockPosition(int current, int total) =>
      isChinese ? '文本块 $current / $total' : 'Block $current of $total';

  String chapterBlockPage(int current) =>
      isChinese ? '第 $current 页' : 'Page $current';

  String degradedChapterBlocks(int count) => isChinese
      ? '$count 块降级保留'
      : count == 1
      ? '1 degraded block'
      : '$count degraded blocks';

  String reviewChapterBlocks(int count) => isChinese
      ? '$count 块待复核'
      : count == 1
      ? '1 block needs review'
      : '$count blocks need review';
}
