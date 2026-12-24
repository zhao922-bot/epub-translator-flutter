part of 'translation_dashboard_controller.dart';

extension _DashboardForegroundService on TranslationDashboardController {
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
          paused: _snapshot.isPaused,
          text: path.basename(_snapshot.inputPath),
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
      if (!mounted || !_snapshot.isRunActive) {
        return;
      }
      // The native side may have persisted a timeout notice (notifications
      // were disabled, so the final system notification was dropped);
      // consume it now that the live callback arrived, so the next app
      // start doesn't surface the same timeout in-app a second time.
      unawaited(AndroidServiceBridge.consumePendingForegroundServiceTimeout());
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, _s.logForegroundServiceTimeout],
      );
      await requestCancel();
    });
    final serviceRunId = _fgServiceRunId;
    unawaited(
      AndroidServiceBridge.startTranslationService(
        title: _s.foregroundServiceTitle,
        text: path.basename(_snapshot.inputPath),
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
        paused: _snapshot.isPaused,
        text: [
          if (_snapshot.isPaused) _s.isChinese ? '已暂停' : 'Paused',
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
