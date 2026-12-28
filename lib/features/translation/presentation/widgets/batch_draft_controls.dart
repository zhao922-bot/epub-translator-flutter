import 'package:flutter/material.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../application/translation_dashboard_controller.dart';
import 'batch_import_dialog.dart';

class BatchDraftControls extends StatelessWidget {
  const BatchDraftControls({
    super.key,
    required this.queue,
    required this.strings,
    required this.idle,
  });

  final BatchQueue queue;
  final AppStrings strings;
  final bool idle;

  Future<void> _review(BuildContext context) async {
    final review = await queue.reviewDraft();
    if (!context.mounted || review == null) return;
    final zh = strings.isChinese;
    final draft = review.draft;
    String limit(int n) => n > 0 ? '$n' : (zh ? '不限' : 'Unlimited');
    final folder = review.output.isEmpty
        ? (zh ? '自动选择' : 'Automatic')
        : review.output;
    final summary = [
      if (review.modelChanged)
        zh
            ? '模型或 API 地址已变更，将使用当前设置。'
            : 'Model or API endpoint changed. Current settings will apply.',
      if (!review.apiReady)
        zh ? '启动前请补全 API 设置。' : 'Complete API setup before starting.',
      if (review.outputChanged) zh ? '输出目录已变更。' : 'Output folder changed.',
      zh ? '当前输出目录 · $folder' : 'Current output · $folder',
      if (!review.outputAvailable)
        zh
            ? '找不到该目录，请在启动前重新选择。'
            : 'Folder unavailable. Choose another before starting.',
      if (review.bookLimitChanged) zh ? '单书预算已变更。' : 'Per-book limit changed.',
      zh
          ? '单书上限 ${limit(review.bookLimit)} · 队列上限 ${limit(draft.limit)}'
          : 'Per book ${limit(review.bookLimit)} · Queue limit ${limit(draft.limit)}',
      zh
          ? '上次记录约 ${draft.spent} Token，可能未计入中断前的请求。'
          : 'Last recorded usage: ~${draft.spent} tokens. Recent requests may be missing.',
      if (draft.limit > 0 && draft.spent >= draft.limit)
        zh ? '队列预算已用完。' : 'Queue budget exhausted.',
      zh ? '恢复后，草稿只保留加入的书籍。' : 'Only added books will remain in the draft.',
    ].join('\n');
    final restore = await confirmBatchImport(
      context,
      files: review.files,
      strings: strings,
      draftSummary: summary,
    );
    if (!context.mounted || !restore) return;
    if (!queue.restoreDraft(review)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            zh
                ? '队列或设置已变更，请重新检查。'
                : 'Queue or settings changed. Review the draft again.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = strings.isChinese;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (queue.draftError)
          Text(
            zh
                ? '无法读写队列草稿，请检查本机存储。'
                : 'Could not read or update the draft. Check local storage.',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (queue.hasDraft || queue.draftError && !queue.keepingDraft)
          Wrap(
            spacing: 6,
            children: [
              if (queue.hasDraft && queue.entries.isEmpty)
                OutlinedButton(
                  key: const ValueKey('review-batch-draft'),
                  onPressed: idle ? () => _review(context) : null,
                  child: Text(zh ? '检查上次的队列草稿' : 'Review saved queue'),
                ),
              if (queue.hasDraft && queue.entries.isNotEmpty)
                Text(
                  zh
                      ? '已保留上次草稿，当前队列为空时可恢复。'
                      : 'A draft is saved. Restore it when the current queue is empty.',
                ),
              TextButton(
                onPressed: idle ? () => queue.keepDraft(false) : null,
                child: Text(zh ? '移除本机草稿' : 'Remove saved draft'),
              ),
            ],
          )
        else if (queue.current != null)
          SwitchListTile(
            key: const ValueKey('keep-batch-draft'),
            contentPadding: EdgeInsets.zero,
            title: Text(
              zh ? '在本机保留未完成队列' : 'Keep pending queue on this device',
            ),
            subtitle: Text(
              zh
                  ? '保存路径、预算和模型标识。恢复需确认，不会自动开译。'
                  : 'Saves paths, limits and a model identifier. Review the draft before starting.',
            ),
            value: queue.keepingDraft,
            onChanged: idle ? queue.keepDraft : null,
          ),
      ],
    );
  }
}
