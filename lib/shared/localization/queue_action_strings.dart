class QueueActionStrings {
  const QueueActionStrings(this.isChinese);
  final bool isChinese;

  String get reviewQueueBudget => isChinese
      ? '请检查批量翻译中的队列上限和输出目录，再继续队列。'
      : 'Review the queue limit and output folder under Batch translation before resuming.';

  String get addToQueueForBudget =>
      isChinese ? '加入批量队列以调整上限' : 'Add to batch queue to adjust limit';

  String insufficientCredit(Object? statusCode, Object? host) => isChinese
      ? 'HTTP $statusCode，$host 的可用额度不足。请检查服务商的账户余额和账单。'
      : 'HTTP $statusCode from $host. Insufficient credit. Check the provider’s billing and quota settings.';
}
