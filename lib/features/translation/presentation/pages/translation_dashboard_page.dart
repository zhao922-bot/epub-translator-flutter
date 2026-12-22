import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/book_budget_strings.dart';
import '../../../../shared/platform/android_service_bridge.dart';
import '../../../../shared/widgets/page_scaffold.dart';
import '../../../settings/application/settings_controller.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../domain/models/actionable_error.dart';
import '../../domain/models/translation_config.dart';
import '../../domain/models/translation_job.dart';
import '../../domain/models/translation_style_profile.dart';
import '../../domain/models/translation_token_usage.dart';
import '../widgets/batch_queue_panel.dart';
import '../widgets/book_token_budget_dialog.dart';
import '../widgets/translation_inputs.dart';
import '../widgets/translation_logs.dart';
import '../widgets/translation_overview.dart';
import '../widgets/translation_preflight.dart';
import '../widgets/trial_translation_button.dart';
import '../widgets/translation_style_profile_card.dart';
import '../widgets/translation_workflow_steps.dart';
import '../workbench_strings.dart';

bool _hasApiSettings(TranslationConfig config) =>
    config.apiBaseUrl.trim().isNotEmpty &&
    config.apiKey.trim().isNotEmpty &&
    config.model.trim().isNotEmpty;

/// Window drop is handled globally by [AppShell] so imports work on any page.
///
/// The page itself only watches the strings and the permission-notice id.
/// Each section below selects just the state slice it renders, so the
/// high-frequency log ticks (one per translated batch) rebuild only the log
/// area instead of the whole page.
class TranslationDashboardPage extends ConsumerStatefulWidget {
  const TranslationDashboardPage({super.key});

  @override
  ConsumerState<TranslationDashboardPage> createState() =>
      _TranslationDashboardPageState();
}

class _TranslationDashboardPageState
    extends ConsumerState<TranslationDashboardPage> {
  final _styleKey = GlobalKey();

  void _reviewStyle() {
    final target = _styleKey.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);

    // Storage permission permanently denied (Android 6-9): guide the user to
    // the app settings page. permissionNoticeId is bumped by the controller
    // once per denial so the SnackBar is not re-shown on rebuilds.
    ref.listen(
      translationDashboardProvider.select((s) => s.permissionNoticeId),
      (previous, next) {
        if (next > (previous ?? 0)) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(strings.storagePermissionPermanentlyDenied),
              action: SnackBarAction(
                label: strings.openAppSettingsAction,
                onPressed: () => AndroidServiceBridge.openAppSettings(),
              ),
            ),
          );
        }
      },
    );

    return PageScaffold(
      title: strings.translationPageTitle,
      subtitle: strings.translationPageSubtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const _DashboardOverview(),
          const _DashboardWorkflow(),
          BatchQueuePanel(onReviewStyle: _reviewStyle),
          _DashboardInputs(onReviewStyle: _reviewStyle),
          _DashboardStyleProfile(key: _styleKey),
          const _DashboardLogs(),
        ],
      ),
    );
  }
}

