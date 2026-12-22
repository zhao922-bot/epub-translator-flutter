import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/security/sensitive_text.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../domain/models/translation_job.dart';

class BatchQueuePanel extends ConsumerWidget {
  const BatchQueuePanel({super.key, required this.onReviewStyle});

  final VoidCallback onReviewStyle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final zh = strings.isChinese;
    final queue = ref.watch(translationDashboardProvider.notifier).batch;
    final dashboard = ref.watch(
      translationDashboardProvider.select(
        (s) => (
          input: s.inputPath.trim(),
          busy: s.isRunActive || s.isSaving || s.isSharing,
          needsStyle:
              s.requiresStyleProfileConfirmation &&
              s.job?.status == TranslationJobStatus.inspected &&
              s.inspectedChapters.any(
                (c) => c.includeInTranslation && c.blocks.isNotEmpty,
              ),
          paused: s.isPaused,
        ),
      ),
    );

    void notifyFinished() {
      if (!context.mounted || queue.notice != BatchNotice.finished) return;
      final summary = _summary(queue.entries, zh);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(zh ? '队列已完成 · $summary' : 'Queue finished · $summary'),
        ),
      );
    }

    return ListenableBuilder(
      listenable: queue,
      builder: (context, _) {
        final entries = queue.entries;
        final idle = !queue.running && !queue.picking && !dashboard.busy;
        final next = entries.where((e) => !_settled(e.stage)).firstOrNull;
        final review =
            next?.stage == BatchStage.style &&
            next?.input == dashboard.input &&
            dashboard.needsStyle;
        final paused = queue.pauseRequested || dashboard.paused;
        final title = zh ? '批量翻译' : 'Batch translation';
        final notice = _notice(
          queue.running && paused
              ? BatchNotice.paused
              : queue.notice == BatchNotice.paused
              ? BatchNotice.none
              : queue.notice,
          zh,
          review,
        );
        final theme = Theme.of(context);
        final limit = queue.limit == 0
            ? (zh ? '不限' : 'Unlimited')
            : '${queue.limit}';
        final actions = Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('batch-pick'),
              onPressed: idle ? queue.pick : null,
              icon: const Icon(Icons.playlist_add),
              label: Text(zh ? '添加 EPUB' : 'Add EPUBs'),
            ),
            if (dashboard.input.isNotEmpty)
              TextButton(
                key: const ValueKey('batch-add-current'),
                onPressed:
                    idle && !entries.any((e) => e.input == dashboard.input)
                    ? () => queue.add([dashboard.input])
                    : null,
                child: Text(zh ? '加入当前书籍' : 'Add current book'),
              ),
            TextButton.icon(
              key: const ValueKey('batch-limit'),
              onPressed: idle
                  ? () async {
                      final value = await _askLimit(
                        context,
                        strings,
                        queue.limit,
                      );
                      if (value != null &&
                          context.mounted &&
                          !queue.running &&
                          !queue.picking &&
                          !ref.read(translationDashboardProvider).isRunActive) {
                        queue.setLimit(value);
                      }
                    }
                  : null,
              icon: const Icon(Icons.tune, size: 18),
              label: Text(
                zh ? '队列 Token 上限 · $limit' : 'Queue token limit · $limit',
              ),
            ),
            if (entries.isNotEmpty)
              TextButton(
                onPressed: idle ? queue.clear : null,
                child: Text(zh ? '清空队列' : 'Clear queue'),
              ),
          ],
        );
        final body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              zh
                  ? '队列仅保留到应用关闭。所有书籍共用下方的输出目录，调用 API 可能产生费用。'
                  : 'Closing the app clears the queue. Books share the output folder below. API calls may incur charges.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            actions,
            if (queue.picking) const LinearProgressIndicator(),
            if (entries.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 16,
                children: [
                  Text(
                    _summary(entries, zh),
                    style: theme.textTheme.labelLarge,
                  ),
                  Consumer(
                    builder: (context, ref, _) {
                      // The ledger changes during a book, between queue notifications.
                      final spent = ref.watch(
                        translationDashboardProvider.select((_) => queue.spent),
                      );
                      return Text(
                        zh ? '已计入约 $spent Token' : 'Approx. $spent tokens used',
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _QueueProgress(
                entries: entries,
                current: queue.running ? queue.current : null,
                strings: strings,
              ),
            ],
            if (notice != null)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    notice,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: switch (queue.notice) {
                        BatchNotice.failed ||
                        BatchNotice.invalidPath ||
                        BatchNotice.pickFailed ||
                        BatchNotice.collision ||
                        BatchNotice.missingApi => theme.colorScheme.error,
                        _ => theme.colorScheme.primary,
                      },
                    ),
                  ),
                ),
              ),
            if (entries.isNotEmpty) ...[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (queue.running) ...[
                    FilledButton.tonalIcon(
                      key: const ValueKey('batch-pause'),
                      onPressed: queue.togglePause,
                      icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                      label: Text(
                        paused
                            ? (zh ? '继续队列' : 'Resume queue')
                            : (zh ? '全部暂停' : 'Pause all'),
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('batch-stop'),
                      onPressed: queue.stop,
                      icon: const Icon(Icons.stop),
                      label: Text(zh ? '停止队列' : 'Stop queue'),
                    ),
                  ] else if (review)
                    FilledButton.icon(
                      key: const ValueKey('batch-review-style'),
                      onPressed: idle ? onReviewStyle : null,
                      icon: const Icon(Icons.style_outlined),
                      label: Text(zh ? '查看书籍风格' : 'Review book style'),
                    )
                  else if (next != null)
                    FilledButton.icon(
                      key: const ValueKey('batch-run'),
                      onPressed: idle
                          ? () async {
                              await queue.run();
                              notifyFinished();
                            }
                          : null,
                      icon: const Icon(Icons.play_arrow),
                      label: Text(
                        entries.every((e) => e.stage == BatchStage.waiting)
                            ? (zh ? '开始队列' : 'Start queue')
                            : (zh ? '继续队列' : 'Resume queue'),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 244),
                child: ListView.builder(
                  primary: false,
                  shrinkWrap: true,
                  itemCount: entries.length,
                  itemBuilder: (context, index) => _QueueRow(
                    entry: entries[index],
                    index: index,
                    count: entries.length,
                    queue: queue,
                    strings: strings,
                    editable: idle,
                    onSkip: () {
                      queue.skip(index);
                      notifyFinished();
                    },
                  ),
                ),
              ),
            ],
          ],
        );
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: entries.isEmpty
              ? ExpansionTile(
                  dense: true,
                  tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(Icons.queue_outlined, size: 20),
                  title: Text(title),
                  children: [body],
                )
              : SectionCard(
                  icon: Icons.queue_outlined,
                  title: title,
                  child: body,
                ),
        );
      },
    );
  }
}

