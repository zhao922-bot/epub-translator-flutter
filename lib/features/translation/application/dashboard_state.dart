part of 'translation_dashboard_controller.dart';

class TranslationDashboardState {
  const TranslationDashboardState({
    required this.config,
    required this.inputPath,
    required this.outputDirectory,
    required this.job,
    required this.jobHistory,
    required this.runEstimate,
    required this.inspectedChapters,
    required this.logs,
    this.actionableError,
    this.styleProfile = TranslationStyleProfile.empty,
    this.styleProfileConfirmed = false,
    this.isGeneratingStyleProfile = false,
    // H2: mirrors of the controller's _isSaving/_isSharing re-entrancy
    // guards so the UI can disable the buttons while a save/share runs.
    this.isSaving = false,
    this.isSharing = false,
    // C-M6: bumped every time a permanently-denied storage permission is
    // reported; UI layers can listen and show a Snackbar with an
    // "open app settings" action.
    this.permissionNoticeId = 0,
    this.pendingReviewRetry = false,
    this.canPause = false,
    this.isPaused = false,
  });

  final TranslationConfig config;
  final String inputPath;
  final String outputDirectory;
  final TranslationJob? job;
  final List<TranslationJob> jobHistory;
  final TranslationRunEstimate? runEstimate;
  final List<InspectedChapter> inspectedChapters;
  final List<String> logs;
  final ActionableError? actionableError;
  final TranslationStyleProfile styleProfile;
  final bool styleProfileConfirmed;
  final bool isGeneratingStyleProfile;
  final bool isSaving;
  final bool isSharing;
  final int permissionNoticeId;

  /// One-shot consent while waiting for style confirmation on this inspection.
  final bool pendingReviewRetry;
  final bool canPause;
  final bool isPaused;

  bool get isRunActive {
    final TranslationJobStatus? status = job?.status;
    return status == TranslationJobStatus.queued ||
        status == TranslationJobStatus.running ||
        isGeneratingStyleProfile;
  }

  bool get hasStyleProfile => !styleProfile.isEmpty;

  /// When style profiles are enabled, translation should wait for confirmation.
  bool get requiresStyleProfileConfirmation =>
      config.styleProfileEnabled && !styleProfileConfirmed;

  factory TranslationDashboardState.initial() {
    return TranslationDashboardState(
      config: TranslationConfig.defaults(),
      inputPath: '',
      outputDirectory: '',
      job: null,
      jobHistory: const <TranslationJob>[],
      runEstimate: null,
      inspectedChapters: const <InspectedChapter>[],
      logs: const <String>[],
      actionableError: null,
      styleProfile: TranslationStyleProfile.empty,
      styleProfileConfirmed: false,
      isGeneratingStyleProfile: false,
    );
  }

  TranslationDashboardState copyWith({
    TranslationConfig? config,
    String? inputPath,
    String? outputDirectory,
    Object? job = _unset,
    List<TranslationJob>? jobHistory,
    Object? runEstimate = _unset,
    List<InspectedChapter>? inspectedChapters,
    List<String>? logs,
    Object? actionableError = _unset,
    Object? styleProfile = _unset,
    bool? styleProfileConfirmed,
    bool? isGeneratingStyleProfile,
    bool? isSaving,
    bool? isSharing,
    int? permissionNoticeId,
    bool? pendingReviewRetry,
    bool? canPause,
    bool? isPaused,
  }) {
    final nextJob = identical(job, _unset) ? this.job : job as TranslationJob?;
    final pausable =
        (canPause ?? this.canPause) &&
        nextJob != null &&
        _isTranslationRunPhase(nextJob.phase) &&
        (nextJob.status == TranslationJobStatus.queued ||
            nextJob.status == TranslationJobStatus.running);
    return TranslationDashboardState(
      canPause: pausable,
      isPaused: pausable && (isPaused ?? this.isPaused),
      pendingReviewRetry:
          (pendingReviewRetry ?? this.pendingReviewRetry) &&
          (job == _unset || identical(job, this.job)) &&
          (config == null || identical(config, this.config)) &&
          (inputPath == null || inputPath == this.inputPath) &&
          (inspectedChapters == null ||
              identical(inspectedChapters, this.inspectedChapters)),
      config: config ?? this.config,
      inputPath: inputPath ?? this.inputPath,
      outputDirectory: outputDirectory ?? this.outputDirectory,
      job: nextJob,
      jobHistory: jobHistory ?? this.jobHistory,
      runEstimate: identical(runEstimate, _unset)
          ? this.runEstimate
          : runEstimate as TranslationRunEstimate?,
      inspectedChapters: inspectedChapters ?? this.inspectedChapters,
      logs: logs == null ? this.logs : _trimLogs(logs),
      actionableError: identical(actionableError, _unset)
          ? this.actionableError
          : actionableError as ActionableError?,
      styleProfile: identical(styleProfile, _unset)
          ? this.styleProfile
          : styleProfile as TranslationStyleProfile,
      styleProfileConfirmed:
          styleProfileConfirmed ?? this.styleProfileConfirmed,
      isGeneratingStyleProfile:
          isGeneratingStyleProfile ?? this.isGeneratingStyleProfile,
      isSaving: isSaving ?? this.isSaving,
      isSharing: isSharing ?? this.isSharing,
      permissionNoticeId: permissionNoticeId ?? this.permissionNoticeId,
    );
  }

  static List<String> _trimLogs(List<String> logs) {
    if (logs.length <= _maxLogLines) {
      return logs;
    }
    return logs.sublist(logs.length - _maxLogLines);
  }
}

class _ResumeProgressHint {
  const _ResumeProgressHint({
    required this.inputPath,
    required this.completedBlocks,
    required this.totalBlocks,
    this.budgetPausedJob,
  });

  /// The book this hint belongs to. A hint must never apply to a different
  /// book: after `_retryJob` is stopped by the style-profile confirmation
  /// gate, a stale hint would otherwise linger and surface as a phantom
  /// resume point once the user inspects a new book whose selected block
  /// count happens to match [totalBlocks].
  final String inputPath;
  final int completedBlocks;
  final int totalBlocks;
  final TranslationJob? budgetPausedJob;
}
