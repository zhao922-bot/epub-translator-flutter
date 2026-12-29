import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum ForegroundServiceStartStatus { success, backgroundDenied, failed }

class ForegroundServiceStartResult {
  const ForegroundServiceStartResult.success()
    : status = ForegroundServiceStartStatus.success,
      error = null,
      stackTrace = null;

  const ForegroundServiceStartResult._failure(
    this.status,
    this.error,
    this.stackTrace,
  );

  final ForegroundServiceStartStatus status;
  final Object? error;
  final StackTrace? stackTrace;

  bool get started => status == ForegroundServiceStartStatus.success;
}

/// Lightweight Android-only [MethodChannel] wrapper for the translation
/// foreground service and the system app-settings deep link.
///
/// The native side (Track B) implements `startTranslationService`,
/// `updateTranslationNotification`, `stopTranslationService` and
/// `openAppSettings` on the same channel the export calls already use.
/// Every method is guarded by [Platform.isAndroid] and wrapped in try/catch
/// so a channel failure (or a not-yet-updated native side) never disturbs
/// the main flow.
class AndroidServiceBridge {
  const AndroidServiceBridge._();

  static const MethodChannel _channel = MethodChannel(
    'epub_translator_flutter/android_export',
  );

  @visibleForTesting
  static bool debugUseAndroidChannel = false;

  static bool get isSupported =>
      !kIsWeb && (Platform.isAndroid || (kDebugMode && debugUseAndroidChannel));

  static String? _notificationRunId;
  static bool _interrupted = false;
  static bool _paused = false;
  static int _pauseRevision = 0;
  static (String, int)? _pendingPauseRequest;

  static Future<bool> _forCurrentService(String method) async {
    final runId = _notificationRunId;
    if (!isSupported || _interrupted || runId == null) return false;
    try {
      final ok = await _channel
          .invokeMethod<bool>(method, {'runId': runId})
          .timeout(const Duration(seconds: 2));
      return ok == true && !_interrupted && _notificationRunId == runId;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isTranslationServiceRunning() =>
      _forCurrentService('isTranslationServiceRunning');

  static Future<bool> moveTranslationToBackground() =>
      _forCurrentService('moveTranslationToBackground');

  /// Opens the system app-info/settings screen so the user can re-grant a
  /// permanently denied permission.
  static Future<void> openAppSettings() async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('openAppSettings');
    } catch (_) {
      // Best effort only: the settings screen is a convenience shortcut.
    }
  }

  /// Starts the foreground service for a user-initiated translation.
  /// [pauseLabel] and [resumeLabel] default to Android's localized resources.
  /// [stopLabel] and [timeoutText] are shown on the notification's Stop
  /// action and on the final message if Android 15+ stops the service for
  /// exceeding its background time budget. [runId] is an opaque Dart-side
  /// run token; the native side tags stashed notification updates with it
  /// so a start only consumes updates from its own run.
  ///
  /// Classifies failures and preserves the exception and stack trace so the
  /// caller can warn about missing keep-alive without stopping translation.
  static Future<ForegroundServiceStartResult> startTranslationService({
    required String title,
    required String text,
    required String stopLabel,
    required String timeoutText,
    required String runId,
    String? pauseLabel,
    String? resumeLabel,
  }) async {
    if (!isSupported) {
      return const ForegroundServiceStartResult.success();
    }
    if (_notificationRunId != runId) {
      _notificationRunId = runId;
      _interrupted = false;
      _paused = false;
      _pauseRevision = 0;
      _pendingPauseRequest = null;
    }
    final result = await runStartRequest(
      () => _channel.invokeMethod<void>('startTranslationService', {
        'title': title,
        'text': text,
        'stopLabel': stopLabel,
        'pauseLabel': ?pauseLabel,
        'resumeLabel': ?resumeLabel,
        'timeoutText': timeoutText,
        'runId': runId,
      }),
    );
    if (!result.started && _notificationRunId == runId) {
      _notificationRunId = null;
      _pendingPauseRequest = null;
    }
    return result;
  }

  /// Executes the same error-handling path on and off Android.
  @visibleForTesting
  static Future<ForegroundServiceStartResult> runStartRequest(
    Future<void> Function() request,
  ) async {
    try {
      await request();
      return const ForegroundServiceStartResult.success();
    } catch (error, stackTrace) {
      return ForegroundServiceStartResult._failure(
        error is PlatformException && isBackgroundStartDenied(error)
            ? ForegroundServiceStartStatus.backgroundDenied
            : ForegroundServiceStartStatus.failed,
        error,
        stackTrace,
      );
    }
  }

  /// Whether [error] is the distinct "background start denied" failure
  /// (see the native START_SERVICE_BACKGROUND_DENIED code). Pure so it can
  /// be unit tested off Android.
  @visibleForTesting
  static bool isBackgroundStartDenied(PlatformException error) {
    return error.code == 'START_SERVICE_BACKGROUND_DENIED';
  }