class _DashboardOverview extends ConsumerWidget {
  const _DashboardOverview();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final controller = ref.read(translationDashboardProvider.notifier);
    final settingsController = ref.read(settingsProvider.notifier);
    final overview = ref.watch(
      translationDashboardProvider.select(
        (s) => (
          job: s.job,
          estimate: s.runEstimate,
          maxBookTokens: s.config.maxBookTokens,
          isSaving: s.isSaving,
          isSharing: s.isSharing,
          actionableError: s.actionableError,
          isRunActive: s.isRunActive,
          canPause: s.canPause,
          paused: s.isPaused,
          pricing: s.config.pricing,
          inspectedChapters: s.inspectedChapters,
          requiresStyleProfileConfirmation: s.requiresStyleProfileConfirmation,
        ),
      ),
    );
    final TranslationJob? job = overview.job;
    final bool showOverview =
        overview.actionableError != null ||
        (job != null && job.status != TranslationJobStatus.idle) ||
        (job?.hasExportableEpub ?? false);
    if (!showOverview) {
      return const SizedBox.shrink();
    }
    final selectedChapters = overview.inspectedChapters.where(
      (chapter) => chapter.includeInTranslation,
    );
    final int selectedBlocks = selectedChapters.fold<int>(
      0,
      (int sum, chapter) => sum + chapter.blocks.length,
    );
    final bool canTranslate =
        selectedChapters.isNotEmpty &&
        (selectedBlocks == 0 || !overview.requiresStyleProfileConfirmation);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (overview.canPause) ...[
          Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonalIcon(
                key: const ValueKey('translation-pause'),
                onPressed: () =>
                    controller.setTranslationPaused(!overview.paused),
                icon: Icon(overview.paused ? Icons.play_arrow : Icons.pause),
                label: Text(
                  overview.paused
                      ? (strings.isChinese ? '继续翻译' : 'Resume translation')
                      : (strings.isChinese ? '暂停翻译' : 'Pause translation'),
                ),
              ),
              if (overview.paused)
                Text(
                  strings.isChinese
                      ? '已暂停新请求。已发出的请求会正常结算，请保持应用运行。'
                      : 'New requests paused. Pending requests can finish. Keep the app open.',
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        TranslationOverview(
          strings: strings,
          job: job,
          onExportPressed: controller.exportTranslatedEpub,
          onSaveToDownloadsPressed: controller.saveTranslatedEpubToDownloads,
          canTranslate: canTranslate,
          onPreviewWarnings:
              overview.inspectedChapters.isNotEmpty &&
                  GoRouter.maybeOf(context) != null
              ? () => context.go('/preview?warnings=1')
              : null,
          estimate: overview.estimate,
          isPaused: overview.paused,
          pricing: overview.pricing,
          maxBookTokens: overview.maxBookTokens,
          onResumeBudgetPaused:
              job?.isBudgetPaused == true &&
                  job?.apiUsage['batchBudgetPaused'] != true &&
                  !overview.isRunActive
              ? () async {
                  final tokens = await askBookBudgetForResume(
                    context: context,
                    strings: strings,
                    currentBudget: overview.maxBookTokens,
                    usage: TranslationTokenUsage(job!.apiUsage),
                  );
                  if (tokens == null || !context.mounted) return;
                  if (!await settingsController.setMaxBookTokens(tokens)) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(strings.savedBookBudgetFailed)),
                      );
                    }
                    return;
                  }
                  if (context.mounted) await controller.retryJob(job.id);
                }
              : null,
          canCancel: overview.isRunActive,
          onCancelPressed: controller.requestCancel,
          isSaving: overview.isSaving,
          isSharing: overview.isSharing,
          actionableErrorTitle: overview.actionableError?.title,
          actionableErrorBody: overview.actionableError?.message,
          actionableErrorActionLabel: overview.actionableError?.actionLabel,
          onDismissActionableError: controller.clearActionableError,
          onActionableErrorPressed: () async {
            final ActionableError? error = overview.actionableError;
            if (error == null) {
              return;
            }
            switch (error.actionKind) {
              case ActionableErrorKind.openSettings:
                controller.clearActionableError();
                context.go('/settings');
              case ActionableErrorKind.reduceConcurrency:
                await settingsController.reduceConcurrencyForRateLimit();
                controller.clearActionableError();
              case ActionableErrorKind.retryTranslation:
                controller.clearActionableError();
                await controller.startTranslation();
              case ActionableErrorKind.retryInspection:
                controller.clearActionableError();
                // A failed local inspection must never retry with a paid call.
                await controller.startInspection(generateStyle: false);
              case ActionableErrorKind.dismiss:
                controller.clearActionableError();
            }
          },
        ),
        const SizedBox(height: 20),
      ],
    );
  }
}

class _DashboardInputs extends ConsumerWidget {
  const _DashboardInputs({required this.onReviewStyle});

