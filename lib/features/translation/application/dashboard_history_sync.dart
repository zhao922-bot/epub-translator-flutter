part of 'translation_dashboard_controller.dart';

extension _DashboardHistorySync on TranslationDashboardController {
  Future<void> _retryJob(
    String jobId, {
    required bool retryReviewOnce,
    required bool retryInspectionLocally,
    TranslationJob? prepareOnly,
  }) async {
    if (!await _waitForSettingsReady()) {
      return;
    }
    if (_logIfRunActive(_s.logRetryWait)) {
      return;
    }
    final TranslationJob? job = _findKnownJob(jobId);
    if (prepareOnly != null &&
        (job != prepareOnly ||
            _snapshot.interruptedJob != prepareOnly ||
            batch.running)) {
      return;
    }
    if (job == null) {
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, _s.logHistoryNotFound],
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
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, _s.logOnlyFailedOrCancelled],
      );
      return;
    }
    if (job.inputPath.isEmpty) {
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, _s.logHistoryMissingPath],
      );
      return;
    }

    if (job.isBudgetPaused &&
        _snapshot.job?.id == job.id &&
        _snapshot.inspectedChapters.isNotEmpty) {
      if (job.phase == TranslationJobPhase.inspection &&
          _snapshot.requiresStyleProfileConfirmation) {
        await generateStyleProfile();
      } else {
        await startTranslation(logRetryContinuation: true);
      }
      return;
    }
    final String outputDirectory = _outputDirectoryForRetry(job);
    final bool styleModeMatches =
        job.styleProfileEnabled == null ||
        job.styleProfileEnabled == _snapshot.config.styleProfileEnabled;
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
    _snapshot = _snapshot.copyWith(
      inputPath: job.inputPath,
      outputDirectory: outputDirectory,
      job: null,
      runEstimate: null,
      inspectedChapters: const <InspectedChapter>[],
      styleProfile: preservedStyleProfile ?? TranslationStyleProfile.empty,
      styleProfileConfirmed: preservedStyleProfile != null,
      isGeneratingStyleProfile: false,
      logs: <String>[
        ..._snapshot.logs,
        _s.logRetrying(path.basename(job.inputPath)),
      ],
    );
    final bool resumePausedInspection =
        job.isBudgetPaused && job.phase == TranslationJobPhase.inspection;
    final bool localInspectionRetry =
        retryInspectionLocally && !wasTranslationFailure && !job.isBudgetPaused;
    await startInspection(
      preservedStyleProfile: preservedStyleProfile,
      expectedArchiveDigest: wasTranslationFailure || job.isBudgetPaused
          ? job.archiveDigest
          : null,
      // A null selection means "unknown" (jobs written before 1.4.3 have no
      // selectedChapterPaths): fall back to the inspection's recommended
      // selection instead of an empty one that would stall the retry.
      chapterSelection: wasTranslationFailure || job.isBudgetPaused
          ? job.selectedChapterPaths
          : null,
      // A one-off review or local retry must not buy a new style analysis.
      // Missing profiles can be edited or generated at the confirmation step.
      generateStyle:
          prepareOnly == null &&
          !retryReviewOnce &&
          !localInspectionRetry &&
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
    if (_snapshot.draftStatus == ChapterDraftStatus.changed) {
      _pendingResumeProgressHint = null;
      return;
    }
    if (!wasTranslationFailure) {
      _pendingResumeProgressHint = null;
      return;
    }
    if (_snapshot.job?.status != TranslationJobStatus.inspected) {
      _pendingResumeProgressHint = null;
      return;
    }
    final selection = job.selectedChapterPaths;
    if (selection == null ||
        selection.isEmpty ||
        selection.any(
          (selected) => !_snapshot.inspectedChapters.any(
            (chapter) => chapter.path == selected,
          ),
        )) {
      _pendingResumeProgressHint = null;
      _snapshot = _snapshot.copyWith(
        resumePreparation: selection == null
            ? ResumePreparation.unknownSelection
            : ResumePreparation.changedSelection,
        logs: <String>[
          ..._snapshot.logs,
          selection == null
              ? _s.logRetrySelectionUnknown
              : _s.logRetrySelectionChanged,
        ],
      );
      return;
    }
    if (prepareOnly != null) {
      _snapshot = _snapshot.copyWith(
        resumePreparation: ResumePreparation.sameSelection,
      );
      return;
    }
    final bool readyToTranslate = _snapshot.inspectedChapters.any(
      (InspectedChapter chapter) =>
          chapter.includeInTranslation && chapter.blocks.isNotEmpty,
    );
    if (_snapshot.job?.status == TranslationJobStatus.inspected &&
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
  Future<bool> _deleteJobHistoryEntryImpl(TranslationJob snapshot) async {
    bool current() =>
        mounted &&
        !_snapshot.isRunActive &&
        !_snapshot.isSaving &&
        !_snapshot.isSharing &&
        _ownClearTombstoneMs == 0 &&
        _snapshot.jobHistory.contains(snapshot) &&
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
            _snapshot = _snapshot.copyWith(
              jobHistory: [
                for (final item in _snapshot.jobHistory)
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
  Future<bool> _clearJobHistoryImpl() async {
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
      _snapshot = _snapshot.copyWith(
        jobHistory: const <TranslationJob>[],
        logs: <String>[..._snapshot.logs, _s.logClearedHistory],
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
        // previous writes, but never wait for/read disposed controller _snapshot.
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
                  .where(
                    (job) =>
                        TranslationDashboardController._isJobNewerThanClearUs(
                          job,
                          clearUs,
                        ),
                  )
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
        _snapshot = _snapshot.copyWith(
          logs: <String>[..._snapshot.logs, _s.logClearHistoryFailed],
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
    _snapshot = _snapshot.copyWith(
      inputPath: inputExists ? paths.inputPath : _snapshot.inputPath,
      outputDirectory: paths.outputDirectory.isEmpty
          ? _snapshot.outputDirectory
          : paths.outputDirectory,
      logs: <String>[
        ..._snapshot.logs,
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
            archiveDigest: _activeArchiveDigest,
          );
  }

  void _clearActiveTranslationHistory() {
    _activeTranslationHistoryJobId = null;
    _activeTranslationRunStartedAt = 0;
    _activeTranslationRecordRevision = 0;
    _activeTranslationOutputDirectory = '';
    _activeTranslationChapterPaths = null;
    _activeArchiveDigest = null;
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

  TranslationJob? _findKnownJob(String jobId) =>
      DashboardJobHistoryHelper.findKnownJob(
        jobId,
        currentJob: _snapshot.job,
        jobHistory: _snapshot.jobHistory,
      );

  String _outputDirectoryForRetry(TranslationJob job) =>
      DashboardJobHistoryHelper.outputDirectoryForRetry(
        job,
        fallbackDirectory: _snapshot.outputDirectory,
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
    _snapshot = _snapshot.copyWith(jobHistory: _mergeJobHistory(history));
  }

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
      _snapshot.jobHistory,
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
    // fresh _snapshot.
    final List<TranslationJob> memoryJobs = _snapshot.jobHistory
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
              .where(
                (job) => TranslationDashboardController._isJobNewerThanClearUs(
                  job,
                  ownClearUs,
                ),
              )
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
      // history. The active run is unaffected: it is tracked via _snapshot.job
      // and re-inserted into the history on completion.
      //
      // P2-#25: drop only the snapshot's entries. Jobs appended to
      // _snapshot.jobHistory while the save was in flight are newer than the
      // snapshot and must survive — clearing the whole list would delete
      // a run that just completed.
      if (_snapshot.jobHistory.isNotEmpty) {
        final Set<String> snapshotIds = <String>{
          for (final TranslationJob job in memoryJobs) job.id,
        };
        final List<TranslationJob> remaining = _snapshot.jobHistory
            .where((job) => !snapshotIds.contains(job.id))
            .toList(growable: false);
        if (remaining.length != _snapshot.jobHistory.length) {
          _snapshot = _snapshot.copyWith(jobHistory: remaining);
        }
      }
    }
  }
}