bool _settled(BatchStage stage) =>
    stage == BatchStage.done ||
    stage == BatchStage.warnings ||
    stage == BatchStage.skipped;

String _summary(List<BatchEntry> entries, bool zh) {
  final warnings = entries.where((e) => e.stage == BatchStage.warnings).length;
  final complete =
      entries.where((e) => e.stage == BatchStage.done).length + warnings;
  final skipped = entries.where((e) => e.stage == BatchStage.skipped).length;
  return [
    zh
        ? '已翻译 $complete/${entries.length} 本'
        : '$complete/${entries.length} translated',
    if (warnings > 0) zh ? '其中 $warnings 本有警告' : '$warnings with warnings',
    if (skipped > 0) zh ? '已跳过 $skipped 本' : '$skipped skipped',
  ].join(' · ');
}

String _name(String input) =>
    SensitiveText.redact(input.split(RegExp(r'[/\\]')).last);

class _QueueProgress extends ConsumerWidget {
  const _QueueProgress({
    required this.entries,
    required this.current,
    required this.strings,
  });
  final List<BatchEntry> entries;
  final String? current;
  final AppStrings strings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = entries
        .where((e) => e.input == current && !_settled(e.stage))
        .firstOrNull;
    final progress = ref.watch(
      translationDashboardProvider.select((s) {
        final job = s.job;
        if (job == null || job.inputPath != current) return null;
        if (active?.stage == BatchStage.translating &&
                job.phase == TranslationJobPhase.translation ||
            active?.stage == BatchStage.inspecting &&
                job.phase == TranslationJobPhase.inspection) {
          return job.progress.clamp(0.0, 1.0).toDouble();
        }
        return null;
      }),
    );
    final settled = entries.where((e) => _settled(e.stage)).length;
    final partial = active?.stage == BatchStage.translating
        ? progress ?? 0.0
        : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(
          value: (settled + partial) / entries.length,
          semanticsLabel: strings.isChinese ? '队列进度' : 'Queue progress',
        ),
        const SizedBox(height: 8),
        if (active != null)
          Text(
            [
              _stage(active.stage, strings),
              if (progress != null) '${(progress * 100).round()}%',
              _name(active.input),
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );
  }
}

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    required this.entry,
    required this.index,
    required this.count,
    required this.queue,
    required this.strings,
    required this.editable,
    required this.onSkip,
  });
  final BatchEntry entry;
  final int index;
  final int count;
  final BatchQueue queue;
  final AppStrings strings;
  final bool editable;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final zh = strings.isChinese;
    final canSkip = switch (entry.stage) {
      BatchStage.failed ||
      BatchStage.stopped ||
      BatchStage.style ||
      BatchStage.bookBudget ||
      BatchStage.queueBudget => true,
      _ => false,
    };
    final theme = Theme.of(context);
    final name = _name(entry.input);
    return Row(
      children: [
        Text('${index + 1}.  ', style: theme.textTheme.labelMedium),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(
                _stage(entry.stage, strings),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: entry.stage == BatchStage.failed
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (canSkip)
          TextButton(
            onPressed: editable ? onSkip : null,
            child: Text(strings.skipBadge),
          ),
        PopupMenuButton<VoidCallback>(
          enabled: editable,
          tooltip: zh ? '管理 $name' : 'Manage $name',
          onSelected: (action) => action(),
          itemBuilder: (context) => [
            if (index > 0)
              PopupMenuItem(
                value: () => queue.move(index, -1),
                child: Text(zh ? '上移' : 'Move up'),
              ),
            if (index + 1 < count)
              PopupMenuItem(
                value: () => queue.move(index, 1),
                child: Text(zh ? '下移' : 'Move down'),
              ),
            PopupMenuItem(
              value: () => queue.remove(index),
              child: Text(zh ? '移出队列' : 'Remove from queue'),
            ),
          ],
        ),
      ],
    );
  }
}