  final VoidCallback onReviewStyle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final controller = ref.read(translationDashboardProvider.notifier);
    final settingsController = ref.read(settingsProvider.notifier);
    final inputs = ref.watch(
      translationDashboardProvider.select(
        (s) => (
          inputPath: s.inputPath,
          outputDirectory: s.outputDirectory,
          targetLanguage: s.config.targetLanguage,
          reviewEnabled: s.config.semanticQualityCheck,
          reviewRequests: s.config.maxSemanticReviewRequests,
          reviewTokens: s.config.maxSemanticReviewTokens,
          budgetPaused: s.job?.isBudgetPaused ?? false,
          pendingReviewRetry: s.pendingReviewRetry,
          canResume: s.job?.canResumeTranslation ?? false,
          styleEnabled: s.config.styleProfileEnabled,
          hasApiSettings: _hasApiSettings(s.config),
          bilingual: s.config.bilingual,
          isRunActive: s.isRunActive,
          inspectedChapters: s.inspectedChapters,
          requiresStyleProfileConfirmation: s.requiresStyleProfileConfirmation,
        ),
      ),
    );
    final selectedChapters = inputs.inspectedChapters.where(
      (chapter) => chapter.includeInTranslation,
    );
    final int selectedBlocks = selectedChapters.fold<int>(
      0,
      (int sum, chapter) => sum + chapter.blocks.length,
    );
    final isRunActive = inputs.isRunActive;
    final inspected = inputs.inspectedChapters.isNotEmpty;
    final needsStyle =
        selectedBlocks > 0 && inputs.requiresStyleProfileConfirmation;
    final needsApi =
        !inputs.hasApiSettings &&
        (inspected ? selectedBlocks > 0 : inputs.styleEnabled);
    final autoStyle = inputs.styleEnabled && inputs.hasApiSettings;
    final zh = strings.isChinese;
    final primaryActions = <Widget>[];
    String? notice;

    void inspect({required bool generateStyle}) {
      FocusScope.of(context).unfocus();
      controller.startInspection(generateStyle: generateStyle);
    }

    void translate() {
      FocusScope.of(context).unfocus();
      if (controller.batch.waitingForStyle) {
        controller.batch.run();
      } else {
        controller.startTranslation();
      }
    }

