class BackgroundTaskStrings {
  const BackgroundTaskStrings(this.isChinese);
  final bool isChinese;

  String get taskActive =>
      isChinese ? '当前任务还没结束' : 'A task is still in progress';

  String get serviceUnavailable => isChinese
      ? '前台服务暂不可用。请留在这里，或停止任务并保留已缓存的内容。'
      : 'Background service unavailable. Stay here or stop and keep cached work.';

  String get staysPaused => isChinese
      ? '转到后台后任务仍会保持暂停。可在通知栏或应用内继续或停止翻译。'
      : 'The task stays paused in the background. Resume or stop it from the notification or in the app.';

  String get backgroundTranslation => isChinese
      ? '后台翻译会继续调用接口，可能产生费用。可在通知栏或应用内暂停或停止。如果系统中断任务，需手动续译。'
      : 'Translation continues in the background and may incur API charges. Pause or stop from the notification or in the app. If Android interrupts the task, resume it manually.';

  String get stopAndKeep => isChinese ? '停止并保存进度' : 'Stop and keep progress';

  String moveToBackground(bool paused) => isChinese
      ? '转到后台'
      : paused
      ? 'Move to background'
      : 'Keep translating in background';

  String get stay => isChinese ? '留在这里' : 'Stay here';

  String get serviceUnavailableAction => isChinese
      ? '前台服务不可用，已留在当前页面。'
      : 'Background service unavailable. Staying here.';

  String get waitForQueue => isChinese
      ? '队列正在运行或选书，请稍后再添加。'
      : 'Wait until the queue is idle to add files.';

  String addedBooks(int added) => isChinese
      ? '已加入 $added 本书，确认后再启动队列。'
      : 'Added $added to the queue. Review it before starting.';
}
