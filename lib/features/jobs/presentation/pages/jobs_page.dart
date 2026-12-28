import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/book_budget_strings.dart';
import '../../../settings/application/settings_controller.dart';
import '../../../../shared/widgets/page_scaffold.dart';
import '../../application/jobs_provider.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/domain/models/translation_job.dart';
import '../../../translation/domain/models/translation_token_usage.dart';
import '../../../translation/presentation/widgets/book_token_budget_dialog.dart';
import '../../domain/models/job_summary.dart';
import '../jobs_strings.dart';
import '../widgets/editions_button.dart';
import '../widgets/job_filters.dart';
import '../widgets/job_row.dart';

class JobsPage extends ConsumerStatefulWidget {
  const JobsPage({super.key});

  @override
  ConsumerState<JobsPage> createState() => _JobsPageState();
}

class _JobsPageState extends ConsumerState<JobsPage> {
  final _search = TextEditingController();
  TranslationJobStatus? _status;
  bool _updatingHistory = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _resetFilters() {
    _search.clear();
    setState(() => _status = null);
  }

  Future<void> _confirmDelete(JobSummary job, AppStrings strings) async {
    final snapshot = ref
        .read(translationDashboardProvider)
        .jobHistory
        .where((entry) => entry.id == job.id)
        .firstOrNull;
    if (_updatingHistory || snapshot == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(strings.deleteJobTitle),
        content: Text('${snapshot.inputPath}\n\n${strings.deleteJobBody}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(strings.dialogCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(strings.dialogConfirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _updatingHistory) return;
    setState(() => _updatingHistory = true);
    final deleted = await ref
        .read(translationDashboardProvider.notifier)
        .deleteJobHistoryEntry(snapshot);
    if (!mounted) return;
    setState(() => _updatingHistory = false);
    if (!deleted) {
      final busy = ref.read(translationDashboardProvider).isRunActive;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            busy ? strings.deleteJobBlocked : strings.deleteJobFailed,
          ),
        ),
      );
    }
  }

  /// Clearing history is destructive and cannot be undone; ask first instead
  /// of wiping on a single tap.
  Future<void> _confirmClearHistory(
    BuildContext context,
    WidgetRef ref,
    AppStrings strings,
    TranslationDashboardController controller,
  ) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(strings.clearHistoryConfirmTitle),
        content: Text(strings.clearHistoryConfirmBody),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(strings.dialogCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(strings.dialogConfirm),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted && !_updatingHistory) {
      setState(() => _updatingHistory = true);
      final bool cleared = await controller.clearJobHistory();
      if (!mounted) return;
      setState(() => _updatingHistory = false);
      if (cleared) _resetFilters();
      if (!cleared && context.mounted) {
        // The controller logs to the dashboard, which this page never shows:
        // surface the reason here instead of leaving a silent no-op.
        final bool runActive = ref
            .read(translationDashboardProvider)
            .isRunActive;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              runActive
                  ? strings.clearBlockedByActiveRun
                  : strings.logClearHistoryFailed,
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final jobs = ref.watch(jobsProvider);
    final filtered = jobs
        .where((job) => job.matches(_search.text, _status))
        .toList(growable: false);
    final strings = ref.watch(appStringsProvider);
    final controller = ref.read(translationDashboardProvider.notifier);
    final String? previewJobId = ref.watch(
      translationDashboardProvider.select(
        (state) => state.inspectedChapters.isNotEmpty ? state.job?.id : null,
      ),
    );
    final outputBusy = ref.watch(
      translationDashboardProvider.select(
        (state) => state.isSaving || state.isSharing,
      ),
    );
    final bool canNavigateToPreview = GoRouter.maybeOf(context) != null;
    return PageScaffold(
      title: strings.jobsTitle,
      subtitle: strings.jobsSubtitle,
      scrollBody: false,
      actions: [
        const EditionsButton(),
        if (jobs.isNotEmpty)
          TextButton.icon(
            onPressed: _updatingHistory
                ? null
                : () => _confirmClearHistory(context, ref, strings, controller),
            icon: const Icon(Icons.clear_all_rounded, size: 18),
            label: Text(strings.clearHistory),
          ),
      ],
      child: jobs.isEmpty
          ? Center(
              child: Text(
                strings.noRecentJobs,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            )
          : Column(
              children: [
                JobFilters(
                  strings: strings,
                  search: _search,
                  status: _status,
                  onSearch: () => setState(() {}),
                  onStatus: (value) => setState(() => _status = value),
                ),
                Expanded(
                  child: _results(
                    filtered,
                    strings,
                    controller,
                    previewJobId,
                    canNavigateToPreview,
                    outputBusy,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _results(
    List<JobSummary> filtered,
    AppStrings strings,
    TranslationDashboardController controller,
    String? previewJobId,
    bool canNavigateToPreview,
    bool outputBusy,
  ) {
    return filtered.isEmpty
        ? Center(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(strings.noMatchingJobs),
                  TextButton(
                    onPressed: _resetFilters,
                    child: Text(strings.resetJobFilters),
                  ),
                ],
              ),
            ),
          )
        : ListView.separated(
            padding: const EdgeInsets.only(bottom: 28),
            itemCount: filtered.length,
            separatorBuilder: (_, _) => const Divider(),
            itemBuilder: (context, index) {
              final job = filtered[index];
              return JobRow(
                key: ValueKey(job.id),
                job: job,
                strings: strings,
                onDelete: _updatingHistory || outputBusy
                    ? null
                    : () => _confirmDelete(job, strings),
                onOpen: () async {
                  final error = await controller.openJobOutput(job.id);
                  if (error != null && context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text(error)));
                  }
                },
                onRetry: () async {
                  if (job.status == TranslationJobStatus.budgetPaused &&
                      job.apiUsage['batchBudgetPaused'] == true) {
                    // A session allowance cannot be restored from job history.
                    // Never raise the unrelated per-book cap for this case.
                    controller.batch.add([job.inputPath]);
                    GoRouter.maybeOf(context)?.go('/');
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          strings.isChinese
                              ? '请检查批量翻译中的队列上限和输出目录，再继续队列。'
                              : 'Review the queue limit and output folder under Batch translation before resuming.',
                        ),
                      ),
                    );
                    return;
                  }
                  if (job.status == TranslationJobStatus.budgetPaused) {
                    final settings = ref.read(settingsProvider.notifier);
                    final tokens = await askBookBudgetForResume(
                      context: context,
                      strings: strings,
                      currentBudget: ref.read(settingsProvider).maxBookTokens,
                      usage: TranslationTokenUsage(job.apiUsage),
                    );
                    if (tokens == null || !context.mounted) {
                      return;
                    }
                    if (!await settings.setMaxBookTokens(tokens)) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(strings.savedBookBudgetFailed),
                          ),
                        );
                      }
                      return;
                    }
                    if (!context.mounted) return;
                    GoRouter.maybeOf(context)?.go('/');
                  }
                  // History does not record consent to send book excerpts.
                  // Let the user request analysis after a local inspection.
                  if (job.isInspection &&
                      (job.status == TranslationJobStatus.cancelled ||
                          job.status == TranslationJobStatus.failed)) {
                    GoRouter.maybeOf(context)?.go('/');
                  }
                  await controller.retryJob(
                    job.id,
                    retryInspectionLocally: true,
                  );
                },
                onPreviewWarnings:
                    canNavigateToPreview && job.id == previewJobId
                    ? () => context.push('/preview?warnings=1&focus=block')
                    : null,
              );
            },
          );
  }
}