    if (!isRunActive && inputs.inputPath.isNotEmpty && !inputs.budgetPaused) {
      if (!inspected) {
        primaryActions.add(
          FilledButton.icon(
            onPressed: () => inspect(generateStyle: autoStyle),
            icon: const Icon(Icons.playlist_add_check_circle_rounded),
            label: Text(
              autoStyle
                  ? (zh ? '检查并分析风格（API）' : 'Inspect and analyze style (API)')
                  : strings.inspectEpub,
            ),
          ),
        );
        if (autoStyle) {
          notice = zh
              ? '自动分析风格会将书籍片段发送给 API 服务商，可能产生费用。仅本地检查不会调用 API。'
              : 'Style analysis sends excerpts to your API provider and may incur charges. Local inspection makes no API calls.';
          primaryActions.add(
            TextButton(
              onPressed: () => inspect(generateStyle: false),
              child: Text(zh ? '仅本地检查' : 'Inspect locally only'),
            ),
          );
        }
      } else if (selectedChapters.isEmpty) {
        primaryActions.add(
          FilledButton.icon(
            onPressed: () => context.go('/preview'),
            icon: const Icon(Icons.checklist_rounded),
            label: Text(zh ? '选择章节' : 'Choose chapters'),
          ),
        );
      } else if (needsStyle) {
        primaryActions.add(
          FilledButton.icon(
            onPressed: onReviewStyle,
            icon: const Icon(Icons.edit_note_rounded),
            label: Text(zh ? '查看并确认风格' : 'Review book style'),
          ),
        );
      }

      if (needsApi) {
        notice = zh
            ? '请在设置中填写 API 地址、密钥和模型。仍可在本地检查 EPUB、选择章节和编辑风格。'
            : 'Set the API URL, key and model in Settings. You can still inspect locally, select chapters and edit the style.';
        final label = Text(zh ? '配置 API' : 'Set up API');
        void openSettings() => context.go('/settings');
        primaryActions.add(
          primaryActions.isEmpty
              ? FilledButton.icon(
                  onPressed: openSettings,
                  icon: const Icon(Icons.settings_outlined),
                  label: label,
                )
              : TextButton(onPressed: openSettings, child: label),
        );
      }
      if (selectedChapters.isNotEmpty && !needsStyle) {
        final action = ListenableBuilder(
          listenable: controller.batch,
          builder: (context, _) {
            final label = Text(
              controller.batch.waitingForStyle
                  ? (zh ? '继续队列' : 'Resume queue')
                  : inputs.canResume
                  ? (zh ? '继续翻译' : 'Continue translation')
                  : strings.translateSelected,
            );
            // Cache restoration and chapters with no text can run locally.
            return needsApi
                ? TextButton(onPressed: translate, child: label)
                : FilledButton.icon(
                    onPressed: translate,
                    icon: const Icon(Icons.translate_rounded),
                    label: label,
                  );
          },
        );
        primaryActions.add(action);
      }
      if (inspected) {
        // Re-inspection only refreshes the local chapter list. Users can
        // explicitly request a new analysis from the style card afterwards.
        primaryActions.add(
          TextButton(
            onPressed: () => inspect(generateStyle: false),
            child: Text(
              inputs.styleEnabled
                  ? (zh ? '重新本地检查' : 'Re-inspect locally')
                  : strings.reinspectEpub,
            ),
          ),
        );
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TranslationInputs(
          key: const ValueKey<String>('translation-inputs'),
          actions: primaryActions,
          actionNotice: notice,
          reviewBudget: inputs.reviewEnabled
              ? Tooltip(
                  message: strings.reviewBudgetDescription,
                  child: Chip(
                    avatar: const Icon(Icons.fact_check_outlined, size: 16),
                    visualDensity: VisualDensity.compact,
                    shape: const StadiumBorder(),
                    label: Text(
                      strings.reviewBudgetSummary(
                        inputs.reviewRequests,
                        inputs.reviewTokens,
                      ),
                    ),
                  ),
                )
              : null,
          chapterSummary: inputs.inspectedChapters.isNotEmpty
              ? strings.chapterChecklistSummary(
                  selectedChapters.length,
                  inputs.inspectedChapters.length,
                  selectedBlocks,
                )
              : null,
          onPreviewPressed: () => context.go('/preview'),
          strings: strings,
          inputPath: inputs.inputPath,
          outputDirectory: inputs.outputDirectory,
          targetLanguage: inputs.targetLanguage,
          bilingual: inputs.bilingual,
          enabled: !isRunActive,
          onInputChanged: controller.setInputPath,
          onOutputChanged: controller.setOutputDirectory,
          onTargetLanguageChanged: (value) {
            if (value != null) {
              settingsController.setTargetLanguage(value);
              controller.setTargetLanguage(value);
            }
          },
          onBilingualChanged: (value) {
            settingsController.setBilingual(value);
            controller.setBilingual(value);
          },
          onPickInputPressed: isRunActive ? null : controller.pickInputPath,
          onPickOutputPressed: isRunActive
              ? null
              : controller.pickOutputDirectory,
        ),
        if (inputs.pendingReviewRetry)
          Text(
            zh
                ? '已选仅本次补审。确认风格后开始翻译将补做未完成的复核，可能产生 API 费用。更改设置或章节选择会取消补审。'
                : 'One-time review retry selected. After confirming the style, starting translation will retry incomplete reviews and may incur API charges. Changing settings or chapters cancels this retry.',
          )
        else if (selectedBlocks > 0) ...[
          if (!isRunActive && !inputs.budgetPaused)
            const TrialTranslationButton(),
          const TranslationPreflight(),
        ],
        const SizedBox(height: 12),
      ],
    );
  }
}

