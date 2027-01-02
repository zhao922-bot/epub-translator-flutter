class ProbeDialogStrings {
  const ProbeDialogStrings(this.isChinese);
  final bool isChinese;

  String get clearProbeTitle => isChinese ? '清除本次检测记录？' : 'Clear this result?';

  String get clearProbeHint => isChinese
      ? '只删除此接口和模型的本地记录，翻译设置保持不变。'
      : 'Only the local result for this endpoint and model will be deleted. Translation settings are unchanged.';

  String get clear => isChinese ? '清除' : 'Clear';

  String probeProgress(int done, int total) => isChinese
      ? '检测中 · 已完成 $done / $total 次'
      : 'Checking · $done of $total completed';

  String get probeStopHint => isChinese
      ? '停止后不再发送请求，已发出的请求仍可能计费。'
      : 'Stopping prevents more requests. Requests already sent may still be billed.';

  String get probeSaveFailed => isChinese
      ? '结果尚未保存。重试保存不会发送 API 请求。'
      : 'Result not saved. Retrying the save sends no API requests.';

  String get retrySave => isChinese ? '重试保存' : 'Retry save';

  String get probeReadFailed =>
      isChinese ? '无法读取检测记录。' : 'Could not read the saved result.';

  String get probeIncomplete => isChinese
      ? '检测未完成。请检查设置后再试。'
      : 'Check did not finish. Review your settings.';

  String get previousResult => isChinese ? '查看上次结果' : 'View previous result';

  String get stopProbe => isChinese ? '停止检测' : 'Stop check';

  String get chooseProbeSettings =>
      isChinese ? '重新选择检测项' : 'Choose settings to test again';

  String get clearResult => isChinese ? '清除此条记录' : 'Clear this result';

  String get probeClearFailed =>
      isChinese ? '清除失败，记录已保留。' : 'Could not clear the saved result.';

  String get insecureProbe => isChinese
      ? '当前接口使用 HTTP，密钥将通过未加密的连接发送。'
      : 'This HTTP endpoint sends your key over an unencrypted connection.';

  String get selectOptions =>
      isChinese ? '请选择至少两项进行对照。' : 'Select at least two options to compare.';

  String get confirmProbe => isChinese ? '确认并开始检测' : 'Confirm and run check';

  String get probeFields => isChinese ? '本次试用参数' : 'Fields for this check';

  String get compareSettings =>
      isChinese ? '选择 2 至 3 项对照' : 'Compare 2 or 3 settings';

  String get swapSetting => isChinese
      ? '选满后，先取消一项再更换档位。'
      : 'Deselect an option to swap in another level.';

  String get omitReasoning => isChinese ? '省略思考参数' : 'Omit reasoning fields';

  String previousCheck(Object? date, Object? count) => isChinese
      ? '上次检测 $date · $count 次请求'
      : 'Last check $date · $count requests';

  String get reasoningByTask =>
      isChinese ? '推理 Token · 第一题 / 第二题' : 'Reasoning tokens · Task 1 / Task 2';

  String get separator => isChinese ? '、' : ', ';

  String get evaluation => isChinese ? '判定依据' : 'How results are evaluated';
}
