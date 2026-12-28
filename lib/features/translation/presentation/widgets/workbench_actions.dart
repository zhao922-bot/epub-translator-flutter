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

bool hasTranslationApi(TranslationConfig config) =>
    config.apiBaseUrl.trim().isNotEmpty &&
    config.apiKey.trim().isNotEmpty &&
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
            autoStyle ? (zh ? '仅本地检查' : 'Inspect locally only') : s.inspectEpub,
          ),
        ),
      );
      if (autoStyle) {
        notice = zh
            ? '本地检查不调用 API。分析风格会发送书摘，可能产生费用。'
            : 'Local inspection stays on this device. Style analysis sends excerpts to your API provider and may incur charges.';
        actions.add(
          TextButton(
            onPressed: () => start(analyze: true),
            child: Text(
              zh ? '检查并分析风格（API）' : 'Inspect and analyze style (API)',
            ),
          ),
        );
      }
    } else if (count == 0) {
      actions.add(
        FilledButton.icon(
          onPressed: choose,
          icon: const Icon(Icons.checklist_rounded),
          label: Text(zh ? '选择章节' : 'Choose chapters'),
        ),
      );
    } else if (needsStyle) {
      if (data.profile.isEmpty) {
        actions.add(
          FilledButton(
            onPressed: controller.confirmStyleProfile,
            child: Text(zh ? '使用通用风格' : 'Use general style'),
          ),
        );
        notice = zh
            ? '通用风格不用填写档案，也不会调用 API。'
            : 'General style needs no form or API call.';
      }
      final label = Text(zh ? '查看并确认风格' : 'Review book style');
      actions.add(
        data.profile.isEmpty
            ? TextButton(onPressed: onReviewStyle, child: label)
            : FilledButton(onPressed: onReviewStyle, child: label),
      );
    }
    if (needsApi) {
      notice = zh
          ? '可在本机检查、选章和编辑风格。翻译前请设置 API 地址、密钥和模型。'
          : 'Inspect, select chapters and edit the style locally. Set the API URL, key and model before translating.';
      final label = Text(zh ? '配置 API' : 'Set up API');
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
        notice = zh
            ? '试译和翻译会发送内容，可能计费，计入本书预算。'
            : enlarged
            ? 'Both actions send text and may incur API fees.'
            : 'Trial and translation send text to your provider and may count toward charges and your book budget.';
      }
      actions.add(
        ListenableBuilder(
          listenable: controller.batch,
          builder: (context, _) {
            final label = Text(
              controller.batch.waitingForStyle
                  ? (zh ? '继续队列' : 'Resume queue')
                  : data.resume
                  ? (zh ? '继续翻译' : 'Continue translation')
                  : data.done
                  ? (zh ? '再次翻译' : 'Translate again')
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
      notice = zh
          ? '已选仅本次补审。确认风格后开始翻译将补做未完成的复核，可能产生 API 费用。更改设置或章节选择会取消补审。'
          : 'One-time review retry selected. After confirming the style, starting translation will retry incomplete reviews and may incur API charges. Changing settings or chapters cancels this retry.';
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
                      ? '$count/${data.chapters.length} ch · $blocks ${blocks == 1 ? 'block' : 'blocks'}'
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
                  tooltip: zh ? '选择章节' : 'Choose chapters',
                  icon: const Icon(Icons.checklist_rounded),
                )
              else if (count > 0)
                TextButton(
                  key: const ValueKey('workbench-choose-chapters'),
                  onPressed: choose,
                  child: Text(zh ? '选择章节' : 'Choose chapters'),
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
