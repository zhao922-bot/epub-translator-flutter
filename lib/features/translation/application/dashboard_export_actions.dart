part of 'translation_dashboard_controller.dart';

extension _DashboardExportActions on TranslationDashboardController {
  Future<void> _exportTranslatedEpubImpl() async {
    // H2: synchronous re-entrancy guard — a rapid double-tap cannot open two
    // share sheets / produce duplicate files. Doubled with the native
    // in-flight guard (Track B). UI also disables the button via
    // _snapshot.isSharing.
    if (_isSharing) {
      return;
    }
    _isSharing = true;
    _snapshot = _snapshot.copyWith(isSharing: true);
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
          _snapshot = _snapshot.copyWith(
            logs: <String>[
              ..._snapshot.logs,
              _s.logOpenedShare(path.basename(outputPath)),
            ],
          );
          return;
        }

        final OpenResult result = await OpenFilex.open(outputPath);
        if (!mounted) {
          return;
        }
        _snapshot = _snapshot.copyWith(
          logs: <String>[
            ..._snapshot.logs,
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
        _snapshot = _snapshot.copyWith(
          logs: <String>[..._snapshot.logs, debugShareErrorLogLine(error)],
        );
      }
    } finally {
      _isSharing = false;
      if (mounted) {
        _snapshot = _snapshot.copyWith(isSharing: false);
      }
    }
  }

  Future<void> _saveTranslatedEpubToDownloadsImpl() async {
    // H2: same double-tap guard as export; UI disables via _snapshot.isSaving.
    if (_isSaving) {
      return;
    }
    _isSaving = true;
    _snapshot = _snapshot.copyWith(isSaving: true);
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
        _snapshot = _snapshot.copyWith(
          logs: <String>[
            ..._snapshot.logs,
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
        _snapshot = _snapshot.copyWith(
          logs: <String>[..._snapshot.logs, debugSaveErrorLogLine(error)],
        );
      }
    } finally {
      _isSaving = false;
      if (mounted) {
        _snapshot = _snapshot.copyWith(isSaving: false);
      }
    }
  }

  /// Returns a localized failure for callers that do not display dashboard logs.
  Future<String?> _openJobOutputImpl(String jobId) async {
    if (!mounted || _isSharing) return null;
    _isSharing = true;
    _snapshot = _snapshot.copyWith(isSharing: true);
    String failure(String message) {
      if (mounted) {
        _snapshot = _snapshot.copyWith(
          logs: <String>[..._snapshot.logs, message],
        );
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
          _snapshot = _snapshot.copyWith(
            logs: <String>[
              ..._snapshot.logs,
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
      _snapshot = _snapshot.copyWith(
        logs: <String>[
          ..._snapshot.logs,
          _s.logOpenedEpub(path.basename(outputPath)),
        ],
      );
      return null;
    } catch (error) {
      if (!mounted) return null;
      if (_handlePermanentPermissionDenial(error)) return _snapshot.logs.last;
      return failure(debugOpenJobOutputErrorLogLine(error));
    } finally {
      _isSharing = false;
      if (mounted) _snapshot = _snapshot.copyWith(isSharing: false);
    }
  }

  Future<String?> _completedOutputPath() async {
    final TranslationJob? job = _snapshot.job;
    final String outputPath = job?.outputPath ?? '';
    if (job == null || !job.hasExportableEpub) {
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, _s.logNoCompletedEpub],
      );
      return null;
    }

    final File outputFile = File(outputPath);
    final FileSystemEntityType type = await FileSystemEntity.type(outputPath);
    if (!mounted) return null;
    if (type != FileSystemEntityType.file || !await outputFile.exists()) {
      if (!mounted) return null;
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, _s.logOutputNotFound(outputPath)],
      );
      return null;
    }

    return mounted ? outputPath : null;
  }
}