  /// Throttled progress refresh for the foreground-service notification.
  /// [progress] is 0-100. [runId] must match the run token passed to
  /// [startTranslationService]. Send [paused] whenever the actual state
  /// changes, even when progress and chapter haven't changed.
  static Future<void> updateTranslationNotification({
    required int progress,
    required String text,
    required String runId,
    bool paused = false,
  }) async {
    if (!isSupported || _interrupted || runId != _notificationRunId) {
      return;
    }
    // A tap remains valid across progress updates, but not across a full
    // pause/resume cycle that happens to show the same button again.
    if (paused != _paused) {
      _paused = paused;
      _pauseRevision++;
    }
    try {
      await _channel.invokeMethod<void>('updateTranslationNotification', {
        'progress': progress.clamp(0, 100),
        'paused': paused,
        'pauseRevision': _pauseRevision,
        'text': text,
        'runId': runId,
      });
    } catch (_) {
      // Stale notification text is harmless.
    }
  }

  /// Release the run only after its final writes. On a detached Android
  /// host the native side can destroy the engine as soon as this arrives.
  static Future<void> stopTranslationService({
    Future<void>? pendingWrites,
  }) async {
    final runId = _notificationRunId;
    if (!isSupported || runId == null) return;
    _notificationRunId = null;
    _pendingPauseRequest = null;
    if (pendingWrites != null) {
      try {
        await pendingWrites.timeout(const Duration(seconds: 10));
      } catch (_) {
        // Storage errors are reported by the store. Never strand a service.
      }
    }
    try {
      await _channel.invokeMethod<void>('stopTranslationService', {
        'runId': runId,
      });
    } catch (_) {
      // Nothing to clean up on the Dart side.
    }
  }

  /// Reads and clears the persisted foreground-service timeout notice.
  /// The native side sets it when Android 15+ stops the service for
  /// exceeding its background time budget *while notifications are
  /// disabled*: the final system notification would be silently dropped, so
  /// the next app start surfaces the timeout in-app instead. Returns true
  /// when such a notice was pending. Clearing on read keeps it from
  /// showing twice.
  static Future<bool> consumePendingForegroundServiceTimeout() async {
    if (!isSupported) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>(
            'consumePendingForegroundServiceTimeout',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Registers (or clears) the handler for the notification Stop action.
  /// The native side invokes `cancelTranslationFromNotification` when the
  /// user taps Stop on the foreground-service notification; the handler
  /// should cancel the run through the normal cancel path. Safe to call
  /// when no run is active — the handler just won't be invoked then.
  static void setNotificationCancelHandler(Future<void> Function()? handler) {
    if (!isSupported) {
      return;
    }
    _cancelHandler = handler;
    _syncMethodCallHandler();
  }

  /// Requests a specific state (true to pause, false to resume). The
  /// controller confirms the result via [updateTranslationNotification].
  static void setNotificationPauseHandler(
    Future<void> Function(bool paused)? handler,
  ) {
    if (!isSupported) {
      return;
    }
    _pauseHandler = handler;
    _syncMethodCallHandler();
  }

  static Future<void> _handlePauseRequest(Object? arguments) async {
    final handler = _pauseHandler;
    final runId = _notificationRunId;
    if (handler == null || runId == null || arguments is! Map) return;
    final target = arguments['paused'];
    final request = (runId, _pauseRevision);
    if (arguments['runId'] != runId ||
        arguments['pauseRevision'] != _pauseRevision ||
        target is! bool ||
        target == _paused ||
        _pendingPauseRequest == request) {
      return;
    }
    _pendingPauseRequest = request;
    try {
      await handler(target);
    } finally {
      if (_pendingPauseRequest == request) _pendingPauseRequest = null;
    }
  }

  /// Registers (or clears) the handler invoked when Android 15+ stops the
  /// foreground service for exceeding its background time budget
  /// (~6h). The handler should wind the run down promptly — the process
  /// lost its foreground protection and may be killed at any moment, so
  /// continuing to burn API tokens is unsafe.
  static void setForegroundServiceTimeoutHandler(
    Future<void> Function()? handler, {
    Future<void> Function()? onLost,
  }) {
    if (!isSupported) {
      return;
    }
    _timeoutHandler = handler;
    _lostHandler = onLost;
    _syncMethodCallHandler();
  }

  static Future<void> Function()? _cancelHandler;
  static Future<void> Function(bool paused)? _pauseHandler;
  static Future<void> Function()? _timeoutHandler;
  static Future<void> Function()? _lostHandler;

  /// Keeps a single dispatching method-call handler installed exactly while
  /// at least one native-to-Dart callback is registered.
  static void _syncMethodCallHandler() {
    if (_cancelHandler == null &&
        _pauseHandler == null &&
        _timeoutHandler == null &&
        _lostHandler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((MethodCall call) async {
      // The Android receiver checks the notification token, but a newer run
      // can start while the message is in transit. Require a matching token.
      final args = call.arguments;
      if (_interrupted ||
          _notificationRunId == null ||
          args is! Map ||
          args['runId'] != _notificationRunId) {
        return;
      }
      switch (call.method) {
        case 'cancelTranslationFromNotification':
          await _cancelHandler?.call();
        case 'setTranslationPausedFromNotification':
          await _handlePauseRequest(call.arguments);
        case 'foregroundServiceTimeout':
          _interrupted = true;
          await (_timeoutHandler ?? _cancelHandler)?.call();
        case 'foregroundServiceLost':
          _interrupted = true;
          await (_lostHandler ?? _cancelHandler)?.call();
      }
    });
  }
}
