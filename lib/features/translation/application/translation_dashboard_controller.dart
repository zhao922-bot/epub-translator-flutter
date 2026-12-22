import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:dio/dio.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as path;

import '../../../shared/localization/app_strings.dart';
import '../../../shared/localization/book_budget_strings.dart';
import '../../../shared/logging/app_logger.dart';
import '../../../shared/platform/android_service_bridge.dart';
import '../../../shared/platform/native_platform_bridge.dart';
import '../../../shared/platform/platform_utils.dart';
import '../../../shared/security/sensitive_text.dart';
import '../../settings/application/settings_controller.dart';
import '../domain/models/actionable_error.dart';
import '../domain/models/chapter_selection_preset.dart';
import '../domain/models/translation_config.dart';
import '../domain/models/inspected_chapter.dart';
import '../domain/models/inspection_result.dart';
import '../domain/models/translation_job.dart';
import '../domain/models/translation_run_estimate.dart';
import '../domain/models/translation_run_result.dart';
import '../domain/models/translation_style_profile.dart';
import '../domain/models/translation_token_usage.dart';
import '../domain/repositories/translation_repository.dart';
import '../domain/batch_budget.dart';
import '../domain/translation_pause.dart';
import '../infrastructure/edition_store.dart';
import '../infrastructure/epub/epub_chapter_translator.dart';
import '../infrastructure/epub/translation_api_client.dart'
    show TranslationBudgetPausedException;
import '../infrastructure/job_history_store.dart';
import '../infrastructure/session_path_store.dart';
import '../infrastructure/translation_cache_store.dart';
import '../infrastructure/repositories/epub_translation_repository.dart';
import 'dashboard_error_messages.dart';
import 'dashboard_estimate_memoizer.dart';
import 'dashboard_job_history_helper.dart';
import 'dashboard_progress_coalescer.dart';

part 'batch_queue.dart';

final translationRepositoryProvider = Provider<TranslationRepository>(
  (ref) => EpubTranslationRepository(
    cacheStore: ref.watch(translationCacheStoreProvider),
  ),
);

final jobHistoryStoreProvider = Provider<JobHistoryStore>(
  (ref) => JobHistoryStore(),
);

final sessionPathStoreProvider = Provider<SessionPathStore>(
  (ref) => SessionPathStore(),
);

final translationDashboardProvider =
    StateNotifierProvider<
      TranslationDashboardController,
      TranslationDashboardState
    >((ref) {
      final SettingsController settingsController = ref.read(
        settingsProvider.notifier,
      );
      final TranslationDashboardController controller =
          TranslationDashboardController(
            repository: ref.watch(translationRepositoryProvider),
            editionStore: const EditionStore(),
            historyStore: ref.watch(jobHistoryStoreProvider),
            pathStore: ref.watch(sessionPathStoreProvider),
            settingsReady: () => settingsController.ready,
          )..syncSettings(ref.read(settingsProvider));
      ref.listen<TranslationConfig>(settingsProvider, (
        TranslationConfig? _,
        TranslationConfig next,
      ) {
        controller.syncSettings(next);
      });
      return controller;
    });

const Object _unset = Object();
const int _maxLogLines = 400;

bool _isTranslationRunPhase(TranslationJobPhase phase) {
  return phase == TranslationJobPhase.translation ||
      phase == TranslationJobPhase.cacheRestoration;
}

int _confirmedProgressBlocks(TranslationJob job) {
  return job.phase == TranslationJobPhase.cacheRestoration
      ? job.cachedBlocks
      : job.completedBlocks;
}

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

