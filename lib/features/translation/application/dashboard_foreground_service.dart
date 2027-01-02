part of 'translation_dashboard_controller.dart';

extension _DashboardForegroundService on TranslationDashboardController {
  /// A foreground run owns the engine even if Android destroys its Activity.
  void _startTranslationForegroundService() {
    if (!AndroidServiceBridge.isSupported) {
      return;
    }
    _lastFgServicePercent = -1;
    _lastFgServiceChapter = null;
    if (_foregroundServiceActive &&
        batch.running &&
        _fgServiceRunId.isNotEmpty) {
      unawaited(
        AndroidServiceBridge.updateTranslationNotification(
          progress: 0,
          paused: _snapshot.isPaused || batch.pauseRequested,
          text: path.basename(_snapshot.inputPath),
          runId: _fgServiceRunId,
        ),
      );
      return;
    }
    _foregroundServiceActive = true;
    AndroidServiceBridge.setNotificationCancelHandler(
      batch.running ? batch.stop : requestCancel,
    );
    AndroidServiceBridge.setNotificationPauseHandler((paused) async {
      if (!batch.running) return setTranslationPaused(paused);
      if (batch.pauseRequested != paused) await batch.togglePause();
    });
    // Opaque run token so the native side only applies stashed
    // notification updates to the run that produced them.
    _fgServiceRunId = _newJobId();
    // Android 15+ may stop the service after ~6h in the background. The
    // process then loses its foreground protection, so the run is wound
    // down through the normal cancel path instead of burning API tokens
    // in a process the system may kill at any moment. Block cache and
    // checkpoints survive, so the user can resume after reopening.
    AndroidServiceBridge.setForegroundServiceTimeoutHandler(
      () => _interruptTranslationService(timedOut: true),
      onLost: () => _interruptTranslationService(timedOut: false),
    );
    final serviceRunId = _fgServiceRunId;
    unawaited(
      AndroidServiceBridge.startTranslationService(
        title: _s.foregroundServiceTitle,
        text: path.basename(_snapshot.inputPath),
        stopLabel: _s.foregroundServiceStopAction,
        pauseLabel: TaskStatusStrings(_s.isChinese).pause,
        resumeLabel: TaskStatusStrings(_s.isChinese).resume,
        timeoutText: _s.foregroundServiceTimeoutText,
        runId: serviceRunId,
      ).then((result) {
        if (!result.started && mounted && _fgServiceRunId == serviceRunId) {
          _stopTranslationForegroundService();
          final warning =
              result.status == ForegroundServiceStartStatus.backgroundDenied
              ? _s.logForegroundServiceBackgroundDenied
              : _s.logForegroundServiceStartFailed;
          _snapshot = _snapshot.copyWith(
            logs: <String>[
              ..._snapshot.logs,
              _safeLogText('$warning ${result.error}'),
            ],
          );
        }
      }),
    );
  }

  Future<void> _interruptTranslationService({required bool timedOut}) async {
    if (!mounted || (!batch.running && !_snapshot.isRunActive)) return;
    if (timedOut) {
      // A detached engine cannot show its final log. The host keeps the
      // pending notice in that case so it survives the next cold start.
      unawaited(AndroidServiceBridge.consumePendingForegroundServiceTimeout());
    }
    _snapshot = _snapshot.copyWith(
      logs: [
        ..._snapshot.logs,
        timedOut ? _s.logForegroundServiceTimeout : _s.logForegroundServiceLost,
      ],
    );
    // A queue can be waiting between books, with no active dashboard job.
    if (batch.running) {
      await batch.stop();
    } else {
      await requestCancel();
    }
  }

  /// Throttled notification refresh — every 5% of progress or on
  /// chapter change, so per-block progress callbacks don't spam the channel.
  void _updateTranslationForegroundService(
    TranslationJob job, {
    bool force = false,
  }) {
    if (!_foregroundServiceActive) {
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
    final paused = _snapshot.isPaused || batch.pauseRequested;
    unawaited(
      AndroidServiceBridge.updateTranslationNotification(
        progress: percent,
        paused: paused,
        text: [
          if (paused) TaskStatusStrings(_s.isChinese).paused,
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

  /// Keep the service across book boundaries. The queue releases it once
  /// its final draft and the last job's history have settled.
  void _stopTranslationForegroundService({bool allowBatchKeepAlive = false}) {
    if (!_foregroundServiceActive) {
      return;
    }
    if (allowBatchKeepAlive && batch.running) {
      return;
    }
    _foregroundServiceActive = false;
    AndroidServiceBridge.setNotificationCancelHandler(null);
    AndroidServiceBridge.setNotificationPauseHandler(null);
    AndroidServiceBridge.setForegroundServiceTimeoutHandler(null);
    unawaited(
      AndroidServiceBridge.stopTranslationService(
        pendingWrites: Future.wait([_pendingHistorySave, batch.draftFlushed]),
      ),
    );
  }

  /// Surfaces a persisted foreground-service timeout notice on app start.
  /// When Android 15+ stops the service for exceeding its background time
  /// budget while notifications are disabled, the native side persists the
  /// timeout instead of posting a notification that would be silently
  /// dropped. If the live Dart callback never ran (the process died with
  /// the service), the notice is still pending here: show it in-app once.
  /// A live callback consumes this notice only with an attached screen.
  Future<void> _checkPendingForegroundServiceTimeout() async {
    if (!AndroidServiceBridge.isSupported) {
      return;
    }
    try {
      if (await AndroidServiceBridge.consumePendingForegroundServiceTimeout()) {
        if (!mounted) {
          return;
        }
        _snapshot = _snapshot.copyWith(
          logs: <String>[
            ..._snapshot.logs,
            _s.logForegroundServiceTimeoutRecovered,
          ],
        );
      }
    } catch (error) {
      // Best effort: a missing notice must not fail startup.
      AppLogger.warn(
        'Pending foreground-service timeout check failed (${error.runtimeType}); ignoring.',
        tag: 'dashboard',
      );
    }
  }
}
