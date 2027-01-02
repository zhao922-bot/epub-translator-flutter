class TaskStatusStrings {
  const TaskStatusStrings(this.isChinese);
  final bool isChinese;

  String get changedExport => isChinese
      ? '译本文件内容已更改。请在译本列表中确认要打开的版本。'
      : 'The exported EPUB has changed. Check the edition before opening it.';

  String get pause => isChinese ? '暂停' : 'Pause';

  String get resume => isChinese ? '继续' : 'Resume';

  String get paused => isChinese ? '已暂停' : 'Paused';

  String get pausing => isChinese
      ? '已暂停新请求，已发出的请求会继续结算。'
      : 'New requests paused. Pending requests will finish.';

  String get resumed => isChinese ? '已继续翻译。' : 'Translation resumed.';

  String get encodingIssue => isChinese ? '编码不受支持' : 'Unsupported encoding';

  String get encodingHint => isChinese
      ? '该 EPUB 声明了非 UTF-8 编码（如 GBK），请先转码为 UTF-8 后再导入。'
      : 'This EPUB declares a non-UTF-8 encoding (e.g. GBK). '
            'Convert it to UTF-8 before importing.';

  String get dismiss => isChinese ? '知道了' : 'Dismiss';

  String get configIssue => isChinese ? 'API 配置问题' : 'API configuration issue';

  String get settings => isChinese ? '打开设置' : 'Open settings';

  String get rateLimited => isChinese ? '触发限流' : 'Rate limited';

  String get reduceConcurrency => isChinese ? '降低并发' : 'Reduce concurrency';

  String get inspectionIssue => isChinese ? '检查失败' : 'Inspection failed';

  String get inspectAgain => isChinese ? '重新检查' : 'Inspect again';

  String get interrupted => isChinese ? '翻译中断' : 'Translation interrupted';

  String get resumeTranslation => isChinese ? '继续翻译' : 'Resume translation';

  String get runError => isChinese ? '运行出错' : 'Run error';
}
