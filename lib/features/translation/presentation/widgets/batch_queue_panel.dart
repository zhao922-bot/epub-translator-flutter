import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/security/sensitive_text.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../domain/models/translation_job.dart';
import 'batch_queue_strings.dart';
import '../pages/translation_review_page.dart';
import '../workbench_strings.dart';
import 'batch_import_dialog.dart';
import 'batch_draft_controls.dart';

class BatchQueuePanel extends ConsumerWidget {
  const BatchQueuePanel({super.key, required this.onReviewStyle});

  final VoidCallback onReviewStyle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    ref.listen(revealBatchProvider, (previous, next) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          Scrollable.ensureVisible(
            context,
            duration: const Duration(milliseconds: 220),
          );
        }
      });
    });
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
      final summary = _summary(queue.entries, strings);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.batchQueueFinishedBanner(summary))),
      );
    }

    return ListenableBuilder(
      listenable: queue,
      builder: (context, _) {
        final entries = queue.entries;
        final idle = !queue.running && !queue.picking && !dashboard.busy;
        final next = entries.where((e) => !_settled(e.stage)).firstOrNull;
        final review = queue.waitingForStyle && dashboard.needsStyle;
        final paused = queue.pauseRequested || dashboard.paused;
        final title = strings.batchTitle;
        final notice = strings.batchNoticeMessage(
          queue.running && paused
              ? BatchNotice.paused
              : queue.notice == BatchNotice.paused
              ? BatchNotice.none
              : queue.notice,
          review: review,
        );
        final theme = Theme.of(context);
        final limit = queue.limit == 0
            ? strings.batchLimitUnlimited
            : '${queue.limit}';
        final actions = Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('batch-pick'),
              onPressed: idle ? queue.pick : null,
              icon: const Icon(Icons.playlist_add),
              label: Text(strings.batchAddEpubs),
            ),
            if (dashboard.input.isNotEmpty)
              TextButton(
                key: const ValueKey('batch-add-current'),
                onPressed:
                    idle && !entries.any((e) => e.input == dashboard.input)
                    ? () => queue.add([dashboard.input])
                    : null,
                child: Text(strings.batchAddCurrentBook),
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
              label: Text(strings.batchTokenLimitLabel(limit)),
            ),
            if (entries.isNotEmpty)
              TextButton(
                onPressed: idle ? queue.clear : null,
                child: Text(strings.batchClearQueue),
              ),
          ],
        );
        final body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(strings.batchQueueHelp, style: theme.textTheme.bodySmall),
            if (queue.supportsDrafts && queue.draftLoaded)
              BatchDraftControls(queue: queue, strings: strings, idle: idle),
            const SizedBox(height: 6),
            actions,
            if (queue.picking) const LinearProgressIndicator(),
            if (entries.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 16,
                children: [
                  Text(
                    _summary(entries, strings),
                    style: theme.textTheme.labelLarge,
                  ),
                  Consumer(
                    builder: (context, ref, _) {
                      // The ledger changes during a book, between queue notifications.
                      final spent = ref.watch(
                        translationDashboardProvider.select((_) => queue.spent),
                      );
                      return Text(strings.batchApproxTokensUsed(spent));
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
                            ? strings.batchResumeQueue
                            : strings.batchPauseAll,
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('batch-stop'),
                      onPressed: queue.stop,
                      icon: const Icon(Icons.stop),
                      label: Text(strings.batchStopQueue),
                    ),
                  ] else if (review)
                    FilledButton.icon(
                      key: const ValueKey('batch-review-style'),
                      onPressed: idle ? onReviewStyle : null,
                      icon: const Icon(Icons.style_outlined),
                      label: Text(strings.batchReviewBookStyle),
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
                            ? strings.batchStartQueue
                            : strings.batchResumeQueue,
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
          child: entries.isEmpty && !queue.hasDraft && !queue.draftError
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

String _summary(List<BatchEntry> entries, AppStrings strings) {
  final warnings = entries.where((e) => e.stage == BatchStage.warnings).length;
  final complete =
      entries.where((e) => e.stage == BatchStage.done).length + warnings;
  final skipped = entries.where((e) => e.stage == BatchStage.skipped).length;
  return strings.batchSummary(
    complete: complete,
    total: entries.length,
    warnings: warnings,
    skipped: skipped,
  );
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
          semanticsLabel: strings.batchQueueProgressLabel,
        ),
        const SizedBox(height: 8),
        if (active != null)
          Text(
            [
              strings.batchStageLabel(active.stage),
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
    final job = queue.resultFor(entry);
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
                strings.batchStageLabel(entry.stage),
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
          tooltip: strings.batchManageBook(name),
          onSelected: (action) => action(),
          itemBuilder: (ctx) => [
            if (job != null)
              PopupMenuItem(
                value: () async {
                  final message = await queue.openResult(entry);
                  if (context.mounted && message != null) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text(message)));
                  }
                },
                child: Text(strings.batchOpenResult),
              ),
            if (job != null && job.qualityReportPath?.isNotEmpty == true)
              PopupMenuItem(
                value: () {
                  if (context.mounted &&
                      queue.canEdit &&
                      queue.resultFor(entry)?.id == job.id) {
                    TranslationReviewPage.open(
                      context,
                      jobId: job.id,
                      reportPath: job.qualityReportPath!,
                      outputPath: job.outputPath,
                      isChinese: strings.isChinese,
                    );
                  }
                },
                child: Text(strings.reviewTranslationWarnings),
              ),
            if (canSkip)
              PopupMenuItem(
                value: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      scrollable: true,
                      title: Text(name),
                      content: Text(strings.batchRetryWarning),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(
                            MaterialLocalizations.of(ctx).cancelButtonLabel,
                          ),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: Text(strings.batchRetryOnly),
                        ),
                      ],
                    ),
                  );
                  if (context.mounted && ok == true) {
                    await queue.retryOnly(entry);
                  }
                },
                child: Text(strings.batchRetryOnly),
              ),
            if (index > 0)
              PopupMenuItem(
                value: () => queue.move(index, -1),
                child: Text(strings.batchMoveUp),
              ),
            if (index + 1 < count)
              PopupMenuItem(
                value: () => queue.move(index, 1),
                child: Text(strings.batchMoveDown),
              ),
            PopupMenuItem(
              value: () => queue.remove(index),
              child: Text(strings.batchRemoveFromQueue),
            ),
          ],
        ),
      ],
    );
  }
}

Future<int?> _askLimit(BuildContext context, AppStrings strings, int current) {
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
        title: Text(strings.batchTokenLimitDialogTitle),
        content: TextFormField(
          key: field,
          initialValue: '$current',
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            helperText: strings.batchTokenLimitHelper,
            helperMaxLines: 2,
            errorMaxLines: 2,
          ),
          validator: (value) {
            final tokens = int.tryParse(value?.trim() ?? '', radix: 10);
            if (tokens != null && tokens >= 0) return null;
            return strings.batchTokenLimitValidationError;
          },
          onFieldSubmitted: (_) => submit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(strings.dialogCancel),
          ),
          FilledButton(onPressed: submit, child: Text(strings.batchSave)),
        ],
      );
    },
  );
}