Future<int?> _askLimit(BuildContext context, AppStrings strings, int current) {
  final zh = strings.isChinese;
  final field = GlobalKey<FormFieldState<String>>();
  return showDialog<int>(
    context: context,
    builder: (context) {
      void submit() {
        final state = field.currentState!;
        if (state.validate()) {
          Navigator.pop(context, int.parse(state.value!.trim(), radix: 10));
        }
      }

      return AlertDialog(
        scrollable: true,
        title: Text(zh ? '队列 Token 上限' : 'Queue token limit'),
        content: TextFormField(
          key: field,
          initialValue: '$current',
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            helperText: zh
                ? '输入 0 表示不限制队列总用量'
                : 'Enter 0 for an unlimited queue',
            helperMaxLines: 2,
            errorMaxLines: 2,
          ),
          validator: (value) {
            final tokens = int.tryParse(value?.trim() ?? '', radix: 10);
            if (tokens != null && tokens >= 0) return null;
            return zh ? '请输入非负整数。' : 'Enter a whole number of 0 or more.';
          },
          onFieldSubmitted: (_) => submit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(strings.dialogCancel),
          ),
          FilledButton(onPressed: submit, child: Text(zh ? '保存' : 'Save')),
        ],
      );
    },
  );
}

String _stage(BatchStage stage, AppStrings strings) {
  final zh = strings.isChinese;
  return switch (stage) {
    BatchStage.waiting => zh ? '等待中' : 'Waiting',
    BatchStage.inspecting => strings.stepInspecting,
    BatchStage.style => zh ? '待确认书籍风格' : 'Style review',
    BatchStage.translating => strings.stepTranslating,
    BatchStage.done => strings.jobStatusLabel(TranslationJobStatus.completed),
    BatchStage.warnings => strings.jobStatusLabel(
      TranslationJobStatus.completedWithWarnings,
    ),
    BatchStage.failed => strings.jobStatusLabel(TranslationJobStatus.failed),
    BatchStage.stopped => zh ? '已停止' : 'Stopped',
    BatchStage.bookBudget => zh ? '单本预算不足' : 'Book budget reached',
    BatchStage.queueBudget => zh ? '队列预算不足' : 'Queue budget reached',
    BatchStage.skipped => zh ? '已跳过' : 'Skipped',
  };
}

String? _notice(BatchNotice notice, bool zh, bool review) => switch (notice) {
  BatchNotice.none => null,
  BatchNotice.collision =>
    zh
        ? '输出路径冲突。请移除冲突的书籍或更改输出设置。'
        : 'Output paths conflict. Remove conflicting books or change the output settings.',
  BatchNotice.settingsChanged =>
    zh
        ? '设置已更改。请检查翻译设置后继续。'
        : 'Settings changed. Check your translation settings before continuing.',
  BatchNotice.missingApi =>
    zh
        ? '请在设置中配置翻译 API 后继续。'
        : 'Set up the translation API in Settings to continue.',
  BatchNotice.pickFailed =>
    zh ? '无法选择文件，请重试。' : 'Could not select files. Try again.',
  BatchNotice.invalidPath =>
    zh
        ? '请检查本地 EPUB 文件路径和输出目录。'
        : 'Check the local EPUB paths and output folder.',
  BatchNotice.finished => zh ? '队列已完成。' : 'Queue finished.',
  BatchNotice.paused =>
    zh
        ? '队列已暂停。已提交的请求仍可能产生费用。'
        : 'Queue paused. Pending requests may still incur charges.',
  BatchNotice.cancelled =>
    zh ? '队列已停止。可继续或跳过当前书籍。' : 'Queue stopped. Resume or skip this book.',
  BatchNotice.failed =>
    zh
        ? '处理失败。请检查当前书籍后重试，或跳过此书。'
        : 'Check the current book and retry, or skip it.',
  BatchNotice.bookBudget =>
    zh
        ? '请在设置中调整单本 Token 预算后继续，或跳过此书。'
        : 'Adjust the whole-book token budget in Settings and resume, or skip this book.',
  BatchNotice.queueBudget =>
    zh
        ? '请调整队列 Token 上限后继续，或跳过此书。'
        : 'Adjust the queue token limit and resume, or skip this book.',
  BatchNotice.style =>
    review
        ? (zh
              ? '请先在下方确认书籍风格，再返回这里继续队列。'
              : 'Confirm the book style below, then return here to resume the queue.')
        : null,
};