class TranslationDashboardController
    extends StateNotifier<TranslationDashboardState> {
  TranslationDashboardController({
    required this.repository,
    this.historyStore,
    this.editionStore,
    this.pathStore,
    this.settingsReady,
    this.defaultOutputDirectoryResolver,
    this.epubPickerOverride,
    this.directoryPickerOverride,
    this.windowsPathObserverOverride,
  }) : super(TranslationDashboardState.initial()) {
    _initialJobHistoryLoad = _loadJobHistory();
    _loadSessionPaths();
    _checkPendingForegroundServiceTimeout();
  }

  final TranslationRepository repository;
  final EditionStore? editionStore;
  late final BatchQueue batch = BatchQueue._(this);
  TranslationDashboardState get _snapshot => state;

  Future<void> _protectImports() async {
    await _initialJobHistoryLoad;
    if (!mounted) return;
    await PlatformUtils.setProtectedImportPaths(
      {
        for (final job in state.jobHistory) job.inputPath,
        for (final entry in batch.entries) entry.input,
        if (state.inputPath.isNotEmpty) state.inputPath,
      }.toList(),
    );
  }

  final JobHistoryStore? historyStore;
  final SessionPathStore? pathStore;
  final Future<void> Function()? settingsReady;
  final Future<String> Function(String? inputPath)?
  defaultOutputDirectoryResolver;
  // Test seams: override the native file pickers so re-entrancy can be tested
  // without a real file dialog.
  final Future<String?> Function({
    void Function(WindowsPathNotice notice)? onWindowsNotice,
  })?
  epubPickerOverride;
  final Future<String?> Function({
    void Function(WindowsPathNotice notice)? onWindowsNotice,
  })?
  directoryPickerOverride;
  // Test seam: overrides the Windows path observation (long-path / OneDrive
  // notices) for drag-drop / manual-entry paths so the wiring can be tested
  // off Windows, where [PlatformUtils.isWindows] is false.
  final Future<void> Function(String path)? windowsPathObserverOverride;
  bool _cancelRequested = false;
  TranslationPause? _pause;
  int _coalescedRunGeneration = 0;
  String _coalescedRunInputPath = '';
  late final DashboardProgressCoalescer _progressCoalescer =
      DashboardProgressCoalescer(onFlush: _applyCoalescedProgress);

  void _applyCoalescedProgress(
    TranslationJob progressJob,
    List<String> newLogs,
    bool isTranslationRun,
  ) {
    if (!mounted || _cancelRequested) {
      return;
    }
    if (isTranslationRun) {
      if (_isStaleTranslationRun(
        _coalescedRunGeneration,
        _coalescedRunInputPath,
      )) {
        return;
      }
      state = state.copyWith(
        job: progressJob,
        jobHistory: _jobHistoryWith(progressJob, persist: false),
        runEstimate: _buildEstimate(job: progressJob),
        logs: newLogs.isEmpty
            ? state.logs
            : <String>[...state.logs, ...newLogs],
      );
      _updateTranslationForegroundService(progressJob);
      _persistProgressHistoryIfDue();
      return;
    }
    state = state.copyWith(
      job: progressJob,
      logs: newLogs.isEmpty ? state.logs : <String>[...state.logs, ...newLogs],
    );
  }

  int _cancellationRevision = 0;
  // P1-#3: translation-run generation for progress callbacks. The previous
  // run's wind-down (terminal emits, checkpoint saves) can outlive the run:
  // once its terminal job lands, a new run may start while the old task
  // still awaits saveJobState, and its late emits must not overwrite the
  // new run's state. Bumped on every run launch; onProgress ignores
  // callbacks captured under an older generation.
  // P2-02: also bumped on accepted input changes (setInputPath /
  // _acceptInputPath) and new inspections. Late progress, terminal results
  // and failures must not replace the new input or inspection state.
  int _translationRunGeneration = 0;
  // Synchronous re-entrancy guards: checked and set before the first await so
  // a rapid double-tap cannot start two overlapping async flows.
  bool _styleProfileInFlight = false;
  bool _isRetrying = false;
  // Style-profile field names the user edited while a generation was in
  // flight. Generation completing must not silently discard those edits
  // (the completion copyWith would otherwise overwrite the whole profile),
  // so the edited fields are merged back over the generated result.
  final Set<String> _styleFieldsEditedDuringGeneration = <String>{};
  // WinForms dialogs have no owner window and may open behind the app, so a
  // user who thinks nothing happened can double-tap the picker buttons.
  // Without this guard two PowerShell + two modal dialogs stack up and the
  // later-finishing one silently overwrites the earlier choice.
  bool _isPicking = false;
  // H2: save/share re-entrancy guards, checked and set before the first
  // await so a rapid double-tap cannot produce duplicate files. Mirrored
  // into state.isSaving/isSharing so the UI can disable the buttons; works
  // together with the native in-flight guard (Track B).
  bool _isSaving = false;
  bool _isSharing = false;
  // C-M7: last values pushed to the Android foreground-service
  // notification; used to throttle updates (every 5% or on chapter change).
  int _lastFgServicePercent = -1;
  String? _lastFgServiceChapter;
  // C-M7: opaque token identifying the current foreground-service run;
  // passed to start/update so the native side never applies one run's
  // stashed notification updates to another run.
  String _fgServiceRunId = '';
  bool _foregroundServiceActive = false;
  // API key in effect when the current/last run started, used for error
  // redaction even if the user changes the key mid-run.
  String? _runApiKey;
  // Monotonic suffix so two jobs created within the same millisecond still get
  // distinct ids.
  int _jobIdSequence = 0;
  Stopwatch? _translationStopwatch;
  Future<void> _pendingHistorySave = Future<void>.value();
  ({String inputPath, String outputDirectory})? _pendingSessionPaths;
  bool _isSavingSessionPaths = false;
  late final Future<void> _initialJobHistoryLoad;
  int _sessionPathRevision = 0;
  int _inputPathRevision = 0;
  int _historyClearRevision = 0;
  // Milliseconds-since-epoch of the newest clear tombstone this instance has
  // seen. Guards against a second app instance resurrecting cleared history
  // entries through its periodic persistence (see _persistJobHistory).
  int _lastSeenHistoryClearedAt = 0;
  // Tombstone of our own in-flight [clearJobHistory]. While set, the file
  // may still hold pre-clear entries (our clear's save hasn't landed yet),
  // so [debugPersistJobHistoryNow] saves verbatim instead of merging — a
  // merge would resurrect exactly what we just cleared. Set synchronously
  // before the first await in [clearJobHistory], reset once the clear's
  // save has landed.
  int _ownClearTombstoneMs = 0;
  // Microsecond deletion watermark of our own in-flight [clearJobHistory],
  // paired with [_ownClearTombstoneMs]. Ordinary saves queued across the
  // clear re-apply the "keep jobs newer than the watermark" rule instead
  // of writing memory verbatim, so a job another instance appended after
  // our clear began is not discarded. Reset together with the tombstone.
  int _ownClearWatermarkUs = 0;
  // Monotonic microsecond logical clock backing the clear deletion
  // watermark. Raised above every runStartedAt observed by this instance
  // (see [_noteObservedRunStartedAtUs]) and above its own previous value,
  // so a system-clock rollback cannot make a clear report success while
  // leaving pre-rollback records behind.
  int _historyClearWatermarkUs = 0;
  // Largest runStartedAt (microseconds; ID-derived wall-ms * 1000 for
  // inspection-phase jobs whose runStartedAt is 0) ever observed by this
  // instance. Feeds [_historyClearWatermarkUs].
  int _maxObservedRunStartedAtUs = 0;

  /// Records a job's timestamp for the clear watermark. Inspection-phase
  /// jobs carry runStartedAt == 0; their creation wall-time (ms) is encoded
  /// in the ID prefix (`<ms>-<seq>` from [_newJobId]).
  void _noteObservedRunStartedAtUs(TranslationJob job) {
    int timestampUs = job.runStartedAt;
    if (timestampUs <= 0) {
      timestampUs = (int.tryParse(job.id.split('-').first) ?? 0) * 1000;
    }
    if (timestampUs > _maxObservedRunStartedAtUs) {
      _maxObservedRunStartedAtUs = timestampUs;
    }
  }

  /// True when [job] was created after the clear with deletion watermark
  /// [clearWatermarkUs] and must survive it. Jobs with runStartedAt == 0
  /// are inspection-phase records, not legacy rows: their ID prefix carries
  /// the creation time, so a freshly inspected book is not deleted by
  /// another instance's clear.
  static bool _isJobNewerThanClearUs(TranslationJob job, int clearWatermarkUs) {
    if (job.runStartedAt > 0) {
      return job.runStartedAt > clearWatermarkUs;
    }
    final int createdMs = int.tryParse(job.id.split('-').first) ?? 0;
    return createdMs * 1000 > clearWatermarkUs;
  }

  /// Test-only: the clear-watermark predicate behind [clearJobHistory].
  @visibleForTesting
  static bool isJobNewerThanClearUsForTest(
    TranslationJob job,
    int clearWatermarkUs,
  ) => _isJobNewerThanClearUs(job, clearWatermarkUs);

  /// Test-only: the history merge + newest-first sort behind persistence.
  @visibleForTesting
  static List<TranslationJob> mergeHistorySnapshotsForTest(
    List<TranslationJob> memoryJobs,
    List<TranslationJob> fileJobs,
  ) => DashboardJobHistoryHelper.mergeHistorySnapshots(memoryJobs, fileJobs);
  _ResumeProgressHint? _pendingResumeProgressHint;
  String? _activeTranslationHistoryJobId;
  int _activeTranslationRunStartedAt = 0;
  int _activeTranslationRecordRevision = 0;
  String _activeTranslationOutputDirectory = '';
  List<String>? _activeTranslationChapterPaths;
  DateTime? _lastProgressHistoryPersistAt;

  @override
  void dispose() {
    batch.dispose();
    final activeJob = state.job;
    final shouldCancel = state.isRunActive || state.isGeneratingStyleProfile;
    _cancelRequested = true;
    _pause?.cancel();
    _progressCoalescer.clear();
    if (shouldCancel && activeJob != null) {
      unawaited(
        Future<void>.sync(() => repository.cancelJob(activeJob.id)).catchError((
          Object error,
        ) {
          AppLogger.warn(
            'Cancel during disposal failed (${error.runtimeType}).',
            tag: 'dashboard',
          );
        }),
      );
    }
    _translationStopwatch?.stop();
    _stopTranslationForegroundService();
    super.dispose();
  }

  AppStrings get _s => AppStrings(state.config.uiLanguage);

  Future<String> _defaultOutputDirectory(String? inputPath) =>
      (defaultOutputDirectoryResolver ?? PlatformUtils.defaultOutputDirectory)(
        inputPath,
      );

  Future<String?> _tryDefaultOutputDirectory(
    String? inputPath, {
    bool Function()? isCurrent,
  }) async {
    try {
      return await _defaultOutputDirectory(inputPath);
    } catch (error) {
      if (mounted && (isCurrent?.call() ?? true)) {
        state = state.copyWith(
          logs: <String>[
            ...state.logs,
            _pickErrorLog(error, _s.logCouldNotSelectDirectory),
          ],
        );
      }
      return null;
    }
  }

  Future<bool> _waitForSettingsReady() async {
    final Future<void> Function()? wait = settingsReady;
    if (wait != null) {
      await wait();
    }
    return mounted && batch._allowed;
  }

  Future<void> pickInputPath() async {
    if (_isPicking) {
      // A picker dialog is already open (possibly behind the app window, as
      // the WinForms dialogs have no owner): ignore the duplicate tap
      // instead of stacking a second dialog whose later result would
      // silently overwrite the first choice.
      return;
    }
    if (_logIfRunActive(_s.logSelectAfterRun)) {
      return;
    }
    _isPicking = true;
    try {
      await _pickInputPathGuarded();
    } finally {
      _isPicking = false;
    }
  }

  Future<void> _pickInputPathGuarded() async {
    // Windows path observations (dialog opened / long path / OneDrive) are
    // fired by the bridge; dialogOpened is time-sensitive so it is logged
    // immediately, the path-dependent ones after a path is chosen.
    final List<WindowsPathNotice> pendingNotices = <WindowsPathNotice>[];
    String? selectedPath;
    try {
      // Wait for the initial history load before syncing: syncing an empty
      // list on a cold start would tell the native side that nothing is
      // referenced and let its 7-day sweep delete a source file a history
      // entry may still retry.
      await _protectImports();
      if (!mounted) return;
      // Guard against the native side never responding (e.g. the Android
      // activity was destroyed while the picker was open): treat it like a
      // cancelled pick instead of hanging forever.
      selectedPath = await (epubPickerOverride ?? PlatformUtils.pickEpubFile)(
        onWindowsNotice: (WindowsPathNotice notice) {
          if (!mounted) return;
          if (notice == WindowsPathNotice.dialogOpened) {
            _logWindowsPathNotice(notice, null);
          } else {
            pendingNotices.add(notice);
          }
        },
      ).timeout(const Duration(minutes: 5), onTimeout: () => null);
    } catch (error) {
      if (!mounted) return;
      state = state.copyWith(
        logs: <String>[
          ...state.logs,
          _pickErrorLog(error, _s.logCouldNotSelectEpub),
        ],
      );
      return;
    }
    if (!mounted || selectedPath == null || selectedPath.isEmpty) {
      return;
    }
    for (final WindowsPathNotice notice in pendingNotices) {
      _logWindowsPathNotice(notice, selectedPath);
    }
    await _acceptInputPath(
      selectedPath,
      dropped: false,
      skipWindowsNotices: true,
    );
  }

  /// Returns true when an EPUB path was accepted into state.
  Future<bool> importDroppedEpubPath(String droppedPath) async {
    if (_logIfRunActive(_s.logDropAfterRun)) {
      return false;
    }
    // Unlike the picker dialogs (whose notices the bridge already fired),
    // drag-drop bypasses the observation hook, so run it here.
    return _acceptInputPath(droppedPath, dropped: true);
  }

  Future<void> pickOutputDirectory() async {
    if (_isPicking) {
      // Same guard as pickInputPath: never stack two native dialogs.
      return;
    }
    if (_logIfRunActive(_s.logChangeOutputAfterRun)) {
      return;
    }
    _isPicking = true;
    try {
      await _pickOutputDirectoryGuarded();
    } finally {
      _isPicking = false;
    }
  }

  Future<void> _pickOutputDirectoryGuarded() async {
    if (!PlatformUtils.supportsDirectoryPicker) {
      _sessionPathRevision += 1;
      final String? outputDirectory = await _tryDefaultOutputDirectory(
        state.inputPath,
      );
      if (!mounted ||
          outputDirectory == null ||
          _logIfRunActive(_s.logChangeOutputAfterRun)) {
        return;
      }
      state = state.copyWith(
        outputDirectory: outputDirectory,
        logs: <String>[...state.logs, _s.logAndroidOutputDir(outputDirectory)],
      );
      // The fallback is a user-selected session destination too: changing only
      // UI state would restore the previous directory on the next launch.
      // Use the same coalesced, fire-and-forget write as manual entry.
      _persistSessionPaths(
        inputPath: state.inputPath,
        outputDirectory: outputDirectory,
      );
      return;
    }

    String? selectedDirectory;
    final List<WindowsPathNotice> pendingNotices = <WindowsPathNotice>[];
    try {
      // Same guard as pickInputPath: never let a hanging or crashing native
      // dialog take down the UI or hang forever.
      selectedDirectory =
          await (directoryPickerOverride ?? PlatformUtils.pickDirectory)(
            onWindowsNotice: (WindowsPathNotice notice) {
              if (!mounted) return;
              if (notice == WindowsPathNotice.dialogOpened) {
                _logWindowsPathNotice(notice, null);
              } else {
                pendingNotices.add(notice);
              }
            },
          ).timeout(const Duration(minutes: 5), onTimeout: () => null);
    } catch (error) {
      if (!mounted) return;
      state = state.copyWith(
        logs: <String>[
          ...state.logs,
          _pickErrorLog(error, _s.logCouldNotSelectDirectory),
        ],
      );
      return;
    }
    if (!mounted || selectedDirectory == null || selectedDirectory.isEmpty) {
      return;
    }
    if (_logIfRunActive(_s.logChangeOutputAfterRun)) return;
    for (final WindowsPathNotice notice in pendingNotices) {
      _logWindowsPathNotice(notice, selectedDirectory);
    }
    _sessionPathRevision += 1;
    state = state.copyWith(
      outputDirectory: selectedDirectory,
      logs: <String>[...state.logs, _s.logSelectedOutput(selectedDirectory)],
    );
    // Picker and manual entry must remember the same session paths; otherwise
    // a successful native selection disappears as soon as the app restarts.
    _persistSessionPaths(
      inputPath: state.inputPath,
      outputDirectory: selectedDirectory,
    );
  }

  void setInputPath(String value) {
    if (!mounted) return;
    if (_logIfRunActive(_s.logInputLocked)) return;
    // NOTE: no extension validation here — this receives intermediate values
    // while the user is still typing (see 'rapid manual edits coalesce queued
    // session writes'); rejecting them would break incremental entry and
    // fight the widget's blur-commit tracking. Validation happens at the
    // action boundary in startInspection.
    _sessionPathRevision += 1;
    _inputPathRevision += 1;
    // P2-02: invalidate the finishing run and stop its service here, since
    // its stale finally will no longer stop the foreground service.
    ++_translationRunGeneration;
    _progressCoalescer.clear();
    // Release the old context before publishing the new input; a stale
    // result must not later clear history or timing owned by a newer run.
    _clearActiveTranslationHistory();
    _translationStopwatch?.stop();
    _translationStopwatch = null;
    _stopTranslationForegroundService(allowBatchKeepAlive: true);
    // A new input abandons any in-flight style generation and its profile:
    // drop the edit markers too, or the next merge would overlay fields from
    // the discarded profile.
    _styleFieldsEditedDuringGeneration.clear();
    // Clearing state.inspectedChapters alone does not release the old book:
    // the identity-memoization key still strongly owns every originalHtml.
    // Drop all static estimate inputs/results now, even if no new inspection
    // follows, so a manual input change can release the entire source text.
    _estimateMemoizer.reset();
    state = state.copyWith(
      inputPath: value,
      job: null,
      runEstimate: null,
      inspectedChapters: const <InspectedChapter>[],
      styleProfile: TranslationStyleProfile.empty,
      styleProfileConfirmed: false,
      isGeneratingStyleProfile: false,
      actionableError: null,
    );
    _persistSessionPaths(
      inputPath: state.inputPath,
      outputDirectory: state.outputDirectory,
    );
    // Manual entry bypasses the picker dialogs: fire the Windows path
    // observations here. Fire-and-forget: the observation never throws and
    // only appends log lines.
    unawaited(_observeWindowsPathIfNeeded(value));
  }

  Future<bool> _acceptInputPath(
    String value, {
    required bool dropped,
    // The picker dialogs already fired the bridge's path observations; the
    // drag-drop and manual-entry paths did not, so they run them here.
    bool skipWindowsNotices = false,
  }) async {
    if (!mounted) return false;
    final String normalizedPath = value.trim();
    if (normalizedPath.isEmpty) {
      return false;
    }
    if (path.extension(normalizedPath).toLowerCase() != '.epub') {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logChooseEpubFile],
      );
      return false;
    }

    _sessionPathRevision += 1;
    final int inputPathRevision = ++_inputPathRevision;
    final String? inferredOutput = state.outputDirectory.isEmpty
        ? await _tryDefaultOutputDirectory(
            normalizedPath,
            isCurrent: () => inputPathRevision == _inputPathRevision,
          )
        : state.outputDirectory;
    if (!mounted ||
        inferredOutput == null ||
        inputPathRevision != _inputPathRevision) {
      return false;
    }
    if (_logIfRunActive(dropped ? _s.logDropAfterRun : _s.logSelectAfterRun)) {
      return false;
    }
    // P2-02: only accepted inputs invalidate the finishing run; a rejected
    // pick can bump the input revision while a run is still active. Stop
    // its service here because the stale finally will skip cleanup.
    ++_translationRunGeneration;
    _progressCoalescer.clear();
    _clearActiveTranslationHistory();
    _translationStopwatch?.stop();
    _translationStopwatch = null;
    _stopTranslationForegroundService();
    final String outputDirectory = state.outputDirectory.isEmpty
        ? inferredOutput
        : state.outputDirectory;
    final String base = path.basename(normalizedPath);
    // Same as setInputPath: a newly picked/dropped book discards the profile
    // and any in-flight generation, so the edit markers go too.
    _styleFieldsEditedDuringGeneration.clear();
    // Pick/drop must release the same strong chapter-list reference as manual
    // entry; waiting for the next estimate retains the previous whole book.
    _estimateMemoizer.reset();
    state = state.copyWith(
      inputPath: normalizedPath,
      outputDirectory: outputDirectory,
      job: null,
      runEstimate: null,
      inspectedChapters: const <InspectedChapter>[],
      styleProfile: TranslationStyleProfile.empty,
      styleProfileConfirmed: false,
      isGeneratingStyleProfile: false,
      actionableError: null,
      logs: <String>[
        ...state.logs,
        dropped ? _s.logDroppedEpub(base) : _s.logSelectedEpub(base),
      ],
    );
    _persistSessionPaths(
      inputPath: normalizedPath,
      outputDirectory: outputDirectory,
    );
    if (!skipWindowsNotices) {
      await _observeWindowsPathIfNeeded(normalizedPath);
    }
    return true;
  }

  /// Fires the Windows path observations (long-path-without-policy, OneDrive)
  /// for a path that bypassed the picker dialogs (drag-drop / manual entry).
  /// Best-effort: never throws, and never fires twice for picker flows (the
  /// bridge already observed those via [skipWindowsNotices]).
  Future<void> _observeWindowsPathIfNeeded(String path) async {
    final Future<void> Function(String path)? observerOverride =
        windowsPathObserverOverride;
    if (observerOverride != null) {
      // Test seam: exercised off Windows; the production filtering
      // (dialogOpened / mounted) is irrelevant for the observation itself.
      await observerOverride(path);
      return;
    }
    if (!PlatformUtils.isWindows) {
      return;
    }
    await NativePlatformBridge.observeWindowsPath(path, (
      WindowsPathNotice notice,
    ) {
      if (!mounted || notice == WindowsPathNotice.dialogOpened) {
        return;
      }
      _logWindowsPathNotice(notice, path);
    });
  }

  void setOutputDirectory(String value) {
    if (!mounted) return;
    if (state.isRunActive) {
      state = state.copyWith(logs: <String>[...state.logs, _s.logOutputLocked]);
      return;
    }
    _sessionPathRevision += 1;
    state = state.copyWith(outputDirectory: value);
    _persistSessionPaths(
      inputPath: state.inputPath,
      outputDirectory: state.outputDirectory,
    );
    // Manual entry bypasses the picker dialog: fire the Windows path
    // observations here (fire-and-forget; never throws).
    unawaited(_observeWindowsPathIfNeeded(value));
  }

  void setTargetLanguage(String value) {
    if (state.isRunActive) {
      return;
    }
    state = state.copyWith(
      config: state.config.copyWith(targetLanguage: value),
    );
  }

  void setBilingual(bool value) {
    if (state.isRunActive) {
      return;
    }
    state = state.copyWith(config: state.config.copyWith(bilingual: value));
  }

  TranslationJob _resumeInspectionPausedJob(
    TranslationJob paused, {
    required int maxBookTokens,
  }) => paused.copyWith(
    status: TranslationJobStatus.inspected,
    runStartedAt: max(
      DateTime.now().microsecondsSinceEpoch,
      paused.runStartedAt + 1,
    ),
    recordRevision: 0,
    apiUsage: {...paused.apiUsage, 'maxBookTokens': maxBookTokens}
      ..remove('nextRequestEstimatedTokens'),
  );

  void syncSettings(TranslationConfig settingsConfig) {
    // Both providers use the same immutable config. Carry the entire settings
    // snapshot into each new run so new fields and cleared values survive.
    final bool requireProfileConfirmation =
        !state.config.styleProfileEnabled &&
        settingsConfig.styleProfileEnabled &&
        state.inspectedChapters.isNotEmpty &&
        state.styleProfile.isEmpty;
    final bool styleDisabled =
        state.config.styleProfileEnabled && !settingsConfig.styleProfileEnabled;
    final TranslationJob? currentJob = state.job;
    final TranslationJob? unblockedJob =
        styleDisabled &&
            currentJob != null &&
            currentJob.isBudgetPaused &&
            currentJob.phase == TranslationJobPhase.inspection
        ? _resumeInspectionPausedJob(
            currentJob,
            maxBookTokens: settingsConfig.maxBookTokens,
          )
        : null;
    state = state.copyWith(
      config: settingsConfig,
      job: unblockedJob ?? state.job,
      jobHistory: unblockedJob != null
          ? _jobHistoryWith(unblockedJob)
          : state.jobHistory,
      styleProfileConfirmed: requireProfileConfirmation
          ? false
          : styleDisabled && state.inspectedChapters.isNotEmpty
          ? true
          : state.styleProfileConfirmed,
      runEstimate: state.inspectedChapters.isEmpty
          ? state.runEstimate
          : _buildEstimate(
              config: settingsConfig,
              job: unblockedJob ?? state.job,
            ),
    );
  }

  void toggleChapterInclusion(String chapterPath, bool includeInTranslation) {
    if (state.isRunActive) {
      return;
    }
    final List<InspectedChapter> nextChapters = state.inspectedChapters
        .map(
          (InspectedChapter chapter) => chapter.path == chapterPath
              ? chapter.copyWith(
                  includeInTranslation:
                      chapter.blocks.isNotEmpty && includeInTranslation,
                )
              : chapter,
        )
        .toList();
    state = state.copyWith(
      inspectedChapters: nextChapters,
      runEstimate: _buildEstimate(chapters: nextChapters),
    );
  }

  void resetChapterSelection() {
    applyChapterSelectionPreset(ChapterSelectionPreset.recommended);
  }

  void applyChapterSelectionPreset(ChapterSelectionPreset preset) {
    if (state.isRunActive || state.inspectedChapters.isEmpty) {
      return;
    }
    final List<InspectedChapter> nextChapters = preset.apply(
      state.inspectedChapters,
    );
    state = state.copyWith(
      inspectedChapters: nextChapters,
      runEstimate: _buildEstimate(chapters: nextChapters),
      logs: <String>[...state.logs, _s.logAppliedPreset(preset.name)],
    );
  }

  void clearActionableError() {
    state = state.copyWith(actionableError: null);
  }

  Future<void> generateStyleProfile() async {
    if (_styleProfileInFlight) {
      return;
    }
    _styleProfileInFlight = true;
    try {
      if (batch.waitingForStyle) {
        await batch._budget.run(_generateStyleProfile);
        if (mounted &&
            batch._next != null &&
            (batch._budget.refused || state.job?.isBudgetPaused == true)) {
          batch._budgetBlocked(batch._next!);
        }
      } else {
        await _generateStyleProfile();
      }
    } finally {
      _styleProfileInFlight = false;
    }
  }

  Future<void> _generateStyleProfile() async {
    if (!await _waitForSettingsReady()) {
      return;
    }
    if (!state.config.styleProfileEnabled) {
      state = state.copyWith(
        styleProfile: TranslationStyleProfile.empty,
        styleProfileConfirmed: true,
        isGeneratingStyleProfile: false,
        logs: <String>[...state.logs, _s.logStyleProfileDisabled],
      );
      return;
    }
    if (state.inspectedChapters.isEmpty) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logInspectBeforeStyleProfile],
      );
      return;
    }
    if (state.isRunActive && !state.isGeneratingStyleProfile) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logRunAlreadyActiveGeneric],
      );
      return;
    }

    _cancelRequested = false;
    _runApiKey = state.config.apiKey;
    // Do NOT clear _styleFieldsEditedDuringGeneration here: edits made during
    // a previous generation that was cancelled/failed are still live in
    // state.styleProfile and must survive into the next generation's merge.
    // The set is cleared after a successful merge, and at every wholesale
    // profile reset (new input path, new inspection, retry).
    state = state.copyWith(
      isGeneratingStyleProfile: true,
      styleProfileConfirmed: false,
      actionableError: null,
      logs: <String>[...state.logs, _s.logGeneratingStyleProfile],
    );

    try {
      final TranslationStyleProfile profile = await repository
          .generateStyleProfile(
            config: state.config,
            chapters: state.inspectedChapters,
            isCancelled: () => _cancelRequested,
          );
      if (!mounted) return;
      if (_cancelRequested) {
        state = state.copyWith(isGeneratingStyleProfile: false);
        return;
      }
      final paused = state.job;
      if (paused?.isBudgetPaused == true &&
          paused!.phase == TranslationJobPhase.inspection) {
        final resumed = _resumeInspectionPausedJob(
          paused,
          maxBookTokens: state.config.maxBookTokens,
        );
        state = state.copyWith(
          job: resumed,
          jobHistory: _jobHistoryWith(resumed),
        );
      }
      if (profile.isEmpty) {
        // In single-book mode an empty profile means generic style: auto-confirm it
        // (restores the pre-v1.6.7 semantics). The v1.6.7 "empty sampling
        // must not overwrite" fix is unaffected because this early-return
        // never merges anything into state.styleProfile. A cancelled
        // generation never reaches this branch (checked above).
        state = state.copyWith(
          isGeneratingStyleProfile: false,
          // A queue always waits for a decision before starting paid text.
          styleProfileConfirmed: BatchBudget.current == null,
          logs: <String>[...state.logs, _s.logStyleProfileEmpty],
        );
        return;
      }
      // The user may have hand-edited fields while the generation was in
      // flight (the card stays editable). Keep those edits: take the
      // generated profile as the base and overlay the user-touched fields
      // from the pre-completion profile, which holds the live edits.
      final TranslationStyleProfile userEdited = state.styleProfile;
      final Set<String> edited = _styleFieldsEditedDuringGeneration;
      final TranslationStyleProfile merged = edited.isEmpty
          ? profile
          : profile.copyWith(
              primaryGenre: edited.contains('primaryGenre')
                  ? userEdited.primaryGenre
                  : null,
              secondaryGenres: edited.contains('secondaryGenres')
                  ? userEdited.secondaryGenres
                  : null,
              tone: edited.contains('tone') ? userEdited.tone : null,
              sentenceStyle: edited.contains('sentenceStyle')
                  ? userEdited.sentenceStyle
                  : null,
              translationConstraints: edited.contains('translationConstraints')
                  ? userEdited.translationConstraints
                  : null,
              avoid: edited.contains('avoid') ? userEdited.avoid : null,
              confidence: edited.contains('confidence')
                  ? userEdited.confidence
                  : null,
            );
      _styleFieldsEditedDuringGeneration.clear();
      state = state.copyWith(
        styleProfile: merged,
        styleProfileConfirmed: false,
        isGeneratingStyleProfile: false,
        logs: <String>[
          ...state.logs,
          merged.isEmpty
              ? _s.logStyleProfileEmpty
              : _s.logStyleProfileReady(merged.summaryLabel),
        ],
      );
    } catch (error) {
      if (!mounted) return;
      if (error is TranslationCancelledException ||
          (error is DioException && error.type == DioExceptionType.cancel)) {
        state = state.copyWith(isGeneratingStyleProfile: false);
        return;
      }
      final job = state.job;
      if (error is TranslationBudgetPausedException && job != null) {
        final paused = job.hasExportableEpub
            ? job.copyWith(
                id: _newJobId(),
                status: TranslationJobStatus.budgetPaused,
                phase: TranslationJobPhase.inspection,
                outputPath: '',
                qualityReportPath: null,
                progress: 0,
                completedFiles: 0,
                completedBlocks: 0,
                elapsedMilliseconds: 0,
                degradedBlockCount: 0,
                apiDegradedBlocks: 0,
                reviewSuggestionCount: 0,
                consistencyWarningCount: 0,
                unreviewedBlockCount: 0,
                apiUsage: error.apiUsage,
                currentChapter: null,
                currentBlock: null,
                errorMessage: null,
                selectedChapterPaths: [
                  for (final chapter in state.inspectedChapters)
                    if (chapter.includeInTranslation) chapter.path,
                ],
              )
            : job.copyWith(
                status: TranslationJobStatus.budgetPaused,
                phase: TranslationJobPhase.inspection,
                outputPath: '',
                apiUsage: error.apiUsage,
                currentChapter: null,
                currentBlock: null,
                errorMessage: null,
                selectedChapterPaths: [
                  for (final chapter in state.inspectedChapters)
                    if (chapter.includeInTranslation) chapter.path,
                ],
              );
        state = state.copyWith(
          job: paused,
          jobHistory: _jobHistoryWith(paused),
          runEstimate: _buildEstimate(job: paused),
          isGeneratingStyleProfile: false,
          logs: [...state.logs, _s.budgetPaused],
        );
        return;
      }
      final String safeError = _safeErrorText(error);
      AppLogger.error(
        'Style profile generation failed',
        tag: 'dashboard',
        error: safeError,
      );
      state = state.copyWith(
        isGeneratingStyleProfile: false,
        styleProfileConfirmed: false,
        logs: <String>[...state.logs, _s.logStyleProfileFailed(safeError)],
      );
    }
  }

  void updateStyleProfile(TranslationStyleProfile profile) {
    if (state.isRunActive && !state.isGeneratingStyleProfile) {
      return;
    }
    // A whole-profile replacement during generation is a manual edit too:
    // mark every field so the in-flight generation result cannot clobber it
    // on completion (see _generateStyleProfile).
    if (state.isGeneratingStyleProfile) {
      _styleFieldsEditedDuringGeneration.addAll(const <String>{
        'primaryGenre',
        'secondaryGenres',
        'tone',
        'sentenceStyle',
        'translationConstraints',
        'avoid',
        'confidence',
      });
    }
    state = state.copyWith(styleProfile: profile, styleProfileConfirmed: false);
  }

  void setStyleProfileField({
    String? primaryGenre,
    String? secondaryGenresCsv,
    String? tone,
    String? sentenceStyle,
    String? constraintsText,
    String? avoidText,
    TranslationStyleConfidence? confidence,
  }) {
    if (state.isRunActive && !state.isGeneratingStyleProfile) {
      return;
    }
    // Manual edits are allowed while a generation is in flight; remember
    // which fields were touched so the generation result doesn't silently
    // discard them on completion (see _generateStyleProfile).
    if (state.isGeneratingStyleProfile) {
      if (primaryGenre != null) {
        _styleFieldsEditedDuringGeneration.add('primaryGenre');
      }
      if (secondaryGenresCsv != null) {
        _styleFieldsEditedDuringGeneration.add('secondaryGenres');
      }
      if (tone != null) _styleFieldsEditedDuringGeneration.add('tone');
      if (sentenceStyle != null) {
        _styleFieldsEditedDuringGeneration.add('sentenceStyle');
      }
      if (constraintsText != null) {
        _styleFieldsEditedDuringGeneration.add('translationConstraints');
      }
      if (avoidText != null) _styleFieldsEditedDuringGeneration.add('avoid');
      if (confidence != null) {
        _styleFieldsEditedDuringGeneration.add('confidence');
      }
    }
    final TranslationStyleProfile current = state.styleProfile;
    final List<String> secondary = secondaryGenresCsv == null
        ? current.secondaryGenres
        : secondaryGenresCsv
              .split(RegExp(r'[,;\n]'))
              .map((String part) => part.trim())
              .where((String part) => part.isNotEmpty)
              .toList(growable: false);
    final List<String> constraints = constraintsText == null
        ? current.translationConstraints
        : constraintsText
              .split('\n')
              .map((String part) => part.trim())
              .where((String part) => part.isNotEmpty)
              .toList(growable: false);
    final List<String> avoid = avoidText == null
        ? current.avoid
        : avoidText
              .split('\n')
              .map((String part) => part.trim())
              .where((String part) => part.isNotEmpty)
              .toList(growable: false);
    state = state.copyWith(
      styleProfile: current.copyWith(
        primaryGenre: primaryGenre,
        secondaryGenres: secondary,
        tone: tone,
        sentenceStyle: sentenceStyle,
        translationConstraints: constraints,
        avoid: avoid,
        confidence: confidence,
      ),
      styleProfileConfirmed: false,
    );
  }

  void confirmStyleProfile() {
    if (state.isRunActive && !state.isGeneratingStyleProfile) {
      return;
    }
    final TranslationJob? paused = state.job;
    final TranslationJob? resumedJob =
        paused != null &&
            paused.isBudgetPaused &&
            paused.phase == TranslationJobPhase.inspection
        ? _resumeInspectionPausedJob(
            paused,
            maxBookTokens: state.config.maxBookTokens,
          )
        : null;
    if (!state.config.styleProfileEnabled) {
      state = state.copyWith(
        styleProfileConfirmed: true,
        job: resumedJob ?? state.job,
        jobHistory: resumedJob != null
            ? _jobHistoryWith(resumedJob)
            : state.jobHistory,
        runEstimate: resumedJob != null
            ? _buildEstimate(job: resumedJob)
            : state.runEstimate,
      );
      return;
    }
    // Empty profile is allowed: it means use generic translation style.
    final String label = state.styleProfile.isEmpty
        ? (state.config.uiLanguage == UiLanguage.chinese
              ? '通用风格'
              : 'generic style')
        : state.styleProfile.summaryLabel;
    state = state.copyWith(
      styleProfileConfirmed: true,
      job: resumedJob ?? state.job,
      jobHistory: resumedJob != null
          ? _jobHistoryWith(resumedJob)
          : state.jobHistory,
      runEstimate: resumedJob != null
          ? _buildEstimate(job: resumedJob)
          : state.runEstimate,
      logs: <String>[...state.logs, _s.logStyleProfileConfirmed(label)],
    );
  }

  void clearStyleProfileConfirmation() {
    if (state.isRunActive && !state.isGeneratingStyleProfile) {
      return;
    }
    state = state.copyWith(styleProfileConfirmed: false);
  }

  Future<void> startInspection({
    TranslationStyleProfile? preservedStyleProfile,
    List<String>? chapterSelection,
    bool generateStyle = true,
    // True when called from _retryJob: the retry flow manages
    // _pendingResumeProgressHint itself. A manual (re-)inspection abandons
    // any pending retry-resume context — the retried job's checkpoint must
    // not linger and surface as a phantom resume point once the user
    // translates the freshly inspected selection.
    bool preserveResumeHint = false,
    String? preservedJobId,
    Map<String, Object>? preservedApiUsage,
  }) async {
    if (!await _waitForSettingsReady()) {
      return;
    }
    if (_logIfRunActive(_s.logRunAlreadyActiveInspect)) {
      return;
    }
    if (state.inputPath.isEmpty) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logPickEpubBeforeInspect],
      );
      return;
    }
    // Safety net: the input path can also arrive via session restore or
    // older flows that bypass setInputPath's validation — never let a
    // non-EPUB path reach the repository layer.
    if (path.extension(state.inputPath.trim()).toLowerCase() != '.epub') {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logChooseEpubFile],
      );
      return;
    }

    final String inputPath = state.inputPath;
    final int inputPathRevision = _inputPathRevision;
    final String? inferredOutputDirectory = state.outputDirectory.isEmpty
        ? await _tryDefaultOutputDirectory(
            inputPath,
            isCurrent: () =>
                inputPathRevision == _inputPathRevision &&
                state.inputPath == inputPath,
          )
        : state.outputDirectory;
    if (!mounted ||
        inferredOutputDirectory == null ||
        inputPathRevision != _inputPathRevision ||
        state.inputPath != inputPath) {
      return;
    }
    if (_logIfRunActive(_s.logRunAlreadyActiveInspect)) {
      return;
    }
    final String outputDirectory = state.outputDirectory.isEmpty
        ? inferredOutputDirectory
        : state.outputDirectory;
    // P2-02: a new inspection (including same-book reinspection or retry)
    // invalidates the finishing run and takes over its service cleanup.
    final int inspectionGeneration = ++_translationRunGeneration;
    _progressCoalescer.clear();
    _clearActiveTranslationHistory();
    _translationStopwatch?.stop();
    _translationStopwatch = null;
    _stopTranslationForegroundService(allowBatchKeepAlive: true);
    _cancelRequested = false;
    _runApiKey = state.config.apiKey;

    if (!preserveResumeHint) {
      _pendingResumeProgressHint = null;
    }
    // A fresh inspection replaces the profile wholesale (confirmed retry
    // profile or empty): any in-flight edit markers from a previous
    // generation no longer describe this profile.
    _styleFieldsEditedDuringGeneration.clear();
    // Drop the previous book's strong cache reference before inspection,
    // including when the replacement inspection fails.
    _estimateMemoizer.reset();
    state = state.copyWith(
      outputDirectory: outputDirectory,
      actionableError: null,
      job: TranslationJob(
        id: preservedJobId ?? _newJobId(),
        inputPath: inputPath,
        outputPath: outputDirectory,
        status: TranslationJobStatus.queued,
        phase: TranslationJobPhase.inspection,
        progress: 0,
      ),
      runEstimate: null,
      inspectedChapters: const <InspectedChapter>[],
      styleProfile: preservedStyleProfile ?? TranslationStyleProfile.empty,
      styleProfileConfirmed: preservedStyleProfile != null,
      isGeneratingStyleProfile: false,
      logs: <String>[
        ...state.logs,
        _s.logStartingInspection(path.basename(inputPath)),
      ],
    );
    _persistSessionPaths(
      inputPath: inputPath,
      outputDirectory: outputDirectory,
    );

    try {
      final InspectionResult result = await repository.startJob(
        inputPath: inputPath,
        outputDirectory: outputDirectory,
        config: state.config,
        onProgress: (TranslationJob job, String logLine) {
          if (!mounted ||
              _cancelRequested ||
              _isStaleTranslationRun(inspectionGeneration, inputPath)) {
            return;
          }
          final TranslationJob? current = state.job;
          final bool forceImmediate =
              current == null ||
              job.phase != current.phase ||
              job.status != current.status ||
              job.status != TranslationJobStatus.running ||
              job.progress >= 1.0;
          _progressCoalescer.enqueue(
            job: job,
            logLines: <String>[_safeLogText(logLine)],
            isTranslationRun: false,
            forceImmediate: forceImmediate,
          );
        },
        isCancelled: () => _cancelRequested,
      );
      if (!mounted || _isStaleTranslationRun(inspectionGeneration, inputPath)) {
        return;
      }
      _progressCoalescer.flush();
      if (_cancelRequested) {
        _handleCancellation(const TranslationCancelledException());
        return;
      }
      final inspectedChapters = chapterSelection == null
          ? result.chapters
          : result.chapters
                .map(
                  (chapter) => chapter.copyWith(
                    includeInTranslation: chapterSelection.contains(
                      chapter.path,
                    ),
                  ),
                )
                .toList();
      final TranslationJob inspectedJob = result.job.copyWith(
        id: preservedJobId ?? result.job.id,
        phase: TranslationJobPhase.inspection,
        apiUsage: preservedApiUsage != null && preservedApiUsage.isNotEmpty
            ? Map<String, Object>.from(preservedApiUsage)
            : null,
      );
      state = state.copyWith(
        job: inspectedJob,
        jobHistory: _jobHistoryWith(inspectedJob),
        runEstimate: _buildEstimate(
          chapters: inspectedChapters,
          job: inspectedJob,
        ),
        inspectedChapters: inspectedChapters,
        styleProfile: preservedStyleProfile ?? TranslationStyleProfile.empty,
        styleProfileConfirmed:
            preservedStyleProfile != null || !state.config.styleProfileEnabled,
        isGeneratingStyleProfile: false,
        actionableError: null,
      );
      if (generateStyle &&
          state.config.styleProfileEnabled &&
          preservedStyleProfile == null &&
          (chapterSelection == null ||
              chapterSelection.every(
                (selected) => inspectedChapters.any(
                  (chapter) => chapter.path == selected,
                ),
              ))) {
        await generateStyleProfile();
        // NOTE: no _cancelRequested recheck here on purpose. Cancelling
        // during style-profile generation is handled inside
        // _generateStyleProfile (the inspected job is deliberately left
        // untouched — see 'cancelling during style profile generation leaves
        // the inspected job untouched'). Callers that must not proceed after
        // a cancel (_retryJob) recheck _cancelRequested themselves.
      }
    } catch (error) {
      if (!mounted || _isStaleTranslationRun(inspectionGeneration, inputPath)) {
        return;
      }
      _progressCoalescer.flush();
      _estimateMemoizer.reset();
      if (_handleCancellation(error)) {
        return;
      }
      final String safeError = _safeErrorText(error);
      AppLogger.error('Inspection failed', tag: 'dashboard', error: safeError);
      final TranslationJob failedJob =
          state.job?.copyWith(
            status: TranslationJobStatus.failed,
            phase: TranslationJobPhase.inspection,
            currentChapter: _s.jobStatusInspectionFailed,
            errorMessage: safeError,
          ) ??
          TranslationJob(
            id: _newJobId(),
            inputPath: state.inputPath,
            outputPath: outputDirectory,
            status: TranslationJobStatus.failed,
            phase: TranslationJobPhase.inspection,
            progress: 0,
            currentChapter: _s.jobStatusInspectionFailed,
            errorMessage: safeError,
          );
      state = state.copyWith(
        job: failedJob,
        jobHistory: _jobHistoryWith(failedJob),
        runEstimate: null,
        inspectedChapters: const <InspectedChapter>[],
        styleProfile: TranslationStyleProfile.empty,
        styleProfileConfirmed: false,
        isGeneratingStyleProfile: false,
        logs: <String>[...state.logs, _s.logInspectionFailed(safeError)],
        actionableError: ActionableErrorFactory.fromMessage(
          _s.logInspectionFailed(safeError),
          isChinese: state.config.uiLanguage == UiLanguage.chinese,
          preferredKind: ActionableErrorKind.retryInspection,
        ),
      );
    }
  }

  /// While the repository is still verifying the local block cache, its
  /// progress reports carry the previous run's checkpoint as `progress`.
  /// Drive the progress bar from the verified block count instead so it
  /// never shows a stale checkpoint that jumps back down once the scan
  /// finishes. `completedBlocks` keeps the checkpoint on purpose (see
  /// `_confirmedProgressBlocks`); only the bar is re-based.
  TranslationJob _verifiedCacheProgress(TranslationJob job) {
    if (job.phase != TranslationJobPhase.cacheRestoration) {
      return job;
    }
    final double verified = job.totalBlocks <= 0
        ? 0.0
        : (job.cachedBlocks / job.totalBlocks).clamp(0.0, 1.0).toDouble();
    return job.copyWith(progress: verified);
  }

  // P2-02: rejected picks can advance _inputPathRevision without changing
  // the accepted input, so compare the path value rather than that revision.
  bool _isStaleTranslationRun(int runGeneration, String runInputPath) {
    return runGeneration != _translationRunGeneration ||
        state.inputPath != runInputPath;
  }

  /// Starts translation for the inspected selection.
  ///
  /// Returns true when the run actually started; false when a guard stopped
  /// it (settings not ready, another run active, nothing inspected, or the
  /// style-profile confirmation gate).
  Future<bool> startTranslation({
    bool logRetryContinuation = false,
    bool retryReviewOnce = false,
  }) async {
    if (!await _waitForSettingsReady()) {
      return false;
    }
    if (_logIfRunActive(_s.logRunAlreadyActiveTranslate)) {
      return false;
    }
    if (state.inspectedChapters.isEmpty) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logInspectBeforeTranslate],
      );
      return false;
    }

    final List<InspectedChapter> selectedChapters = state.inspectedChapters
        .where((InspectedChapter chapter) => chapter.includeInTranslation)
        .toList();
    final int selectedBlocks = selectedChapters.fold<int>(
      0,
      (int sum, InspectedChapter chapter) => sum + chapter.blocks.length,
    );
    if (selectedChapters.isEmpty) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logNoChaptersChecked],
      );
      return false;
    }
    final retryReviews = retryReviewOnce || state.pendingReviewRetry;
    if (selectedBlocks > 0 && state.requiresStyleProfileConfirmation) {
      state = state.copyWith(
        pendingReviewRetry: retryReviews,
        logs: <String>[...state.logs, _s.logConfirmStyleBeforeTranslate],
      );
      return false;
    }

    _cancelRequested = false;
    _runApiKey = state.config.apiKey;
    final runConfig = state.config;
    _translationStopwatch = Stopwatch()..start();
    // P1-#3: capture the generation for this run's progress callbacks (the
    // callback below drops anything from an older generation).
    final int runGeneration = ++_translationRunGeneration;
    _progressCoalescer.clear();
    final String runInputPath = state.inputPath;
    final TranslationJob? currentJob = state.job;
    final bool currentJobIsResumable =
        currentJob != null &&
        (currentJob.isBudgetPaused ||
            currentJob.status == TranslationJobStatus.failed ||
            currentJob.status == TranslationJobStatus.cancelled ||
            currentJob.status == TranslationJobStatus.completedWithWarnings) &&
        currentJob.phase != TranslationJobPhase.inspection &&
        currentJob.totalBlocks > 0;
    final _ResumeProgressHint? currentJobHint = currentJobIsResumable
        ? _ResumeProgressHint(
            inputPath: currentJob.inputPath,
            // A job cancelled during cacheRestoration carries its verified
            // progress in cachedBlocks (completedBlocks is the stale,
            // unverified checkpoint); _confirmedProgressBlocks picks the
            // truthful figure per phase.
            completedBlocks: _confirmedProgressBlocks(currentJob),
            totalBlocks: currentJob.totalBlocks,
          )
        : null;
    final _ResumeProgressHint? candidateResumeHint =
        _pendingResumeProgressHint ?? currentJobHint;
    final _ResumeProgressHint? resumeHint =
        candidateResumeHint?.totalBlocks == selectedBlocks &&
            candidateResumeHint?.inputPath == state.inputPath
        ? candidateResumeHint
        : null;
    _pendingResumeProgressHint = null;
    final int checkpointBlocks = (resumeHint?.completedBlocks ?? 0).clamp(
      0,
      selectedBlocks,
    );
    final selectedPaths = List<String>.unmodifiable(
      selectedChapters.map((chapter) => chapter.path),
    );
    final priorJob = resumeHint?.budgetPausedJob ?? currentJob;
    final previousUsage =
        priorJob?.inputPath == state.inputPath &&
            listEquals(priorJob?.selectedChapterPaths, selectedPaths)
        ? priorJob!.apiUsage
        : const <String, Object>{};
    final accounted = TranslationTokenUsage(previousUsage).accountedTokens;
    final previousBudgetUsage = TranslationTokenUsage(previousUsage);
    final queuedUsage = <String, Object>{
      if (accounted > 0) ...{
        'chargedTokensEstimate': accounted,
        'priorChargedTokensEstimate': accounted,
        'cumulativeUsage': previousBudgetUsage.cumulative.values,
      },
      if (previousUsage.isNotEmpty || state.config.maxBookTokens > 0)
        'maxBookTokens': state.config.maxBookTokens,
    };
    // The checkpoint is unverified until the cache scan runs: the progress
    // bar and block counters start at zero while `resumeCheckpointBlocks`
    // keeps the pending figure (the UI labels it as "to verify").
    final int previousRun = state.jobHistory.fold<int>(
      // Fold the clear watermark in: a run started after a clear began must
      // sort strictly after the clear's deletion watermark, or a retry of
      // the clear's save would delete the just-started run.
      max(state.job?.runStartedAt ?? 0, _historyClearWatermarkUs),
      (latest, job) => job.runStartedAt > latest ? job.runStartedAt : latest,
    );
    final int now = DateTime.now().microsecondsSinceEpoch;
    _activeTranslationRunStartedAt = now > previousRun ? now : previousRun + 1;
    _activeTranslationRecordRevision = 0;
    _activeTranslationOutputDirectory = state.outputDirectory;
    final String nextJobId =
        resumeHint?.budgetPausedJob?.id ??
        (currentJob != null &&
                (currentJob.status == TranslationJobStatus.inspected ||
                    currentJob.isBudgetPaused)
            ? currentJob.id
            : _newJobId());
    final TranslationJob queuedJob =
        currentJob?.copyWith(
          id: nextJobId,
          outputPath: state.outputDirectory,
          qualityReportPath: null,
          elapsedMilliseconds: 0,
          apiDegradedBlocks: 0,
          reviewSuggestionCount: 0,
          consistencyWarningCount: 0,
          unreviewedBlockCount: 0,
          outputDirectory: _activeTranslationOutputDirectory,
          runStartedAt: _activeTranslationRunStartedAt,
          recordRevision: _activeTranslationRecordRevision,
          selectedChapterPaths: selectedPaths,
          status: TranslationJobStatus.queued,
          phase: TranslationJobPhase.cacheRestoration,
          apiUsage: queuedUsage,
          progress: 0,
          currentChapter: _s.jobStatusRestoringCache,
          currentBlock: null,
          completedFiles: 0,
          totalFiles: selectedChapters.length,
          completedBlocks: 0,
          totalBlocks: selectedBlocks,
          cachedBlocks: 0,
          resumedBlocks: 0,
          resumeCheckpointBlocks: checkpointBlocks,
          cacheScanScannedBlocks: 0,
          cacheScanTotalBlocks: selectedBlocks,
          degradedBlockCount: 0,
          errorMessage: null,
          styleProfile: state.styleProfile,
          styleProfileConfirmed: state.styleProfileConfirmed,
          styleProfileEnabled: state.config.styleProfileEnabled,
        ) ??
        TranslationJob(
          id: nextJobId,
          inputPath: state.inputPath,
          outputPath: state.outputDirectory,
          outputDirectory: _activeTranslationOutputDirectory,
          runStartedAt: _activeTranslationRunStartedAt,
          recordRevision: _activeTranslationRecordRevision,
          status: TranslationJobStatus.queued,
          phase: TranslationJobPhase.cacheRestoration,
          apiUsage: queuedUsage,
          selectedChapterPaths: selectedPaths,
          progress: 0,
          currentChapter: _s.jobStatusRestoringCache,
          completedFiles: 0,
          totalFiles: selectedChapters.length,
          completedBlocks: 0,
          totalBlocks: selectedBlocks,
          resumeCheckpointBlocks: checkpointBlocks,
          cacheScanScannedBlocks: 0,
          cacheScanTotalBlocks: selectedBlocks,
          styleProfile: state.styleProfile,
          styleProfileConfirmed: state.styleProfileConfirmed,
          styleProfileEnabled: state.config.styleProfileEnabled,
        );
    _activeTranslationHistoryJobId = queuedJob.id;
    _activeTranslationChapterPaths = selectedPaths;
    _lastProgressHistoryPersistAt = null;
    final TranslationRunEstimate? estimate = _buildEstimate(job: queuedJob);
    final pause = _pause = TranslationPause();
    state = state.copyWith(
      canPause: selectedBlocks > 0,
      isPaused: false,
      job: queuedJob,
      jobHistory: _jobHistoryWith(queuedJob),
      runEstimate: estimate,
      actionableError: null,
      logs: <String>[
        ...state.logs,
        _s.logQueuedTranslation(selectedChapters.length, selectedBlocks),
        // Only logged when the retry path asked for it: this state update
        // happens after every early-return gate, so the line always precedes
        // any run output and only appears when the run really started.
        if (logRetryContinuation) _s.logRetryContinueTranslate,
        if (estimate != null)
          _s.logRoughLoad(
            estimate.estimatedApiBatches,
            estimate.estimatedInputTokens,
            estimate.estimatedSourceChars,
          ),
      ],
    );

    bool cacheRestorationLogged = false;
    // C-M7: keep the run alive under Doze via the Android foreground service
    // (Track B native side); stopped in the finally below on every exit path.
    _coalescedRunGeneration = runGeneration;
    _coalescedRunInputPath = runInputPath;
    _startTranslationForegroundService();
    try {
      final TranslationRunResult result = await pause.run(
        () => repository.translateChapters(
          inputPath: state.inputPath,
          outputDirectory: state.outputDirectory,
          config: retryReviews
              ? runConfig.copyWith(
                  semanticQualityCheck: true,
                  retryIncompleteReviews: true,
                )
              : runConfig,
          chapters: state.inspectedChapters,
          confirmedStyleProfile:
              state.config.styleProfileEnabled && state.styleProfileConfirmed
              ? state.styleProfile
              : null,
          onProgress: (TranslationJob job, String logLine) {
            if (!mounted || _cancelRequested) {
              return;
            }
            // P1-#3: the previous run's wind-down (terminal emits, checkpoint
            // saves) can still be awaiting while this run is active. Its late
            // emits carry the old job and must not overwrite the new run's
            // state — only the current generation may apply progress.
            // P2-02: accepted input changes and new inspections also make
            // this run stale; verify the captured input path as well.
            if (_isStaleTranslationRun(runGeneration, runInputPath)) {
              return;
            }
            final TranslationJob progressJob = _translationHistoryJob(
              _verifiedCacheProgress(job.copyWith(errorMessage: null)),
            );
            final List<String> newLogs = <String>[
              if (logLine.isNotEmpty) _safeLogText(logLine),
            ];
            final bool cacheScanComplete =
                progressJob.phase == TranslationJobPhase.cacheRestoration &&
                progressJob.cacheScanTotalBlocks > 0 &&
                progressJob.cacheScanScannedBlocks >=
                    progressJob.cacheScanTotalBlocks;
            if (!cacheRestorationLogged && cacheScanComplete) {
              cacheRestorationLogged = true;
              newLogs.add(
                progressJob.cachedBlocks >= progressJob.totalBlocks
                    ? _s.logAllBlocksRestoredNoApi(progressJob.totalBlocks)
                    : _s.logCacheRestoredNoApi(progressJob.cachedBlocks),
              );
            }
            final TranslationJob? current = state.job;
            final bool blockMilestoneReached =
                progressJob.totalBlocks > 0 &&
                progressJob.completedBlocks >= progressJob.totalBlocks;
            final bool forceImmediate =
                current == null ||
                progressJob.phase != current.phase ||
                progressJob.status != current.status ||
                progressJob.status != TranslationJobStatus.running ||
                progressJob.completedFiles != current.completedFiles ||
                cacheScanComplete ||
                blockMilestoneReached ||
                progressJob.progress >= 1.0;
            _progressCoalescer.enqueue(
              job: progressJob,
              logLines: newLogs,
              isTranslationRun: true,
              forceImmediate: forceImmediate,
            );
          },
          isCancelled: () => _cancelRequested,
          // The worker spooled this chapter's sources to disk and dropped its
          // own copies; drop the UI-side copies too instead of retaining the
          // whole book in memory. `body` stays: it is only a <=6K preview
          // excerpt and the preview has no recovery path for finished
          // chapters (unlike the worker, which restores from spool/archive).
          onChapterSourcesReleased: (String chapterPath) {
            if (!mounted ||
                _isStaleTranslationRun(runGeneration, runInputPath)) {
              return;
            }
            final List<InspectedChapter> chapters = state.inspectedChapters;
            final int index = chapters.indexWhere(
              (InspectedChapter chapter) => chapter.path == chapterPath,
            );
            if (index < 0) return;
            final InspectedChapter chapter = chapters[index];
            if (chapter.originalHtml.isEmpty &&
                chapter.blocks.every(
                  (ExtractedBlock block) => block.sourceHtml.isEmpty,
                )) {
              return;
            }
            final List<InspectedChapter> next = <InspectedChapter>[...chapters];
            next[index] = chapter.copyWith(
              originalHtml: '',
              blocks: <ExtractedBlock>[
                for (final ExtractedBlock block in chapter.blocks)
                  block.copyWith(sourceHtml: '', sourceText: ''),
              ],
            );
            state = state.copyWith(inspectedChapters: next);
            // P2-#7: the static estimate was frozen from the full sources at
            // run start. Releasing sources must not shrink the run totals
            // (staticPart recomputes from block.sourceText) nor thrash the
            // identical-keyed cache into a full rescan every chapter: just
            // re-key the cache to the new list, keeping the frozen part.
            _estimateMemoizer.markChapterSourcesReleased(
              previousChapters: chapters,
              updatedChapters: next,
              chapterWasIncluded: chapter.includeInTranslation,
            );
          },
        ),
      );
      if (!mounted) return true;
      // B-P1-3: a newer run may have started while this run was suspended
      // (e.g. at checkpoint persistence). Its terminal state must not
      // overwrite the newer run — drop it untouched.
      // P2-02: preserve an accepted new input or inspection too, checking
      // both the operation generation and the captured input path.
      if (_isStaleTranslationRun(runGeneration, runInputPath)) {
        return true;
      }
      _progressCoalescer.flush();
      final bool pausedResult = result.job.isBudgetPaused;
      final bool failedResult =
          result.job.status == TranslationJobStatus.failed;
      final String? safeResultError = failedResult
          ? _safeErrorText(
              result.job.errorMessage ??
                  'Translation did not produce a usable result.',
            )
          : null;
      final TranslationJob terminalJob = _translationHistoryJob(
        result.job.copyWith(
          apiUsage: result.apiUsage.isNotEmpty
              ? result.apiUsage
              : result.job.apiUsage,
          outputPath: pausedResult ? '' : result.job.outputPath,
          qualityReportPath: pausedResult ? null : result.qualityReportPath,
          // Exported results already report translation in the repository.
          // An explicit cacheRestoration result has not entered that phase
          // (e.g. a cache-only terminal path); do not invent a transition or
          // turn its unverified checkpoint into confirmed translation work.
          phase: result.job.phase == TranslationJobPhase.cacheRestoration
              ? TranslationJobPhase.cacheRestoration
              : TranslationJobPhase.translation,
          errorMessage: safeResultError,
        ),
      );
      state = state.copyWith(
        job: terminalJob,
        jobHistory: _jobHistoryWith(terminalJob),
        runEstimate: _buildEstimate(job: terminalJob),
        inspectedChapters: result.chapters,
        actionableError: failedResult
            ? ActionableErrorFactory.fromMessage(
                _s.logTranslationFailed(safeResultError!),
                isChinese: state.config.uiLanguage == UiLanguage.chinese,
                preferredKind: ActionableErrorKind.retryTranslation,
              )
            : null,
        logs: <String>[
          ...state.logs,
          if (pausedResult)
            _s.budgetPaused
          else if (failedResult)
            _s.logTranslationFailed(safeResultError!)
          else if (terminalJob.status ==
              TranslationJobStatus.completedWithWarnings)
            _s.logTranslationCompletedWithWarnings(
              terminalJob.degradedBlockCount,
            )
          else if (PlatformUtils.isAndroid)
            _s.logTranslationCompleteAndroid
          else
            _s.logTranslationCompleteDesktop,
          if (result.job.cachedBlocks > 0 || result.job.resumedBlocks > 0)
            _s.logCacheResume(
              result.job.cachedBlocks,
              result.job.resumedBlocks,
            ),
        ],
      );
      // P2-#18: the terminal estimate above was built against the
      // pre-terminal chapter list, but state now carries result.chapters.
      // Re-key the frozen static cache to the current list so the first
      // post-terminal change (e.g. chunkSize) rescales from the anchor
      // instead of falling into the P2-#7 "selection changed after release"
      // branch that would ignore it. The frozen totals describe both lists
      // (same selection, sources released on both sides).
      _estimateMemoizer.adoptUpdatedChapters(result.chapters);
      _clearActiveTranslationHistory();
      _translationStopwatch?.stop();
      if (terminalJob.hasExportableEpub && editionStore != null) {
        try {
          final saved = await editionStore!.recordTranslation(
            terminalJob,
            bilingual: runConfig.bilingual,
            targetLanguage: runConfig.targetLanguage,
          );
          if (!saved) {
            AppLogger.warn(
              'Could not index exported edition.',
              tag: 'dashboard',
            );
          }
        } catch (error) {
          AppLogger.warn(
            'Edition indexing failed (${error.runtimeType}).',
            tag: 'dashboard',
          );
        }
      }
    } catch (error) {
      if (!mounted) return true;
      // B-P1-3: a newer run may have started while this run was suspended
      // (e.g. at checkpoint persistence). Its terminal state must not
      // overwrite the newer run — drop it untouched.
      // P2-02: late failures must also preserve an accepted new input or
      // inspection, using the same generation and input-path check.
      if (_isStaleTranslationRun(runGeneration, runInputPath)) {
        return true;
      }
      _progressCoalescer.flush();
      if (_handleCancellation(error)) {
        // The run started and was then cancelled; report it as started.
        return true;
      }
      final String safeError = _safeErrorText(error);
      AppLogger.error('Translation failed', tag: 'dashboard', error: safeError);
      // Cache scanning can throw before any translation starts. Keep that
      // failure location truthful: completedBlocks still holds an unverified
      // checkpoint in this phase, whereas cachedBlocks is confirmed on disk.
      final bool failedDuringCacheRestoration =
          state.job?.phase == TranslationJobPhase.cacheRestoration;
      final TranslationJob failedJob = _translationHistoryJob(
        state.job?.copyWith(
              status: TranslationJobStatus.failed,
              phase: failedDuringCacheRestoration
                  ? TranslationJobPhase.cacheRestoration
                  : TranslationJobPhase.translation,
              currentChapter: _s.jobStatusTranslationFailed,
              currentBlock: null,
              errorMessage: safeError,
            ) ??
            TranslationJob(
              id: _newJobId(),
              inputPath: state.inputPath,
              outputPath: state.outputDirectory,
              status: TranslationJobStatus.failed,
              phase: TranslationJobPhase.translation,
              progress: 0,
              currentChapter: _s.jobStatusTranslationFailed,
              errorMessage: safeError,
            ),
      );
      // Only claim verified saved work. During translation completedBlocks
      // includes cache hits/new output; during restoration it is merely the
      // old checkpoint and must not be advertised as successfully saved.
      final int savedBlocks = _confirmedProgressBlocks(failedJob);
      state = state.copyWith(
        job: failedJob,
        jobHistory: _jobHistoryWith(failedJob),
        logs: <String>[
          ...state.logs,
          _s.logTranslationFailed(safeError),
          if (savedBlocks > 0) _s.logCheckpointed(savedBlocks),
        ],
        actionableError: ActionableErrorFactory.fromError(
          error,
          message: _s.logTranslationFailed(safeError),
          isChinese: state.config.uiLanguage == UiLanguage.chinese,
          fallbackKind: ActionableErrorKind.retryTranslation,
        ),
      );
      _clearActiveTranslationHistory();
      _translationStopwatch?.stop();
    } finally {
      // C-M7: completion, failure and cancellation (including the early
      // `return true` in the catch path above) all stop the service here —
      // but only while this run is still the current generation. A stale
      // run's finally must not stop the newer run's foreground service.
      if (identical(_pause, pause)) _pause = null;
      if (runGeneration == _translationRunGeneration) {
        _stopTranslationForegroundService(allowBatchKeepAlive: true);
      }
    }
    return true;
  }

  Future<void> setTranslationPaused(bool paused) async {
    final gate = _pause;
    if (!mounted ||
        gate == null ||
        _cancelRequested ||
        !state.canPause ||
        gate.paused == paused) {
      return;
    }
    _progressCoalescer.flush();
    if (!state.canPause || !identical(gate, _pause) || _cancelRequested) return;
    if (paused) {
      gate.pause();
      _translationStopwatch?.stop();
    } else {
      gate.resume();
      _translationStopwatch?.start();
    }
    final message = paused
        ? (_s.isChinese
              ? '已暂停新请求，已发出的请求会继续结算。'
              : 'New requests paused. Pending requests will finish.')
        : (_s.isChinese ? '已继续翻译。' : 'Translation resumed.');
    state = state.copyWith(isPaused: paused, logs: [...state.logs, message]);
    if (batch.running) {
      if (paused) {
        batch._hold ??= Completer<void>();
        batch._publish(BatchNotice.paused);
      } else {
        batch._release();
        batch._publish();
      }
    }
    _updateTranslationForegroundService(state.job!, force: true);
    if (paused) _persistJobHistory();
  }

  Future<void> requestCancel() async {
    final TranslationJob? activeJob = state.job;
    if (activeJob == null || !state.isRunActive) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logNoActiveRunToCancel],
      );
      return;
    }

    if (_cancelRequested) {
      _progressCoalescer.clear();
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logCancelAlreadyPending],
      );
      return;
    }

    if (batch.running) {
      batch._stop = true;
      batch._release();
    }
    _cancelRequested = true;
    _pause?.cancel();
    _progressCoalescer.clear();
    if (state.canPause) state = state.copyWith(canPause: false);
    final int cancellationRevision = ++_cancellationRevision;
    await repository.cancelJob(activeJob.id);
    if (!mounted ||
        cancellationRevision != _cancellationRevision ||
        !_cancelRequested ||
        !state.isRunActive ||
        state.job?.id != activeJob.id) {
      return;
    }
    // Style-profile generation runs against a terminal inspection job (the
    // only "active" thing is isGeneratingStyleProfile); the profile
    // coroutine observes _cancelRequested itself and clears
    // isGeneratingStyleProfile. Marking the finished job
    // 'Cancellation requested' would be a display glitch, so skip the job
    // mutation here and just log.
    final bool jobActivelyRunning =
        activeJob.status == TranslationJobStatus.queued ||
        activeJob.status == TranslationJobStatus.running;
    if (!jobActivelyRunning) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logCancellationRequested],
      );
      return;
    }
    final TranslationJob cancellingJob = activeJob.copyWith(
      currentChapter: _s.jobStatusCancellationRequested,
      currentBlock: null,
    );
    final int progressBlocks = _confirmedProgressBlocks(activeJob);
    state = state.copyWith(
      job: cancellingJob,
      logs: <String>[
        ...state.logs,
        _s.logCancellationRequested,
        if (progressBlocks > 0) _s.logCachedProgressSoFar(progressBlocks),
      ],
    );
  }

  Future<void> exportTranslatedEpub() async {
    // H2: synchronous re-entrancy guard — a rapid double-tap cannot open two
    // share sheets / produce duplicate files. Doubled with the native
    // in-flight guard (Track B). UI also disables the button via
    // state.isSharing.
    if (_isSharing) {
      return;
    }
    _isSharing = true;
    state = state.copyWith(isSharing: true);
    try {
      final String? outputPath = await _completedOutputPath();
      if (outputPath == null || !mounted) {
        return;
      }

      try {
        if (PlatformUtils.isAndroid) {
          await PlatformUtils.shareFile(
            sourcePath: outputPath,
            displayName: path.basename(outputPath),
            // C-M4: localized chooser title (Track C adds the optional
            // `chooserTitle` parameter to the Dart share method).
            chooserTitle: _s.shareChooserTitle,
          );
          if (!mounted) {
            // The provider was disposed while the share sheet was open:
            // assigning state now would throw; finally still resets the
            // sharing flag under its own mounted guard.
            return;
          }
          state = state.copyWith(
            logs: <String>[
              ...state.logs,
              _s.logOpenedShare(path.basename(outputPath)),
            ],
          );
          return;
        }

        final OpenResult result = await OpenFilex.open(outputPath);
        if (!mounted) {
          return;
        }
        state = state.copyWith(
          logs: <String>[
            ...state.logs,
            result.type == ResultType.done
                ? _s.logOpenedEpub(path.basename(outputPath))
                : _s.logCouldNotOpenEpub(result.message),
          ],
        );
      } catch (error) {
        // C-M6: permanently-denied storage permission gets its own notice.
        if (_handlePermanentPermissionDenial(error)) {
          return;
        }
        if (!mounted) {
          return;
        }
        state = state.copyWith(
          logs: <String>[...state.logs, debugShareErrorLogLine(error)],
        );
      }
    } finally {
      _isSharing = false;
      if (mounted) {
        state = state.copyWith(isSharing: false);
      }
    }
  }

  Future<void> saveTranslatedEpubToDownloads() async {
    // H2: same double-tap guard as export; UI disables via state.isSaving.
    if (_isSaving) {
      return;
    }
    _isSaving = true;
    state = state.copyWith(isSaving: true);
    try {
      final String? outputPath = await _completedOutputPath();
      if (outputPath == null || !mounted) {
        return;
      }

      try {
        final String displayName = path.basename(outputPath);
        final String? savedPath = await PlatformUtils.saveToDownloads(
          sourcePath: outputPath,
          displayName: displayName,
        );
        if (!mounted) {
          // The provider was disposed while the native save ran: assigning
          // state now would throw, and the catch below would throw again on
          // its own state assignment. Bail out quietly; finally still resets
          // the saving flag under its own mounted guard.
          return;
        }
        // C-L4: the native return value is log-only and inconsistent across
        // OS versions — Android 10+ returns a display pseudo-path
        // "Downloads/<name>", Android 9 and below an absolute path. Never
        // join it into a real file path; it is only shown to the user.
        state = state.copyWith(
          logs: <String>[
            ...state.logs,
            savedPath == null
                ? _s.logDownloadsAndroidOnly
                : _s.logSavedToDownloads(savedPath),
          ],
        );
      } catch (error) {
        // C-M6: permanently-denied storage permission gets its own notice.
        if (_handlePermanentPermissionDenial(error)) {
          return;
        }
        if (!mounted) {
          return;
        }
        state = state.copyWith(
          logs: <String>[...state.logs, debugSaveErrorLogLine(error)],
        );
      }
    } finally {
      _isSaving = false;
      if (mounted) {
        state = state.copyWith(isSaving: false);
      }
    }
  }

  /// Returns a localized failure for callers that do not display dashboard logs.
  Future<String?> openJobOutput(String jobId) async {
    if (!mounted || _isSharing) return null;
    _isSharing = true;
    state = state.copyWith(isSharing: true);
    String failure(String message) {
      if (mounted) {
        state = state.copyWith(logs: <String>[...state.logs, message]);
      }
      return message;
    }

    try {
      final job = _findKnownJob(jobId);
      if (job == null || !job.hasExportableEpub) {
        return failure(_s.logNoOutputForHistory);
      }
      final outputPath = job.outputPath;
      final outputFile = File(outputPath);
      final type = await FileSystemEntity.type(outputPath);
      if (!mounted) return null;
      if (type != FileSystemEntityType.file || !await outputFile.exists()) {
        if (!mounted) return null;
        return failure(_s.logOutputNotFound(outputPath));
      }
      if (!mounted) return null;
      if (PlatformUtils.isAndroid) {
        await PlatformUtils.shareFile(
          sourcePath: outputPath,
          displayName: path.basename(outputPath),
          chooserTitle: _s.shareChooserTitle,
        );
        if (mounted) {
          state = state.copyWith(
            logs: <String>[
              ...state.logs,
              _s.logOpenedShare(path.basename(outputPath)),
            ],
          );
        }
        return null;
      }
      final result = await OpenFilex.open(outputPath);
      if (!mounted) return null;
      if (result.type != ResultType.done) {
        return failure(_s.logCouldNotOpenEpub(result.message));
      }
      state = state.copyWith(
        logs: <String>[
          ...state.logs,
          _s.logOpenedEpub(path.basename(outputPath)),
        ],
      );
      return null;
    } catch (error) {
      if (!mounted) return null;
      if (_handlePermanentPermissionDenial(error)) return state.logs.last;
      return failure(debugOpenJobOutputErrorLogLine(error));
    } finally {
      _isSharing = false;
      if (mounted) state = state.copyWith(isSharing: false);
    }
  }

  Future<void> retryJob(String jobId, {bool retryReviewOnce = false}) async {
    if (_isRetrying) {
      return;
    }
    _isRetrying = true;
    try {
      await _retryJob(jobId, retryReviewOnce: retryReviewOnce);
    } finally {
      _isRetrying = false;
    }
  }

  Future<void> _retryJob(String jobId, {required bool retryReviewOnce}) async {
    if (!await _waitForSettingsReady()) {
      return;
    }
    if (_logIfRunActive(_s.logRetryWait)) {
      return;
    }
    final TranslationJob? job = _findKnownJob(jobId);
    if (job == null) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logHistoryNotFound],
      );
      return;
    }
    if (retryReviewOnce &&
        (!job.hasExportableEpub ||
            job.qualityReportPath == null ||
            job.selectedChapterPaths?.isNotEmpty != true)) {
      return;
    }
    if (job.status != TranslationJobStatus.failed &&
        job.status != TranslationJobStatus.cancelled &&
        job.status != TranslationJobStatus.completedWithWarnings &&
        !retryReviewOnce &&
        !job.isBudgetPaused) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logOnlyFailedOrCancelled],
      );
      return;
    }
    if (job.inputPath.isEmpty) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logHistoryMissingPath],
      );
      return;
    }

    if (job.isBudgetPaused &&
        state.job?.id == job.id &&
        state.inspectedChapters.isNotEmpty) {
      if (job.phase == TranslationJobPhase.inspection &&
          state.requiresStyleProfileConfirmation) {
        await generateStyleProfile();
      } else {
        await startTranslation(logRetryContinuation: true);
      }
      return;
    }
    final String outputDirectory = _outputDirectoryForRetry(job);
    final bool styleModeMatches =
        job.styleProfileEnabled == null ||
        job.styleProfileEnabled == state.config.styleProfileEnabled;
    final TranslationStyleProfile? preservedStyleProfile =
        job.styleProfileConfirmed && styleModeMatches ? job.styleProfile : null;
    // The phase (not the display string) decides whether the failed job was
    // a translation run: currentChapter is localized now and must not be
    // matched on.
    final bool wasTranslationFailure = _isTranslationRunPhase(job.phase);
    _pendingResumeProgressHint = wasTranslationFailure && job.totalBlocks > 0
        ? _ResumeProgressHint(
            inputPath: job.inputPath,
            // Same phase-aware figure as startTranslation above: a job
            // cancelled during cacheRestoration reports real progress via
            // cachedBlocks, not the stale completedBlocks checkpoint.
            completedBlocks: _confirmedProgressBlocks(job),
            totalBlocks: job.totalBlocks,
            budgetPausedJob: job.isBudgetPaused ? job : null,
          )
        : null;
    _sessionPathRevision += 1;
    _inputPathRevision += 1;
    // Retry restarts from the job's confirmed profile (or empty): drop any
    // in-flight edit markers, they describe the discarded profile.
    _styleFieldsEditedDuringGeneration.clear();
    state = state.copyWith(
      inputPath: job.inputPath,
      outputDirectory: outputDirectory,
      job: null,
      runEstimate: null,
      inspectedChapters: const <InspectedChapter>[],
      styleProfile: preservedStyleProfile ?? TranslationStyleProfile.empty,
      styleProfileConfirmed: preservedStyleProfile != null,
      isGeneratingStyleProfile: false,
      logs: <String>[
        ...state.logs,
        _s.logRetrying(path.basename(job.inputPath)),
      ],
    );
    final bool resumePausedInspection =
        job.isBudgetPaused && job.phase == TranslationJobPhase.inspection;
    await startInspection(
      preservedStyleProfile: preservedStyleProfile,
      // A null selection means "unknown" (jobs written before 1.4.3 have no
      // selectedChapterPaths): fall back to the inspection's recommended
      // selection instead of an empty one that would stall the retry.
      chapterSelection: wasTranslationFailure || job.isBudgetPaused
          ? job.selectedChapterPaths
          : null,
      // A one-off review must not silently buy a new style analysis.
      // Missing profiles can be edited or generated at the confirmation step.
      generateStyle:
          !retryReviewOnce &&
          (!wasTranslationFailure ||
              (job.selectedChapterPaths?.isNotEmpty ?? true)),
      preserveResumeHint: true,
      preservedJobId: resumePausedInspection ? job.id : null,
      preservedApiUsage: resumePausedInspection ? job.apiUsage : null,
    );
    // A cancel requested during style-profile generation does not throw:
    // _generateStyleProfile returns normally on cancellation and
    // startInspection deliberately leaves the inspected job alone, so
    // recheck here — otherwise _retryJob would proceed to startTranslation
    // and silently start a new run the user just cancelled.
    if (!mounted) {
      return;
    }
    if (_cancelRequested) {
      _handleCancellation(const TranslationCancelledException());
      return;
    }
    if (!wasTranslationFailure) {
      _pendingResumeProgressHint = null;
      return;
    }
    if (state.job?.status != TranslationJobStatus.inspected) {
      _pendingResumeProgressHint = null;
      return;
    }
    final selection = job.selectedChapterPaths;
    if (selection == null ||
        selection.isEmpty ||
        selection.any(
          (selected) => !state.inspectedChapters.any(
            (chapter) => chapter.path == selected,
          ),
        )) {
      _pendingResumeProgressHint = null;
      state = state.copyWith(
        logs: <String>[
          ...state.logs,
          selection == null
              ? _s.logRetrySelectionUnknown
              : _s.logRetrySelectionChanged,
        ],
      );
      return;
    }
    final bool readyToTranslate = state.inspectedChapters.any(
      (InspectedChapter chapter) =>
          chapter.includeInTranslation && chapter.blocks.isNotEmpty,
    );
    if (state.job?.status == TranslationJobStatus.inspected &&
        readyToTranslate) {
      // The "continuing" line is appended inside startTranslation at queue
      // time so it always precedes run output; if the style-profile
      // confirmation gate stops startTranslation, it already logs
      // logConfirmStyleBeforeTranslate itself.
      await startTranslation(
        logRetryContinuation: true,
        retryReviewOnce: retryReviewOnce,
      );
      return;
    }
    _pendingResumeProgressHint = null;
  }

  /// Delete only the snapshot confirmed by the user. Recheck after queued
  /// writes and under the store lock so a retry cannot lose its newer entry.
  Future<bool> deleteJobHistoryEntry(TranslationJob snapshot) async {
    bool current() =>
        mounted &&
        !state.isRunActive &&
        !state.isSaving &&
        !state.isSharing &&
        _ownClearTombstoneMs == 0 &&
        state.jobHistory.contains(snapshot) &&
        snapshot.status != TranslationJobStatus.running &&
        snapshot.status != TranslationJobStatus.queued;
    if (!current()) return false;
    await _initialJobHistoryLoad;
    if (!current()) return false;
    final deletion = _pendingHistorySave
        .then((_) async {
          if (!current()) return false;
          final store = historyStore;
          if (store != null &&
              !await store.deleteEntry(
                _inferredInterruptions[snapshot] ?? snapshot,
                clearedAtEpochMs: _lastSeenHistoryClearedAt,
                stillCurrent: current,
              )) {
            return false;
          }
          if (mounted) {
            _inferredInterruptions.remove(snapshot);
            state = state.copyWith(
              jobHistory: [
                for (final item in state.jobHistory)
                  if (!identical(item, snapshot)) item,
              ],
            );
          }
          return true;
        })
        .catchError((Object _) => false);
    _pendingHistorySave = deletion.then<void>((_) {});
    return deletion;
  }

  /// Wait for the clear tombstone to reach disk before signalling success.
  Future<bool> clearJobHistory() async {
    // A run in progress would re-insert its job on the next progress callback
    // and silently undo the clear.
    if (_logIfRunActive(_s.logRunAlreadyActiveGeneric)) {
      return false;
    }
    // P2-#26: wait for the initial history load before deriving the
    // deletion watermark. _maxObservedRunStartedAtUs only covers the file's
    // jobs once the load completes; deriving the watermark earlier lets a
    // clock rollback slip pre-rollback records past the clear.
    await _initialJobHistoryLoad;
    if (mounted && _logIfRunActive(_s.logRunAlreadyActiveGeneric)) return false;
    _historyClearRevision += 1;
    // Our own clear is the newest tombstone by definition; keep it
    // strictly monotonic so a same-millisecond double clear cannot tie.
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    _lastSeenHistoryClearedAt = nowMs > _lastSeenHistoryClearedAt
        ? nowMs
        : _lastSeenHistoryClearedAt + 1;
    // Deletion watermark as a monotonic microsecond logical clock. The
    // deletion decision compares against runStartedAt (microseconds); a
    // millisecond watermark multiplied by 1000 would wrongly retain jobs
    // started in the same millisecond before the clear. Raising it above
    // every timestamp observed so far (and above its own previous value)
    // keeps a clock rollback from making the clear "succeed" while leaving
    // pre-rollback records behind.
    final int nowUs = DateTime.now().microsecondsSinceEpoch;
    int watermarkUs = nowUs;
    if (watermarkUs <= _maxObservedRunStartedAtUs) {
      watermarkUs = _maxObservedRunStartedAtUs + 1;
    }
    if (watermarkUs <= _historyClearWatermarkUs) {
      watermarkUs = _historyClearWatermarkUs + 1;
    }
    _historyClearWatermarkUs = watermarkUs;
    // Set before the clear's save is queued (no await in between): a persist
    // that read the file before this clear must save verbatim (not merge)
    // so it cannot resurrect the entries being cleared. Reset once our
    // clear's save has landed — afterwards the file carries our tombstone
    // and the merge path is safe again. (The initial-history-load await at
    // the top of this method only lets already-queued work settle; the
    // tombstone still precedes every write this clear issues.)
    _ownClearTombstoneMs = _lastSeenHistoryClearedAt;
    _ownClearWatermarkUs = _historyClearWatermarkUs;
    final clearMs = _ownClearTombstoneMs;
    final clearUs = _ownClearWatermarkUs;
    // D3: a clear initiated before dispose must still land its tombstone
    // on disk even if dispose() runs while the initial-load await above
    // is in flight. Skip the state update when disposed (ChangeNotifier
    // throws on state access after dispose), but always do the disk write.
    if (mounted) {
      state = state.copyWith(
        jobHistory: const <TranslationJob>[],
        logs: <String>[...state.logs, _s.logClearedHistory],
      );
    }
    // Wait for the chained save to actually land the tombstone on disk.
    // _pendingHistorySave swallows errors by design (it is a shared chain),
    // so await the error-propagating future instead: on disk failure the
    // "cleared" history would resurrect on next launch, and the user must
    // be told the clear did not stick.
    try {
      final store = historyStore;
      if (store != null) {
        // Capture the clear independently of UI lifetime. Queue it after
        // previous writes, but never wait for/read disposed controller state.
        final save = _pendingHistorySave.then((_) async {
          var candidate = clearMs;
          // Ordinary merged saves must reject stale tombstones. An explicit
          // clear can rebase on that newer file value and try again. Keep
          // this bounded when another instance keeps clearing concurrently.
          for (var attempt = 0; attempt < 3; attempt++) {
            final result = await store.saveMerged(
              clearedAtEpochMs: candidate,
              // The lock-protected read can see runs added by another instance
              // after this clear began. Preserve them rather than erasing the
              // latest file wholesale. The watermark is this clear's original
              // microsecond instant: strict greater-than, units already
              // aligned, and inspection-phase jobs (runStartedAt == 0) are
              // ordered by their ID creation time instead of being dropped
              // as legacy rows. candidate may rebase on another tombstone
              // during retries, but the deletion watermark must remain this
              // clear's original clearUs, or a retry would also delete newly
              // started runs.
              merge: (fileJobs, _) => fileJobs
                  .where((job) => _isJobNewerThanClearUs(job, clearUs))
                  .toList(growable: false),
            );
            if (result.written) {
              return (written: true, fileClearedAt: candidate);
            }
            if (result.fileClearedAt > _lastSeenHistoryClearedAt) {
              _lastSeenHistoryClearedAt = result.fileClearedAt;
            }
            candidate = result.fileClearedAt >= candidate
                ? result.fileClearedAt + 1
                : candidate + 1;
          }
          return (written: false, fileClearedAt: _lastSeenHistoryClearedAt);
        });
        _pendingHistorySave = save.then<void>((_) {}, onError: (_, _) {});
        final result = await save;
        if (result.fileClearedAt > _lastSeenHistoryClearedAt) {
          _lastSeenHistoryClearedAt = result.fileClearedAt;
        }
        if (!result.written) {
          throw StateError('Job history clear was not written.');
        }
      }
    } catch (_) {
      if (mounted) {
        state = state.copyWith(
          logs: <String>[...state.logs, _s.logClearHistoryFailed],
        );
      }
      return false;
    } finally {
      if (_ownClearTombstoneMs == clearMs) {
        _ownClearTombstoneMs = 0;
        _ownClearWatermarkUs = 0;
      }
    }
    return true;
  }

  /// Maps a save-to-Downloads failure to its log line.
  ///
  /// Extracted (and marked test-only) so the SAVE_NO_SPACE → localized
  /// notice mapping stays covered by unit tests: the native bridge cannot
  /// be driven on a desktop test host, but the mapping itself must never
  /// regress to surfacing the raw English native text.
  @visibleForTesting
  String debugSaveErrorLogLine(Object error) =>
      DashboardErrorMessages.formatSaveErrorLogLine(error, _s, _safeErrorText);

  /// Maps a share failure to its log line.
  ///
  /// Extracted (and marked test-only) so the SHARE_NO_SPACE → localized
  /// notice mapping stays covered by unit tests: the native bridge cannot
  /// be driven on a desktop test host, but the mapping itself must never
  /// regress to surfacing the raw English native text.
  @visibleForTesting
  String debugShareErrorLogLine(Object error) =>
      DashboardErrorMessages.formatShareErrorLogLine(error, _s, _safeErrorText);

  /// Maps an openJobOutput share failure to its log line. The no-space case
  /// shares the localized notice with [debugShareErrorLogLine]; other
  /// failures keep this call site's own message.
  @visibleForTesting
  String debugOpenJobOutputErrorLogLine(Object error) =>
      DashboardErrorMessages.formatOpenJobOutputErrorLogLine(
        error,
        _s,
        _safeErrorText,
      );

  Future<String?> _completedOutputPath() async {
    final TranslationJob? job = state.job;
    final String outputPath = job?.outputPath ?? '';
    if (job == null || !job.hasExportableEpub) {
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logNoCompletedEpub],
      );
      return null;
    }

    final File outputFile = File(outputPath);
    final FileSystemEntityType type = await FileSystemEntity.type(outputPath);
    if (!mounted) return null;
    if (type != FileSystemEntityType.file || !await outputFile.exists()) {
      if (!mounted) return null;
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logOutputNotFound(outputPath)],
      );
      return null;
    }

    return mounted ? outputPath : null;
  }

  /// Unique-enough job id: wall-clock millis plus a process-local monotonic
  /// suffix so two jobs created within the same millisecond cannot collide.
  String _newJobId() {
    _jobIdSequence += 1;
    return '${DateTime.now().millisecondsSinceEpoch}-$_jobIdSequence';
  }

  bool _logIfRunActive(String message) {
    if (!state.isRunActive && batch._allowed) {
      return false;
    }
    // Publish the latest progress alongside this interaction and make the
    // next progress event the leading update of a fresh window.
    _progressCoalescer.flush();
    _progressCoalescer.clear();
    state = state.copyWith(logs: <String>[...state.logs, message]);
    return true;
  }

  /// Maps a Windows path observation from the native bridge to a localized
  /// log line. Best-effort: never throws.
  void _logWindowsPathNotice(WindowsPathNotice notice, String? selectedPath) {
    if (!mounted) return;
    final String? message = DashboardErrorMessages.formatWindowsPathNotice(
      notice,
      selectedPath,
      _s,
    );
    if (message != null) {
      state = state.copyWith(logs: <String>[...state.logs, message]);
    }
  }

  String _safeErrorText(Object error) => DashboardErrorMessages.redactErrorText(
    error,
    runApiKey: _runApiKey,
    currentApiKey: state.config.apiKey,
  );

  /// Maps a file-picker failure to its log line. A path the WinForms dialog
  /// itself cannot handle gets an actionable localized message instead of
  /// a raw .NET stack trace; everything else keeps the generic wording.
  @visibleForTesting
  String debugPickErrorLogLine(Object error) =>
      _pickErrorLog(error, _s.logCouldNotSelectEpub);

  String _pickErrorLog(
    Object error,
    String Function(String error) genericLog,
  ) => DashboardErrorMessages.formatPickErrorLogLine(
    error,
    _s,
    genericLog,
    _safeErrorText,
  );

  /// C-M6: surfaces a permanently-denied storage permission (native error
  /// code `PERMISSION_PERMANENTLY_DENIED`) as a log line plus a notice id
  /// the UI can listen on to show a Snackbar whose action opens the system
  /// app-settings screen. Returns true when the error was handled.
  bool _handlePermanentPermissionDenial(Object error) {
    if (!mounted) return false;
    if (error is! PlatformException ||
        error.code != 'PERMISSION_PERMANENTLY_DENIED') {
      return false;
    }
    state = state.copyWith(
      permissionNoticeId: state.permissionNoticeId + 1,
      logs: <String>[...state.logs, _s.storagePermissionPermanentlyDenied],
    );
    return true;
  }

  /// C-M7: starts the Android foreground service that keeps translation
  /// alive under Doze. No-op off Android (also guarded inside the bridge,
  /// so desktop builds pay nothing).
  void _startTranslationForegroundService() {
    if (!PlatformUtils.isAndroid) {
      return;
    }
    _lastFgServicePercent = -1;
    _lastFgServiceChapter = null;
    // The notification Stop action reaches back into Dart through this
    // handler and cancels the run (or whole batch queue) cleanly.
    AndroidServiceBridge.setNotificationCancelHandler(
      batch.running ? batch.stop : requestCancel,
    );
    AndroidServiceBridge.setNotificationPauseHandler(setTranslationPaused);
    if (_foregroundServiceActive &&
        batch.running &&
        _fgServiceRunId.isNotEmpty) {
      unawaited(
        AndroidServiceBridge.updateTranslationNotification(
          progress: 0,
          paused: state.isPaused,
          text: path.basename(state.inputPath),
          runId: _fgServiceRunId,
        ),
      );
      return;
    }
    _foregroundServiceActive = true;
    // Opaque run token so the native side only applies stashed
    // notification updates to the run that produced them.
    _fgServiceRunId = DateTime.now().microsecondsSinceEpoch.toString();
    // Android 15+ may stop the service after ~6h in the background. The
    // process then loses its foreground protection, so the run is wound
    // down through the normal cancel path instead of burning API tokens
    // in a process the system may kill at any moment. Block cache and
    // checkpoints survive, so the user can resume after reopening.
    AndroidServiceBridge.setForegroundServiceTimeoutHandler(() async {
      if (!mounted || !state.isRunActive) {
        return;
      }
      // The native side may have persisted a timeout notice (notifications
      // were disabled, so the final system notification was dropped);
      // consume it now that the live callback arrived, so the next app
      // start doesn't surface the same timeout in-app a second time.
      unawaited(AndroidServiceBridge.consumePendingForegroundServiceTimeout());
      state = state.copyWith(
        logs: <String>[...state.logs, _s.logForegroundServiceTimeout],
      );
      await requestCancel();
    });
    final serviceRunId = _fgServiceRunId;
    unawaited(
      AndroidServiceBridge.startTranslationService(
        title: _s.foregroundServiceTitle,
        text: path.basename(state.inputPath),
        stopLabel: _s.foregroundServiceStopAction,
        pauseLabel: _s.isChinese ? '暂停' : 'Pause',
        resumeLabel: _s.isChinese ? '继续' : 'Resume',
        timeoutText: _s.foregroundServiceTimeoutText,
        runId: serviceRunId,
      ).then((result) {
        if (!result.started && mounted && _fgServiceRunId == serviceRunId) {
          final warning =
              result.status == ForegroundServiceStartStatus.backgroundDenied
              ? _s.logForegroundServiceBackgroundDenied
              : _s.logForegroundServiceStartFailed;
          state = state.copyWith(
            logs: <String>[
              ...state.logs,
              _safeLogText('$warning ${result.error}'),
            ],
          );
        }
      }),
    );
  }

  /// C-M7: throttled notification refresh — every 5% of progress or on
  /// chapter change, so per-block progress callbacks don't spam the channel.
  void _updateTranslationForegroundService(
    TranslationJob job, {
    bool force = false,
  }) {
    if (!PlatformUtils.isAndroid) {
      return;
    }
    final int percent = (job.progress.clamp(0.0, 1.0) * 100).round();
    final String? chapter = job.currentChapter;
    if (!force &&
        percent - _lastFgServicePercent < 5 &&
        chapter == _lastFgServiceChapter) {
      return;
    }
    _lastFgServicePercent = percent;
    _lastFgServiceChapter = chapter;
    unawaited(
      AndroidServiceBridge.updateTranslationNotification(
        progress: percent,
        paused: state.isPaused,
        text: [
          if (state.isPaused) _s.isChinese ? '已暂停' : 'Paused',
          if (job.totalFiles > 0) '${job.completedFiles}/${job.totalFiles}',
          if (chapter != null && chapter.trim().isNotEmpty)
            chapter
          else
            _s.foregroundServiceText,
        ].join(' · '),
        runId: _fgServiceRunId,
      ),
    );
  }

  /// C-M7: stops the foreground service when a run exits or is invalidated,
  /// so completion, failure and cancellation all clean up.
  void _stopTranslationForegroundService({bool allowBatchKeepAlive = false}) {
    if (!PlatformUtils.isAndroid || !_foregroundServiceActive) {
      return;
    }
    if (allowBatchKeepAlive &&
        batch.running &&
        !batch._stop &&
        batch._next != null) {
      return;
    }
    _foregroundServiceActive = false;
    AndroidServiceBridge.setNotificationCancelHandler(null);
    AndroidServiceBridge.setNotificationPauseHandler(null);
    AndroidServiceBridge.setForegroundServiceTimeoutHandler(null);
    unawaited(AndroidServiceBridge.stopTranslationService());
  }

  String _safeLogText(String logLine) {
    return SensitiveText.redact(logLine, configuredApiKey: state.config.apiKey);
  }

  bool _handleCancellation(Object error) {
    // Cancellation is recognized by its signals only: the cooperative
    // TranslationCancelledException checkpoints, and Dio's cancel-type
    // error from the CancelToken that cancelJob() trips for an in-flight
    // request. A genuine failure (bad API key, timeout, quality-gate
    // FormatException, …) is never downgraded to "cancelled" — even when
    // the user hit cancel at the same moment — or the real diagnosis is
    // lost and a retry blindly hits the same wall.
    final bool isCancellationSignal =
        error is TranslationCancelledException ||
        (error is DioException && error.type == DioExceptionType.cancel);
    if (!isCancellationSignal) {
      return false;
    }
    final TranslationJob? currentJob = state.job;
    final TranslationJob cancelledJob = _translationHistoryJob(
      currentJob?.copyWith(
            status: TranslationJobStatus.cancelled,
            currentChapter: _s.jobStatusLabel(TranslationJobStatus.cancelled),
            currentBlock: null,
          ) ??
          TranslationJob(
            id: _newJobId(),
            inputPath: state.inputPath,
            outputPath: state.outputDirectory,
            status: TranslationJobStatus.cancelled,
            progress: 0,
            currentChapter: _s.jobStatusLabel(TranslationJobStatus.cancelled),
          ),
    );
    final bool translationRun = _isTranslationRunPhase(cancelledJob.phase);
    final int progressBlocks = _confirmedProgressBlocks(cancelledJob);
    state = state.copyWith(
      job: cancelledJob,
      jobHistory: _jobHistoryWith(cancelledJob),
      logs: <String>[
        ...state.logs,
        _s.logRunCancelled,
        if (progressBlocks > 0 && translationRun)
          _s.logResumeHint(progressBlocks),
      ],
      actionableError: ActionableErrorFactory.fromMessage(
        translationRun
            ? (state.config.uiLanguage == UiLanguage.chinese
                  ? '翻译已取消'
                  : 'Translation cancelled')
            : (state.config.uiLanguage == UiLanguage.chinese
                  ? '检查已取消'
                  : 'Inspection cancelled'),
        isChinese: state.config.uiLanguage == UiLanguage.chinese,
        preferredKind: translationRun
            ? ActionableErrorKind.retryTranslation
            : ActionableErrorKind.retryInspection,
      ),
    );
    _clearActiveTranslationHistory();
    _translationStopwatch?.stop();
    return true;
  }

  /// Surfaces a persisted foreground-service timeout notice on app start.
  /// When Android 15+ stops the service for exceeding its background time
  /// budget while notifications are disabled, the native side persists the
  /// timeout instead of posting a notification that would be silently
  /// dropped. If the live Dart callback never ran (the process died with
  /// the service), the notice is still pending here: show it in-app once.
  /// The live timeout handler consumes the notice itself, so a timeout
  /// that already wound the run down never shows twice.
  Future<void> _checkPendingForegroundServiceTimeout() async {
    if (!PlatformUtils.isAndroid) {
      return;
    }
    try {
      if (await AndroidServiceBridge.consumePendingForegroundServiceTimeout()) {
        if (!mounted) {
          return;
        }
        state = state.copyWith(
          logs: <String>[
            ...state.logs,
            _s.logForegroundServiceTimeoutRecovered,
          ],
        );
      }
    } catch (_) {
      // Best effort: a missing notice must not fail startup.
    }
  }

  Future<void> _loadSessionPaths() async {
    final SessionPathStore? store = pathStore;
    if (store == null) {
      return;
    }
    final int revisionBeforeLoad = _sessionPathRevision;
    final SessionPathResult paths = await store.load();
    if (!mounted) {
      return;
    }
    if (paths.status != SessionPathStatus.ok ||
        _sessionPathRevision != revisionBeforeLoad ||
        (paths.inputPath.isEmpty && paths.outputDirectory.isEmpty)) {
      return;
    }
    // A remembered EPUB may have been moved, renamed, or deleted between
    // sessions; only restore it when the file still exists. The output
    // directory is restored as-is: translation creates it when missing.
    final bool inputExists =
        paths.inputPath.isNotEmpty && await File(paths.inputPath).exists();
    if (!mounted || _sessionPathRevision != revisionBeforeLoad) return;
    state = state.copyWith(
      inputPath: inputExists ? paths.inputPath : state.inputPath,
      outputDirectory: paths.outputDirectory.isEmpty
          ? state.outputDirectory
          : paths.outputDirectory,
      logs: <String>[
        ...state.logs,
        if (inputExists) _s.logRestoredEpub(path.basename(paths.inputPath)),
        if (!inputExists && paths.inputPath.isNotEmpty)
          _s.logSkippedMissingInputPath(path.basename(paths.inputPath)),
        if (paths.outputDirectory.isNotEmpty)
          _s.logRestoredOutput(paths.outputDirectory),
      ],
    );
    // The picker/drag-drop/manual-entry flows run the Windows path
    // observations; a restored session path used to bypass them and lost
    // the early long-path/OneDrive warning. Fire-and-forget, like the
    // manual-entry flow.
    if (inputExists) {
      unawaited(_observeWindowsPathIfNeeded(paths.inputPath));
    }
    if (paths.outputDirectory.isNotEmpty) {
      unawaited(_observeWindowsPathIfNeeded(paths.outputDirectory));
    }
  }

  void _persistSessionPaths({
    required String inputPath,
    required String outputDirectory,
  }) {
    final SessionPathStore? store = pathStore;
    if (store == null) {
      return;
    }
    _pendingSessionPaths = (
      inputPath: inputPath,
      outputDirectory: outputDirectory,
    );
    if (_isSavingSessionPaths) {
      return;
    }
    _isSavingSessionPaths = true;
    unawaited(_drainSessionPathSaves(store));
  }

  Future<void> _drainSessionPathSaves(SessionPathStore store) async {
    while (_pendingSessionPaths != null) {
      final paths = _pendingSessionPaths!;
      _pendingSessionPaths = null;
      try {
        await store.save(
          inputPath: paths.inputPath,
          outputDirectory: paths.outputDirectory,
        );
      } catch (error) {
        AppLogger.warn('Failed to persist session paths: $error', tag: 'paths');
      }
    }
    _isSavingSessionPaths = false;
  }

  TranslationJob _translationHistoryJob(TranslationJob job) {
    final String? historyJobId = _activeTranslationHistoryJobId;
    return historyJobId == null
        ? job
        : job.copyWith(
            id: historyJobId,
            outputDirectory: _activeTranslationOutputDirectory,
            runStartedAt: _activeTranslationRunStartedAt,
            recordRevision: ++_activeTranslationRecordRevision,
            selectedChapterPaths: _activeTranslationChapterPaths,
          );
  }

  void _clearActiveTranslationHistory() {
    _activeTranslationHistoryJobId = null;
    _activeTranslationRunStartedAt = 0;
    _activeTranslationRecordRevision = 0;
    _activeTranslationOutputDirectory = '';
    _activeTranslationChapterPaths = null;
    _lastProgressHistoryPersistAt = null;
  }

  void _persistProgressHistoryIfDue() {
    final DateTime now = DateTime.now();
    final DateTime? lastPersist = _lastProgressHistoryPersistAt;
    if (lastPersist != null &&
        now.difference(lastPersist) < const Duration(seconds: 1)) {
      return;
    }
    _lastProgressHistoryPersistAt = now;
    _persistJobHistory();
  }

  List<TranslationJob> _jobHistoryWith(
    TranslationJob job, {
    bool persist = true,
  }) {
    if (job.outputDirectory.isEmpty) {
      job = job.copyWith(outputDirectory: state.outputDirectory);
    }
    _noteObservedRunStartedAtUs(job);
    final List<TranslationJob> history = <TranslationJob>[
      job,
      ...state.jobHistory.where(
        (TranslationJob historyJob) => historyJob.id != job.id,
      ),
    ].take(20).toList(growable: false);
    if (persist) {
      _persistJobHistory();
    }
    return history;
  }

  final DashboardEstimateMemoizer _estimateMemoizer =
      DashboardEstimateMemoizer();

  /// Test-only: the memoized static estimate. Regression tests assert that
  /// progress ticks reuse the same instance (no re-scan of the book) while
  /// chapter or chunk-size changes invalidate it.
  @visibleForTesting
  TranslationRunEstimate? get debugStaticEstimateCache =>
      _estimateMemoizer.staticCache;

  TranslationRunEstimate? _buildEstimate({
    List<InspectedChapter>? chapters,
    TranslationConfig? config,
    TranslationJob? job,
  }) => _estimateMemoizer.build(
    sourceChapters: chapters ?? state.inspectedChapters,
    stateChapters: state.inspectedChapters,
    config: config ?? state.config,
    job: job ?? state.job,
    elapsed: _translationStopwatch?.elapsed,
  );

  TranslationJob? _findKnownJob(String jobId) =>
      DashboardJobHistoryHelper.findKnownJob(
        jobId,
        currentJob: state.job,
        jobHistory: state.jobHistory,
      );

  String _outputDirectoryForRetry(TranslationJob job) =>
      DashboardJobHistoryHelper.outputDirectoryForRetry(
        job,
        fallbackDirectory: state.outputDirectory,
      );

  Future<void> _loadJobHistory() async {
    final JobHistoryStore? store = historyStore;
    if (store == null) {
      return;
    }
    final int clearRevisionBeforeLoad = _historyClearRevision;
    final ({List<TranslationJob> jobs, int clearedAt}) loaded = await store
        .loadWithTombstone();
    // Never move the tombstone backwards: a clear that landed while this
    // load was in flight already recorded a newer timestamp, and adopting
    // the stale file value here would let a later persist overwrite a fresh
    // tombstone with 0.
    if (loaded.clearedAt > _lastSeenHistoryClearedAt) {
      _lastSeenHistoryClearedAt = loaded.clearedAt;
    }
    if (!mounted) {
      return;
    }
    final List<TranslationJob> history = loaded.jobs
        .map(_restoreInterruptedJob)
        .toList(growable: false);
    for (final TranslationJob job in history) {
      _noteObservedRunStartedAtUs(job);
    }
    if (_historyClearRevision != clearRevisionBeforeLoad || history.isEmpty) {
      return;
    }
    state = state.copyWith(jobHistory: _mergeJobHistory(history));
  }

  // Restart inference is local UI state, never evidence that another process
  // stopped. Persist the original snapshot until this instance starts a run.
  final Map<TranslationJob, TranslationJob> _inferredInterruptions = {};

  TranslationJob _restoreInterruptedJob(TranslationJob job) {
    if (job.status != TranslationJobStatus.queued &&
        job.status != TranslationJobStatus.running) {
      return job;
    }
    final restored = DashboardJobHistoryHelper.restoreInterruptedJob(
      job,
      strings: _s,
      isTranslationPhase: _isTranslationRunPhase(job.phase),
    );
    _inferredInterruptions[restored] = job;
    return restored;
  }

  List<TranslationJob> _mergeJobHistory(List<TranslationJob> jobs) {
    return DashboardJobHistoryHelper.mergeHistorySnapshots(
      state.jobHistory,
      jobs,
    );
  }

  void _persistJobHistory() {
    unawaited(_persistJobHistoryWithError());
  }

  /// Persists the job history, returning a future that completes with an
  /// error when the write fails (unlike the shared [_pendingHistorySave]
  /// chain, which swallows errors by design so later passes are not
  /// poisoned).
  Future<void> _persistJobHistoryWithError() {
    final JobHistoryStore? store = historyStore;
    if (store == null) {
      return Future<void>.value();
    }
    final Future<void> save = _pendingHistorySave.then<void>(
      (_) => _persistJobHistoryPass(),
      onError: (_) => _persistJobHistoryPass(),
    );
    _pendingHistorySave = save.catchError((_) {});
    return save;
  }

  /// Test-only: runs a single history persistence pass, including the
  /// cross-instance clear-tombstone guard. Chains onto [_pendingHistorySave]
  /// so previously queued saves drain first: the returned future completes
  /// only when no history save is still in flight.
  @visibleForTesting
  Future<void> debugPersistJobHistoryNow() {
    _progressCoalescer.flush();
    if (historyStore == null) {
      return Future<void>.value();
    }
    final Future<void> save = _pendingHistorySave.then<void>(
      (_) => _persistJobHistoryPass(),
      onError: (_) => _persistJobHistoryPass(),
    );
    _pendingHistorySave = save.catchError((_) {});
    return save;
  }

  /// Test-only: waits for in-flight history saves, then disposes. TearDowns
  /// that delete the temp dir must use this instead of [dispose]: a
  /// saveMerged holding the history file open makes Windows fail the
  /// recursive delete with errno 32 (sharing violation).
  @visibleForTesting
  Future<void> debugDispose() async {
    await _pendingHistorySave;
    dispose();
  }

  Future<void> _persistJobHistoryPass() async {
    final JobHistoryStore? store = historyStore;
    if (store == null) {
      return;
    }
    await _initialJobHistoryLoad;
    if (!mounted) {
      return;
    }
    // Snapshot what the merge needs: the merge callback runs inside the
    // store's cross-process lock, so it must be synchronous and cannot read
    // fresh state.
    final List<TranslationJob> memoryJobs = state.jobHistory
        .map((job) => _inferredInterruptions[job] ?? job)
        .toList(growable: false);
    final int ownClearMs = _ownClearTombstoneMs;
    final int ownClearUs = _ownClearWatermarkUs;
    final int lastSeen = _lastSeenHistoryClearedAt;
    final ({bool written, int fileClearedAt}) result = await store.saveMerged(
      clearedAtEpochMs: lastSeen,
      merge: (List<TranslationJob> fileJobs, int fileClearedAt) {
        // Our own in-flight clear: the file still predates it, so its
        // entries are what we just cleared and must not be resurrected.
        // But another instance may have appended jobs after our clear began
        // (a plain save queued before the clear can run after the clear
        // emptied memory): re-apply the clear's "keep jobs newer than the
        // watermark" rule instead of writing memory verbatim, or those new
        // jobs would be silently discarded.
        if (ownClearMs > 0 && fileClearedAt < ownClearMs) {
          final List<TranslationJob> preserved = fileJobs
              .where((job) => _isJobNewerThanClearUs(job, ownClearUs))
              .toList(growable: false);
          return DashboardJobHistoryHelper.mergeHistorySnapshots(
            memoryJobs,
            preserved,
          );
        }
        // Cross-instance append guard (Windows has no single-instance
        // lock): another instance may have added jobs after our last read.
        // The read and the write are serialized by the store's lock, so the
        // merge sees the other instance's latest write instead of
        // discarding it. Completed records outrank stale interrupted copies.
        for (final TranslationJob job in fileJobs) {
          _noteObservedRunStartedAtUs(job);
        }
        return DashboardJobHistoryHelper.mergeHistorySnapshots(
          memoryJobs,
          fileJobs,
        );
      },
    );
    if (result.fileClearedAt > _lastSeenHistoryClearedAt) {
      _lastSeenHistoryClearedAt = result.fileClearedAt;
    }
    if (!result.written && mounted) {
      // Another instance cleared after our last read; the write was refused
      // so the cleared entries stay cleared. Our in-memory entries predate
      // that clear, so they are stale: drop them now — the next persist
      // pass would otherwise write them back and resurrect the cleared
      // history. The active run is unaffected: it is tracked via state.job
      // and re-inserted into the history on completion.
      //
      // P2-#25: drop only the snapshot's entries. Jobs appended to
      // state.jobHistory while the save was in flight are newer than the
      // snapshot and must survive — clearing the whole list would delete
      // a run that just completed.
      if (state.jobHistory.isNotEmpty) {
        final Set<String> snapshotIds = <String>{
          for (final TranslationJob job in memoryJobs) job.id,
        };
        final List<TranslationJob> remaining = state.jobHistory
            .where((job) => !snapshotIds.contains(job.id))
            .toList(growable: false);
        if (remaining.length != state.jobHistory.length) {
          state = state.copyWith(jobHistory: remaining);
        }
      }
    }
  }
}
