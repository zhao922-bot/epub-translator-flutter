import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/book_budget_strings.dart';
import '../../../../shared/platform/android_service_bridge.dart';
import '../../../../shared/widgets/page_scaffold.dart';
import '../../../settings/application/settings_controller.dart';
import '../../../jobs/presentation/widgets/editions_button.dart';
import '../../../jobs/presentation/widgets/editions_strings.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../domain/models/actionable_error.dart';
import '../../domain/models/translation_job.dart';
import '../../domain/models/translation_style_profile.dart';
import '../../domain/models/translation_token_usage.dart';
import '../widgets/batch_queue_panel.dart';
import '../widgets/book_token_budget_dialog.dart';
import '../widgets/translation_inputs.dart';
import '../widgets/translation_logs.dart';
import '../widgets/translation_overview.dart';
import '../widgets/workbench_actions.dart';
import '../widgets/interrupted_job_card.dart';
import '../widgets/workbench_chapters.dart';
import '../widgets/translation_style_profile_card.dart';
import '../widgets/translation_workflow_steps.dart';
import '../workbench_strings.dart';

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
  final _scrollController = ScrollController();

  // Action snack bars can persist indefinitely. Only close our own notice,
  // including when a retry starts while it is still queued or animating in.
  VoidCallback? _dismissOutputNotice;

  void _showOutputNotice(String message, SnackBarAction action) {
    _dismissOutputNotice?.call();
    final messenger = ScaffoldMessenger.of(context);
    late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> handle;
    var visible = false;
    void dismiss() {
      if (_dismissOutputNotice == dismiss) _dismissOutputNotice = null;
      if (visible && messenger.mounted) {
        visible = false;
        handle.close();
      }
    }

    _dismissOutputNotice = dismiss;
    handle = messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        action: action,
        onVisible: () {
          visible = true;
          if (!mounted || _dismissOutputNotice != dismiss) dismiss();
        },
      ),
    );
    handle.closed.then((_) {
      visible = false;
      if (_dismissOutputNotice == dismiss) _dismissOutputNotice = null;
    });
  }

  @override
  void dispose() {
    final dismiss = _dismissOutputNotice;
    if (dismiss != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => dismiss());
    }
    _scrollController.dispose();
    super.dispose();
  }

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

    ref.listen(
      translationDashboardProvider.select(
        (s) => (
          identity: s.outputIdentity,
          saving: s.isSaving,
          sharing: s.isSharing,
        ),
      ),
      (previous, next) {
        if (previous?.identity != next.identity ||
            (next.saving && previous?.saving != true) ||
            (next.sharing && previous?.sharing != true)) {
          _dismissOutputNotice?.call();
        }
      },
    );
    ref.listen(translationDashboardProvider.select((s) => s.outputError), (
      _,
      error,
    ) {
      if (error == null) {
        _dismissOutputNotice?.call();
        return;
      }
      final identity = ref.read(translationDashboardProvider).outputIdentity;
      _showOutputNotice(
        error.message,
        SnackBarAction(
          label: error.missing ? strings.editionsTitle : strings.retryJob,
          onPressed: () {
            if (!mounted ||
                ref.read(translationDashboardProvider).outputIdentity !=
                    identity) {
              return;
            }
            if (error.missing) {
              showEditions(context, strings);
              return;
            }
            final controller = ref.read(translationDashboardProvider.notifier);
            if (error.saving) {
              controller.saveTranslatedEpubToDownloads();
            } else {
              controller.exportTranslatedEpub();
            }
          },
        ),
      );
    });

    // Storage permission permanently denied (Android 6-9): guide the user to
    // the app settings page. permissionNoticeId is bumped by the controller
    // once per denial so the SnackBar is not re-shown on rebuilds.
    ref.listen(
      translationDashboardProvider.select((s) => s.permissionNoticeId),
      (previous, next) {
        if (next > (previous ?? 0)) {
          _showOutputNotice(
            strings.storagePermissionPermanentlyDenied,
            SnackBarAction(
              label: strings.openAppSettingsAction,
              onPressed: () => AndroidServiceBridge.openAppSettings(),
            ),
          );
        }
      },
    );

    ref.listen(
      translationDashboardProvider.select(
        (state) => (
          confirmed: state.styleProfileConfirmed,
          active: state.isRunActive,
          path: state.inputPath,
          done: state.job?.hasExportableEpub == true,
        ),
      ),
      (previous, next) {
        if (previous == null) return;
        if (previous.active != next.active ||
            previous.path != next.path ||
            (!previous.confirmed && next.confirmed) ||
            previous.done != next.done) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _scrollController.hasClients) {
              _scrollController.jumpTo(0);
            }
          });
        }
      },
    );
    return PageScaffold(
      title: strings.translationPageTitle,
      subtitle: strings.translationPageSubtitle,
      scrollBody: false,
      child: _DashboardInputs(
        onReviewStyle: _reviewStyle,
        styleKey: _styleKey,
        scrollController: _scrollController,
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
          savedDownload: s.savedDownload,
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
    // A stopped translation already has a primary action in the workbench.
    // Preserve the retry metadata and show actual failures in the banner.
    final error =
        job?.status == TranslationJobStatus.cancelled &&
            canTranslate &&
            overview.actionableError?.actionKind ==
                ActionableErrorKind.retryTranslation
        ? null
        : overview.actionableError;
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
          savedDownload: overview.savedDownload,
          onOpenDownload: controller.openSavedDownload,
          canTranslate: canTranslate,
          onPreviewWarnings:
              overview.inspectedChapters.isNotEmpty &&
                  GoRouter.maybeOf(context) != null
              ? () => context.push('/preview?warnings=1&focus=block')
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
          actionableErrorTitle: error?.title,
          actionableErrorBody: error?.message,
          actionableErrorActionLabel: error?.actionLabel,
          onDismissActionableError: controller.clearActionableError,
          onActionableErrorPressed: () async {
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
  const _DashboardInputs({
    required this.onReviewStyle,
    required this.styleKey,
    required this.scrollController,
  });
  final GlobalKey styleKey;
  final ScrollController scrollController;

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
          hasStyle: s.hasStyleProfile,
          hasError: s.actionableError != null,
          done: s.job?.hasExportableEpub == true,
          inspectionDone: s.job?.status == TranslationJobStatus.inspected,
          interruption: s.interruptedJob,
          resume: s.resumePreparation,
          draft: s.draftStatus,
          styleEnabled: s.config.styleProfileEnabled,
          bilingual: s.config.bilingual,
          isRunActive: s.isRunActive,
          inspectedChapters: s.inspectedChapters,
        ),
      ),
    );
    final isRunActive = inputs.isRunActive;
    final last = inputs.interruption;
    final offerResume =
        last != null &&
        ref.watch(dismissedInterruptionProvider) !=
            (last.id, last.runStartedAt);
    final inspected = inputs.inspectedChapters.isNotEmpty;
    final zh = strings.isChinese;
    final recheckLabel = inputs.styleEnabled
        ? (zh ? '重新本地检查' : 'Re-inspect locally')
        : strings.reinspectEpub;
    Future<void> recheck() async {
      FocusScope.of(context).unfocus();
      if (inputs.hasStyle ||
          inputs.inspectedChapters.any(
            (ch) =>
                ch.includeInTranslation !=
                (ch.recommendedForTranslation && ch.blocks.isNotEmpty),
          )) {
        final replace = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(recheckLabel),
            content: Text(
              zh
                  ? '重新检查会重置选章和已编辑的风格档案。已有译本和缓存会保留。'
                  : 'Inspecting again resets your chapter selection and edited style. Existing EPUBs and cache are kept.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(strings.dialogCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(recheckLabel),
              ),
            ],
          ),
        );
        if (replace != true || !context.mounted) return;
      }
      final current = ref.read(translationDashboardProvider);
      if (current.isRunActive ||
          current.inputPath != inputs.inputPath ||
          current.inspectedChapters != inputs.inspectedChapters) {
        return;
      }
      await controller.startInspection(generateStyle: false);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final showActions =
            !offerResume &&
            !isRunActive &&
            !inputs.budgetPaused &&
            inputs.inputPath.isNotEmpty;
        final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
        final wide =
            showActions &&
            constraints.maxWidth >=
                808 *
                    MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.35);
        final docked =
            !wide &&
            showActions &&
            !inputs.done &&
            !keyboard &&
            constraints.maxHeight >= 300;
        final actions = WorkbenchActions(
          wide: wide,
          onReviewStyle: onReviewStyle,
        );
        final book = TranslationInputs(
          key: const ValueKey<String>('translation-inputs'),
          actions: [
            if (inspected && !inputs.isRunActive && !inputs.budgetPaused)
              TextButton.icon(
                onPressed: recheck,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: Text(recheckLabel),
              ),
          ],
          chapterPicker:
              wide && inspected && !inputs.isRunActive && !inputs.budgetPaused
              ? SizedBox(
                  height: 328,
                  child: WorkbenchChapters(
                    key: ValueKey(inputs.inputPath),
                    chapters: inputs.inspectedChapters,
                    strings: strings,
                    onChanged: controller.selectChapterPaths,
                  ),
                )
              : null,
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
        );

        final content = SingleChildScrollView(
          controller: scrollController,
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (offerResume) InterruptedJobCard(job: last),
              if (inputs.draft != ChapterDraftStatus.none)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(switch (inputs.draft) {
                      ChapterDraftStatus.restored =>
                        zh
                            ? '已恢复这本书的上次选章。'
                            : 'Restored your last chapter selection for this book.',
                      ChapterDraftStatus.changed =>
                        zh
                            ? '书籍或目录有变化，未沿用旧的选章和风格。请重新确认。'
                            : 'The book or its chapters changed. Review the new selection and style before continuing.',
                      ChapterDraftStatus.saveFailed =>
                        zh
                            ? '本次选章已生效，但未能保存到本机。'
                            : 'Selection applied, but it could not be saved locally.',
                      ChapterDraftStatus.none => '',
                    }),
                  ),
                ),
              if (inputs.resume == ResumePreparation.changedSelection ||
                  inputs.resume == ResumePreparation.unknownSelection)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    inputs.resume == ResumePreparation.unknownSelection
                        ? strings.logRetrySelectionUnknown
                        : strings.logRetrySelectionChanged,
                  ),
                ),
              if (!inputs.inspectionDone || inputs.hasError)
                const _DashboardOverview(),
              if (!offerResume) const _DashboardWorkflow(),
              if (!isRunActive) book,
              if (showActions && !docked && !wide) actions,
              _DashboardStyleProfile(key: styleKey),
              if (inputs.inspectionDone && !inputs.hasError) ...[
                const SizedBox(height: 14),
                const _DashboardOverview(),
              ],
              BatchQueuePanel(onReviewStyle: onReviewStyle),
              const _DashboardLogs(),
            ],
          ),
        );
        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: content),
              const SizedBox(width: 24),
              SizedBox(
                width: (constraints.maxWidth * .4).clamp(362.0, 448.0),
                child: actions,
              ),
            ],
          );
        }
        return Column(
          children: [
            Expanded(child: content),
            if (docked)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight:
                      constraints.maxHeight *
                      (MediaQuery.textScalerOf(context).scale(1) >= 1.5
                          ? .68
                          : .61),
                ),
                child: actions,
              ),
          ],
        );
      },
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
          paused: s.isPaused,
          resuming: s.resumePreparation == ResumePreparation.sameSelection,
          hasApiSettings: hasTranslationApi(s.config),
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
      paused: workflow.paused,
      resuming: workflow.resuming,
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
          hasApiSettings: hasTranslationApi(s.config),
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