class _DashboardWorkflow extends ConsumerWidget {
  const _DashboardWorkflow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final workflow = ref.watch(
      translationDashboardProvider.select(
        (s) => (
          inputPath: s.inputPath,
          inspectedChapters: s.inspectedChapters,
          job: s.job,
          generatingStyle: s.isGeneratingStyleProfile,
          hasApiSettings: _hasApiSettings(s.config),
          requiresStyleProfileConfirmation: s.requiresStyleProfileConfirmation,
        ),
      ),
    );
    final selectedChapters = workflow.inspectedChapters.where(
      (chapter) => chapter.includeInTranslation,
    );
    final int selectedBlocks = selectedChapters.fold<int>(
      0,
      (int sum, chapter) => sum + chapter.blocks.length,
    );
    return TranslationWorkflowSteps(
      strings: strings,
      hasInput: workflow.inputPath.isNotEmpty,
      hasInspectedChapters: workflow.inspectedChapters.isNotEmpty,
      canTranslate:
          selectedChapters.isNotEmpty &&
          (selectedBlocks == 0 || !workflow.requiresStyleProfileConfirmation),
      needsStyleReview:
          selectedBlocks > 0 && workflow.requiresStyleProfileConfirmation,
      generatingStyle: workflow.generatingStyle,
      needsApiSetup: selectedBlocks > 0 && !workflow.hasApiSettings,
      job: workflow.job,
    );
  }
}

class _DashboardStyleProfile extends ConsumerWidget {
  const _DashboardStyleProfile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final controller = ref.read(translationDashboardProvider.notifier);
    final profile = ref.watch(
      translationDashboardProvider.select(
        (s) => (
          styleProfileEnabled: s.config.styleProfileEnabled,
          hasApiSettings: _hasApiSettings(s.config),
          inspectedChapters: s.inspectedChapters,
          requiresStyleProfileConfirmation: s.requiresStyleProfileConfirmation,
          styleProfile: s.styleProfile,
          styleProfileConfirmed: s.styleProfileConfirmed,
          isGeneratingStyleProfile: s.isGeneratingStyleProfile,
          isJobActive:
              s.job?.status == TranslationJobStatus.queued ||
              s.job?.status == TranslationJobStatus.running,
          isRunActive: s.isRunActive,
        ),
      ),
    );
    final bool hasInspected = profile.inspectedChapters.isNotEmpty;
    if (!profile.styleProfileEnabled || !hasInspected) {
      return const SizedBox.shrink();
    }
    final int selectedBlocks = profile.inspectedChapters
        .where((chapter) => chapter.includeInTranslation)
        .fold<int>(0, (int sum, chapter) => sum + chapter.blocks.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 16),
        if (profile.requiresStyleProfileConfirmation && selectedBlocks > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              strings.reviewStyleFirst,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        if (!profile.styleProfileConfirmed && profile.hasApiSettings)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              strings.isChinese
                  ? '自动生成风格会调用 API，可能产生费用。也可手动填写。'
                  : 'Generating a style profile uses the API and may incur charges. You can also fill it in manually.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        TranslationStyleProfileCard(
          strings: strings,
          profile: profile.styleProfile,
          confirmed: profile.styleProfileConfirmed,
          enabled: true,
          editable: !profile.isJobActive,
          isGenerating: profile.isGeneratingStyleProfile,
          canGenerate: profile.hasApiSettings && !profile.isRunActive,
          onGenerate: controller.generateStyleProfile,
          onConfirm: controller.confirmStyleProfile,
          onEdit: controller.clearStyleProfileConfirmation,
          onChanged:
              ({
                String? primaryGenre,
                String? secondaryGenresCsv,
                String? tone,
                String? sentenceStyle,
                String? constraintsText,
                String? avoidText,
                TranslationStyleConfidence? confidence,
              }) {
                controller.setStyleProfileField(
                  primaryGenre: primaryGenre,
                  secondaryGenresCsv: secondaryGenresCsv,
                  tone: tone,
                  sentenceStyle: sentenceStyle,
                  constraintsText: constraintsText,
                  avoidText: avoidText,
                  confidence: confidence,
                );
              },
        ),
      ],
    );
  }
}

class _DashboardLogs extends ConsumerWidget {
  const _DashboardLogs();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final List<String> logs = ref.watch(
      translationDashboardProvider.select((s) => s.logs),
    );
    if (logs.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 14),
        TranslationLogs(strings: strings, logs: logs, initiallyExpanded: false),
      ],
    );
  }
}
