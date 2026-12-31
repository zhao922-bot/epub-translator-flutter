part of 'translation_dashboard_controller.dart';

extension _DashboardExportActions on TranslationDashboardController {
  String get _editionChanged => _s.isChinese
      ? '译本文件内容已更改。请在译本列表中确认要打开的版本。'
      : 'The exported EPUB has changed. Check the edition before opening it.';

  Future<void> _exportTranslatedEpubImpl() => _useOutput(saving: false);

  Future<void> _saveTranslatedEpubToDownloadsImpl() => _useOutput(saving: true);

  /// The platform picker can outlive the job or the entire dashboard. Never
  /// attach its result to the next book, even if the same path is reused.
  Future<void> _useOutput({required bool saving}) async {
    if (!mounted || (saving ? _isSaving : _isSharing)) return;
    if (saving) {
      _isSaving = true;
    } else {
      _isSharing = true;
    }
    final job = _snapshot.job;
    final identity = _snapshot.outputIdentity;
    bool current() => mounted && _snapshot.outputIdentity == identity;
    _snapshot = _snapshot.copyWith(
      isSharing: _isSharing,
      isSaving: _isSaving,
      clearOutputError: true,
    );
    void failure(String message, {bool missing = false}) {
      if (!current()) return;
      _snapshot = _snapshot.copyWith(
        logs: [..._snapshot.logs, message],
        outputError: (message: message, missing: missing, saving: saving),
      );
    }

    try {
      if (job == null || !job.hasExportableEpub) {
        failure(_s.logNoCompletedEpub, missing: true);
        return;
      }
      final output = job.outputPath;
      if (!await File(output).exists()) {
        if (current()) failure(_s.logOutputNotFound(output), missing: true);
        return;
      }
      if (!await EditionStore.matchesOutput(job)) {
        failure(_editionChanged, missing: true);
        return;
      }
      if (!current()) return;
      final name = path.basename(output);
      final String message;
      String? saved;
      if (saving) {
        saved = await downloadWriter(sourcePath: output, displayName: name);
        if (!current()) return;
        if (saved == null || saved.isEmpty) {
          failure(_s.logDownloadsAndroidOnly);
          return;
        }
        message = _s.logSavedToDownloads(saved);
      } else if (PlatformUtils.isAndroid) {
        await PlatformUtils.shareFile(
          sourcePath: output,
          displayName: name,
          chooserTitle: _s.shareChooserTitle,
        );
        if (!current()) return;
        message = _s.logOpenedShare(name);
      } else {
        final result = await OpenFilex.open(output);
        if (!current()) return;
        if (result.type != ResultType.done) {
          failure(_s.logCouldNotOpenEpub(result.message));
          return;
        }
        message = _s.logOpenedEpub(name);
      }
      _snapshot = _snapshot.copyWith(
        savedDownload: saved,
        logs: [..._snapshot.logs, message],
      );
    } catch (error) {
      if (!current() || _handlePermanentPermissionDenial(error)) return;
      failure(
        saving ? debugSaveErrorLogLine(error) : debugShareErrorLogLine(error),
      );
    } finally {
      if (saving) {
        _isSaving = false;
      } else {
        _isSharing = false;
      }
      if (mounted) {
        _snapshot = _snapshot.copyWith(
          isSaving: _isSaving,
          isSharing: _isSharing,
        );
      }
    }
  }

  Future<void> _openSavedDownloadImpl() async {
    if (!mounted || _isSharing || _isSaving) return;
    final location = _snapshot.savedDownload;
    if (location == null) return;
    final identity = _snapshot.outputIdentity;
    _isSharing = true;
    _snapshot = _snapshot.copyWith(isSharing: true, clearOutputError: true);
    var opened = false;
    try {
      // Legacy Android returns a real absolute path. On newer versions,
      // "Downloads/name.epub" is a label only and must never be opened as a path.
      opened = PlatformUtils.isAndroid && location.startsWith('/')
          ? (await OpenFilex.open(
                  location,
                  type: 'application/epub+zip',
                )).type ==
                ResultType.done
          : await NativePlatformBridge.openSavedDownload(location);
    } catch (_) {
      // The reader may have been uninstalled or the file moved.
    } finally {
      _isSharing = false;
      if (mounted) _snapshot = _snapshot.copyWith(isSharing: false);
    }
    if (!opened &&
        mounted &&
        _snapshot.outputIdentity == identity &&
        _snapshot.savedDownload == location) {
      final message = _s.openDownloadFailed;
      _snapshot = _snapshot.copyWith(
        logs: [..._snapshot.logs, message],
        outputError: (message: message, missing: true, saving: false),
      );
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
      if (!await EditionStore.matchesOutput(job)) {
        return failure(_editionChanged);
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
}
