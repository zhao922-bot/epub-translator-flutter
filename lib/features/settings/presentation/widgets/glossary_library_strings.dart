import '../../../../shared/localization/app_strings.dart';
import '../../application/glossary_library_service.dart';

extension GlossaryLibraryStrings on AppStrings {
  String get glossaryPick => isChinese ? '导入文件' : 'Import file';
  String get glossaryWrite => isChinese ? '导出文件' : 'Export file';
  String get glossaryFormats => isChinese
      ? '支持 UTF-8 编码的 TXT、TSV 和 JSON，最多 1 MiB。'
      : 'UTF-8 TXT, TSV or JSON up to 1 MiB.';
  String get glossaryBadFile => isChinese
      ? '文件格式或大小不符。含制表符的内容请导出为 JSON 或 TXT。'
      : 'Check the format and size. For embedded tabs, export JSON or TXT.';
  String glossarySavedAt(String name) =>
      isChinese ? '已导出到 $name' : 'Exported to $name';
  String get importLibraryTitle =>
      isChinese ? '确认导入术语库' : 'Review imported library';

  String glossaryLibraryErrorMessage(Object error) => switch (error) {
    GlossaryLibraryError.invalid =>
      isChinese
          ? '请检查术语库名称（1–64 字符）和内容（非空，不超过 100000 字符），或已达到 100 个上限。'
          : 'Check the library name (1–64 chars) and content (non-empty, max 100,000 chars), or the 100-library limit.',
    GlossaryLibraryError.duplicate =>
      isChinese
          ? '该术语库名称已存在，请换一个名称或编辑已有术语库。'
          : 'A library with that name already exists. Choose another name or edit it.',
    GlossaryLibraryError.notFound =>
      isChinese
          ? '未找到该术语库，可能已被删除。'
          : 'Library not found. It may have been deleted.',
    _ =>
      isChinese
          ? '无法读写术语库文件，请检查本机存储后重试。'
          : 'Could not read or write the glossary library file. Check local storage and try again.',
  };

  String get glossaryLibraryEditTitle => isChinese ? '编辑术语库' : 'Edit library';
  String get glossaryLibrarySaveCurrentTitle =>
      isChinese ? '保存当前术语为库' : 'Save current glossary';
  String get glossaryLibraryNewTitle =>
      isChinese ? '新建术语库' : 'New glossary library';
  String get glossaryLibraryNameLabel => isChinese ? '术语库名称' : 'Library name';
  String get glossaryLibraryInvalidName =>
      isChinese ? '请输入有效名称' : 'Enter a valid name';
  String get glossaryLibraryTermsAndRulesLabel =>
      isChinese ? '术语与规则' : 'Terms and rules';
  String get glossaryLibraryInvalidContent => isChinese
      ? '术语内容不能为空且不能超过 100000 字符'
      : 'Content must be non-empty and under 100,000 characters';
  String get glossaryLibraryCancel => isChinese ? '取消' : 'Cancel';
  String get glossaryLibrarySave => isChinese ? '保存' : 'Save';
  String glossaryLibraryDeleteTitle(String name) =>
      isChinese ? '删除“$name”？' : 'Delete “$name”?';
  String get glossaryLibraryDeleteBody => isChinese
      ? '仅删除此术语库副本，当前设置中的锁定术语不变。'
      : 'Deletes only this saved library. Your active locked glossary stays unchanged.';
  String get glossaryLibraryDelete => isChinese ? '删除' : 'Delete';
  String glossaryLibraryApplyTitle(String name) =>
      isChinese ? '应用“$name”？' : 'Apply “$name”?';
  String glossaryLibraryMergeSummary({
    required int added,
    required int unchanged,
    required int conflicts,
    required int addedNotes,
  }) => isChinese
      ? '新增 $added 条术语，未变 $unchanged 条，冲突 $conflicts 条，新增说明 $addedNotes 条。'
      : '$added new, $unchanged unchanged, $conflicts conflicting, $addedNotes new notes.';
  String get glossaryLibraryConflictsHeader =>
      isChinese ? '冲突预览：' : 'Conflicts:';
  String glossaryLibraryMoreConflicts(int count) =>
      isChinese ? '……另有 $count 条冲突' : '…and $count more conflicts';
  String get glossaryLibraryApplyModeLabel => isChinese ? '应用方式' : 'Apply mode';
  String get glossaryLibraryMergeKeepCurrent =>
      isChinese ? '合并（冲突时保留当前）' : 'Merge (keep current)';
  String get glossaryLibraryMergePreferIncoming =>
      isChinese ? '合并（冲突时使用术语库）' : 'Merge (prefer library)';
  String get glossaryLibraryReplaceAll =>
      isChinese ? '完全替换为术语库' : 'Replace current glossary';
  String get glossaryLibraryApplyConfirm => isChinese ? '确认应用' : 'Apply';
  String get glossaryLibraryChangedDuringApply => isChinese
      ? '当前锁定术语已发生变化，请重新确认后再应用。'
      : 'The active locked glossary changed. Review and confirm again.';
  String get glossaryLibrarySaveActiveFailed => isChinese
      ? '无法保存锁定术语，请重试。'
      : 'Could not save the locked glossary. Please try again.';
  String get glossaryLibrariesTitle =>
      isChinese ? '跨书术语库' : 'Glossary libraries';
  String get glossaryLibrariesHelp => isChinese
      ? '保存常用译名与规则，按需合并或替换到当前锁定术语。'
      : 'Save reusable terms and rules, then merge or replace your active locked glossary.';
  String get glossaryLibrarySaveCurrentButton =>
      isChinese ? '保存当前术语为库' : 'Save current';
  String get glossaryLibraryNewButton => isChinese ? '新建术语库' : 'New library';
  String get glossaryLibrarySearchLabel =>
      isChinese ? '搜索名称或术语' : 'Search name or terms';
  String get glossaryLibrariesEmpty =>
      isChinese ? '暂无已保存的术语库。' : 'No saved glossary libraries yet.';
  String get glossaryLibrariesNoMatches =>
      isChinese ? '没有匹配的术语库。' : 'No matching glossary libraries.';
  String glossaryLibraryCounts(int entries, int notes) =>
      isChinese ? '$entries 条术语 · $notes 条说明' : '$entries terms · $notes notes';
  String get glossaryLibraryApplyAction => isChinese ? '应用' : 'Apply';
  String get glossaryLibraryEditAction => isChinese ? '编辑' : 'Edit';
  String get glossaryLibraryDeleteTooltip =>
      isChinese ? '删除术语库' : 'Delete library';
  String get glossaryLibrariesClose => isChinese ? '关闭' : 'Close';
}
