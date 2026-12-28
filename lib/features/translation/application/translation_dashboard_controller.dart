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
import '../infrastructure/chapter_selection_store.dart';
import '../infrastructure/batch_draft_store.dart';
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

export '../infrastructure/chapter_selection_store.dart' show ChapterDraftStatus;

part 'batch_queue.dart';
part 'batch_draft.dart';
part 'dashboard_state.dart';
part 'dashboard_file_picker.dart';
part 'dashboard_style_profile.dart';
part 'dashboard_export_actions.dart';
part 'dashboard_foreground_service.dart';
part 'dashboard_history_sync.dart';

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

final chapterSelectionStoreProvider = Provider(
  (ref) => ChapterSelectionStore(),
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
            selectionStore: ref.watch(chapterSelectionStoreProvider),
            batchDraftStore: PlatformUtils.isWindows ? BatchDraftStore() : null,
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

class TranslationDashboardController
    extends StateNotifier<TranslationDashboardState> {
  TranslationDashboardController({
    required this.repository,
    this.historyStore,
    this.editionStore,
    this.pathStore,
    this.selectionStore,
    this.batchDraftStore,
    this.settingsReady,
    this.defaultOutputDirectoryResolver,
    this.epubPickerOverride,
    this.directoryPickerOverride,
    this.windowsPathObserverOverride,
    this.downloadWriter = PlatformUtils.saveToDownloads,
  }) : super(TranslationDashboardState.initial()) {
    _initialJobHistoryLoad = _loadJobHistory();
    _loadSessionPaths();
    _checkPendingForegroundServiceTimeout();
  }

  final TranslationRepository repository;
  final Future<String?> Function({
    required String sourcePath,
    required String displayName,
  })
  downloadWriter;
  final EditionStore? editionStore;
  late final BatchQueue batch = BatchQueue._(this);
  TranslationDashboardState get _snapshot => state;
  set _snapshot(TranslationDashboardState value) => state = value;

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
  final ChapterSelectionStore? selectionStore;
  final BatchDraftStore? batchDraftStore;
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
  String? _activeArchiveDigest;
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
    _saveSelection();
  }

  void _saveSelection({bool reset = false}) {
    final store = selectionStore;
    if (store == null || batch.running) return;
    final chapters = state.inspectedChapters;
    unawaited(
      store.remember(chapters, reset: reset).then((ok) {
        if (!ok && mounted && identical(state.inspectedChapters, chapters)) {
          state = state.copyWith(draftStatus: ChapterDraftStatus.saveFailed);
        }
      }),
    );
  }

  void resetChapterSelection() {
    applyChapterSelectionPreset(ChapterSelectionPreset.recommended);
  }

  /// Apply a confirmed draft as one update, including the fee estimate.
  void selectChapterPaths(Set<String> paths) {
    if (state.isRunActive || state.inspectedChapters.isEmpty) return;
    bool changed = false;
    final next = state.inspectedChapters
        .map((ch) {
          final include =
              paths.contains(ch.path) &&
              (ch.blocks.isNotEmpty || ch.includeInTranslation);
          if (include == ch.includeInTranslation) return ch;
          changed = true;
          return ch.copyWith(includeInTranslation: include);
        })
        .toList(growable: false);
    if (!changed) return;
    state = state.copyWith(
      inspectedChapters: next,
      runEstimate: _buildEstimate(chapters: next),
    );
    _saveSelection();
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
    _saveSelection();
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

  void updateStyleProfile(TranslationStyleProfile profile) =>
      _updateStyleProfileImpl(profile);

  void setStyleProfileField({
    String? primaryGenre,
    String? secondaryGenresCsv,
    String? tone,
    String? sentenceStyle,
    String? constraintsText,
    String? avoidText,
    TranslationStyleConfidence? confidence,
  }) => _setStyleProfileFieldImpl(
    primaryGenre: primaryGenre,
    secondaryGenresCsv: secondaryGenresCsv,
    tone: tone,
    sentenceStyle: sentenceStyle,
    constraintsText: constraintsText,
    avoidText: avoidText,
    confidence: confidence,
  );

  void confirmStyleProfile() => _confirmStyleProfileImpl();

  void clearStyleProfileConfirmation() => _clearStyleProfileConfirmationImpl();

  Future<void> startInspection({
    TranslationStyleProfile? preservedStyleProfile,
    List<String>? chapterSelection,
    String? expectedArchiveDigest,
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
    final manualInspection =
        !preserveResumeHint && chapterSelection == null && !batch.running;
    final reinspection = manualInspection && state.inspectedChapters.isNotEmpty;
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
      final digest = result.chapters.firstOrNull?.sourceIdentity?.sha256;
      final replaced =
          expectedArchiveDigest != null && expectedArchiveDigest != digest;
      final draft = manualInspection && !reinspection && !replaced
          ? await selectionStore?.lookup(result.chapters)
          : null;
      if (!mounted || _isStaleTranslationRun(inspectionGeneration, inputPath)) {
        return;
      }
      if (_cancelRequested) {
        _handleCancellation(const TranslationCancelledException());
        return;
      }
      final paths = replaced
          ? null
          : (draft?.selection ?? chapterSelection?.toSet());
      final profile = replaced ? null : preservedStyleProfile;
      final inspectedChapters = paths == null
          ? result.chapters
          : result.chapters
                .map(
                  (chapter) => chapter.copyWith(
                    includeInTranslation: paths.contains(chapter.path),
                  ),
                )
                .toList();
      final TranslationJob inspectedJob = result.job.copyWith(
        archiveDigest: digest,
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
          initialEstimates: result.chapterEstimates,
        ),
        inspectedChapters: inspectedChapters,
        draftStatus: replaced ? ChapterDraftStatus.changed : draft?.status,
        styleProfile: profile ?? TranslationStyleProfile.empty,
        styleProfileConfirmed:
            profile != null || !state.config.styleProfileEnabled,
        isGeneratingStyleProfile: false,
        actionableError: null,
      );
      if (reinspection) _saveSelection(reset: true);
      if (generateStyle &&
          !replaced &&
          draft?.status != ChapterDraftStatus.changed &&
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
    _activeArchiveDigest =
        state.inspectedChapters.firstOrNull?.sourceIdentity?.sha256;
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
          archiveDigest: _activeArchiveDigest,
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
          warningBlockCount: 0,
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
          archiveDigest: _activeArchiveDigest,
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

  Future<void> exportTranslatedEpub() => _exportTranslatedEpubImpl();

  Future<void> saveTranslatedEpubToDownloads() =>
      _saveTranslatedEpubToDownloadsImpl();

  Future<void> openSavedDownload() => _openSavedDownloadImpl();

  Future<String?> openJobOutput(String jobId) => _openJobOutputImpl(jobId);

  bool interruptedOnRestart(TranslationJob job) =>
      _inferredInterruptions.containsKey(job);

  Future<void> prepareInterruptedJob(TranslationJob job) async {
    if (_isRetrying || batch.running || state.interruptedJob != job) return;
    _isRetrying = true;
    try {
      await _retryJob(
        job.id,
        retryReviewOnce: false,
        retryInspectionLocally: true,
        prepareOnly: job,
      );
    } finally {
      _isRetrying = false;
    }
  }

  Future<void> retryJob(
    String jobId, {
    bool retryReviewOnce = false,
    bool retryInspectionLocally = false,
  }) async {
    if (_isRetrying) {
      return;
    }
    _isRetrying = true;
    try {
      await _retryJob(
        jobId,
        retryReviewOnce: retryReviewOnce,
        retryInspectionLocally: retryInspectionLocally,
      );
    } finally {
      _isRetrying = false;
    }
  }

  Future<bool> deleteJobHistoryEntry(TranslationJob snapshot) =>
      _deleteJobHistoryEntryImpl(snapshot);

  Future<bool> clearJobHistory() => _clearJobHistoryImpl();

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
    List<ChapterEstimate> initialEstimates = const [],
  }) => _estimateMemoizer.build(
    initialEstimates: initialEstimates,
    sourceChapters: chapters ?? state.inspectedChapters,
    stateChapters: state.inspectedChapters,
    config: config ?? state.config,
    job: job ?? state.job,
    elapsed: _translationStopwatch?.elapsed,
  );

  // Restart inference is local UI state, never evidence that another process
  // stopped. Persist the original snapshot until this instance starts a run.
  final Map<TranslationJob, TranslationJob> _inferredInterruptions = {};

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
}
