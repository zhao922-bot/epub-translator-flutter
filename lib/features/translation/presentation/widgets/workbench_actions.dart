import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/book_budget_strings.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../domain/models/translation_config.dart';
import 'translation_preflight.dart';
import 'trial_translation_button.dart';
import 'workbench_chapters.dart';
import '../../../../shared/localization/workbench_action_strings.dart';

bool hasTranslationApi(TranslationConfig config) =>
    config.apiBaseUrl.trim().isNotEmpty &&
    config.hasApiCredential &&
    config.model.trim().isNotEmpty;

/// One action surface, shared by the desktop rail and the phone footer.
/// The summary can scroll independently when enlarged text or a cache
/// result needs more room. The next action stays within reach.
class WorkbenchActions extends ConsumerWidget {
  const WorkbenchActions({
    super.key,
    required this.onReviewStyle,
    required this.wide,
  });
  final VoidCallback onReviewStyle;
  final bool wide;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStringsProvider);
    final zh = s.isChinese;
    final data = ref.watch(
      translationDashboardProvider.select(
        (state) => (
          input: state.inputPath,
          chapters: state.inspectedChapters,
          config: state.config,
          needsStyle: state.requiresStyleProfileConfirmation,
          profile: state.styleProfile,
          retry: state.pendingReviewRetry,
          resume:
              state.job?.canResumeTranslation == true ||
              state.resumePreparation == ResumePreparation.sameSelection,
          done: state.job?.hasExportableEpub ?? false,
          busy: state.isRunActive || state.job?.isBudgetPaused == true,
        ),
      ),
    );
    if (data.busy || data.input.isEmpty) return const SizedBox.shrink();
    final controller = ref.read(translationDashboardProvider.notifier);
    final inspected = data.chapters.isNotEmpty;
    final selected = data.chapters.where((c) => c.includeInTranslation);
    final count = selected.length;
    final blocks = selected.fold<int>(0, (n, c) => n + c.blocks.length);
    final api = hasTranslationApi(data.config);
    final autoStyle = data.config.styleProfileEnabled && api;
    final needsApi =
        !api && (inspected ? blocks > 0 : data.config.styleProfileEnabled);
    final needsStyle = blocks > 0 && data.needsStyle;
    final enlarged = MediaQuery.textScalerOf(context).scale(1) >= 1.5;
    final theme = Theme.of(context);
    final actions = <Widget>[];
    String? notice;

    // Blur can commit a manually edited path. Never charge for a different
    // book/selection from the one shown when the user pressed the button.
    Future<void> start({bool? analyze}) async {
      FocusScope.of(context).unfocus();
      await WidgetsBinding.instance.endOfFrame;
      if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      final current = ref.read(translationDashboardProvider);
      if (current.inputPath != data.input ||
          current.inspectedChapters != data.chapters ||
          current.isRunActive ||
          current.job?.isBudgetPaused == true ||
          current.config != data.config ||
          current.styleProfile != data.profile ||
          current.pendingReviewRetry != data.retry ||
          current.requiresStyleProfileConfirmation != data.needsStyle) {
        return;
      }
      if (analyze != null) {
        await controller.startInspection(generateStyle: analyze);
      } else if (controller.batch.waitingForStyle) {
        await controller.batch.run();
      } else {
        await controller.startTranslation();
      }
    }

    void choose() => chooseBookChapters(context, ref, s);

    if (!inspected) {
      actions.add(
        FilledButton(
          onPressed: () => start(analyze: false),
          child: Text(
            autoStyle
                ? (WorkbenchActionStrings(zh).inspectLocal)
                : s.inspectEpub,
          ),
        ),
      );
      if (autoStyle) {
        notice = WorkbenchActionStrings(zh).inspectionPrivacy;
        actions.add(
          TextButton(
            onPressed: () => start(analyze: true),
            child: Text(WorkbenchActionStrings(zh).analyzeStyle),
          ),
        );
      }
    } else if (count == 0) {
      actions.add(
        FilledButton.icon(
          onPressed: choose,
          icon: const Icon(Icons.checklist_rounded),
          label: Text(WorkbenchActionStrings(zh).chooseChapters),
        ),
      );
    } else if (needsStyle) {
      if (data.profile.isEmpty) {
        actions.add(
          FilledButton(
            onPressed: controller.confirmStyleProfile,
            child: Text(WorkbenchActionStrings(zh).generalStyle),
          ),
        );
        notice = WorkbenchActionStrings(zh).generalStyleHint;
      }
      final label = Text(WorkbenchActionStrings(zh).reviewStyle);
      actions.add(
        data.profile.isEmpty
            ? TextButton(onPressed: onReviewStyle, child: label)
            : FilledButton(onPressed: onReviewStyle, child: label),
      );
    }
    if (needsApi) {
      notice = WorkbenchActionStrings(zh).inspectFirst;
      final label = Text(WorkbenchActionStrings(zh).setupApi);
      void setup() => context.go('/settings');
      actions.add(
        actions.isEmpty
            ? FilledButton(onPressed: setup, child: label)
            : TextButton(onPressed: setup, child: label),
      );
    }
    if (count > 0 && !needsStyle) {
      if (blocks > 0 && api && !data.retry) {
        actions.add(const TrialTranslationButton(compact: true));
        notice = WorkbenchActionStrings(zh).feeHint(enlarged);
      }
      actions.add(
        ListenableBuilder(
          listenable: controller.batch,
          builder: (context, _) {
            final label = Text(
              controller.batch.waitingForStyle
                  ? (WorkbenchActionStrings(zh).resumeQueue)
                  : data.resume
                  ? (WorkbenchActionStrings(zh).continueTranslation)
                  : data.done
                  ? (WorkbenchActionStrings(zh).translateAgain)
                  : s.translateSelected,
            );
            // Allow restoration from cache, including without credentials.
            const key = ValueKey('workbench-start');
            return needsApi
                ? TextButton(key: key, onPressed: () => start(), child: label)
                : FilledButton(
                    key: key,
                    onPressed: () => start(),
                    child: label,
                  );
          },
        ),
      );
    }
    if (data.retry) {
      notice = WorkbenchActionStrings(zh).reviewRetry;
    }

    final summary = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (inspected)
          Row(
            children: [
              Expanded(
                child: Text(
                  enlarged && !zh
                      ? WorkbenchActionStrings(
                          zh,
                        ).compactSummary(count, data.chapters.length, blocks)
                      : s.chapterChecklistSummary(
                          count,
                          data.chapters.length,
                          blocks,
                        ),
                  semanticsLabel: s.chapterChecklistSummary(
                    count,
                    data.chapters.length,
                    blocks,
                  ),
                  style: enlarged
                      ? theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        )
                      : theme.textTheme.titleSmall,
                ),
              ),
              if (count > 0 && enlarged)
                IconButton(
                  key: const ValueKey('workbench-choose-chapters'),
                  onPressed: choose,
                  tooltip: WorkbenchActionStrings(zh).chooseChapters,
                  icon: const Icon(Icons.checklist_rounded),
                )
              else if (count > 0)
                TextButton(
                  key: const ValueKey('workbench-choose-chapters'),
                  onPressed: choose,
                  child: Text(WorkbenchActionStrings(zh).chooseChapters),
                ),
            ],
          ),
        if (blocks > 0 && !data.retry) ...[
          if (data.config.maxBookTokens > 0)
            Text(
              s.bookBudgetThreshold(data.config.maxBookTokens),
              style: theme.textTheme.bodySmall,
            ),
          const TranslationPreflight(),
        ],
        if (notice != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              notice,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
    final buttons = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 4,
      children: actions,
    );
    return Material(
      key: const ValueKey('workbench-actions'),
      color: theme.colorScheme.surface,
      shape: wide
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: theme.colorScheme.outlineVariant),
            )
          : Border(top: BorderSide(color: theme.colorScheme.outlineVariant)),
      child: Padding(
        padding: wide
            ? const EdgeInsets.all(18)
            : const EdgeInsets.symmetric(vertical: 8),
        child: LayoutBuilder(
          builder: (context, bounds) {
            if (!bounds.hasBoundedHeight) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [summary, buttons],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: SingleChildScrollView(primary: false, child: summary),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: bounds.maxHeight * (inspected ? .49 : .7),
                  ),
                  child: SingleChildScrollView(primary: false, child: buttons),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
