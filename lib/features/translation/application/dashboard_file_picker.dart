part of 'translation_dashboard_controller.dart';

extension _DashboardFilePicker on TranslationDashboardController {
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
        _snapshot = _snapshot.copyWith(
          logs: <String>[
            ..._snapshot.logs,
            _pickErrorLog(error, _s.logCouldNotSelectDirectory),
          ],
        );
      }
      return null;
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
      _snapshot = _snapshot.copyWith(
        logs: <String>[
          ..._snapshot.logs,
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

  Future<void> _pickOutputDirectoryGuarded() async {
    if (!PlatformUtils.supportsDirectoryPicker) {
      _sessionPathRevision += 1;
      final String? outputDirectory = await _tryDefaultOutputDirectory(
        _snapshot.inputPath,
      );
      if (!mounted ||
          outputDirectory == null ||
          _logIfRunActive(_s.logChangeOutputAfterRun)) {
        return;
      }
      _snapshot = _snapshot.copyWith(
        outputDirectory: outputDirectory,
        logs: <String>[
          ..._snapshot.logs,
          _s.logAndroidOutputDir(outputDirectory),
        ],
      );
      // The fallback is a user-selected session destination too: changing only
      // UI state would restore the previous directory on the next launch.
      // Use the same coalesced, fire-and-forget write as manual entry.
      _persistSessionPaths(
        inputPath: _snapshot.inputPath,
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
      _snapshot = _snapshot.copyWith(
        logs: <String>[
          ..._snapshot.logs,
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
    _snapshot = _snapshot.copyWith(
      outputDirectory: selectedDirectory,
      logs: <String>[
        ..._snapshot.logs,
        _s.logSelectedOutput(selectedDirectory),
      ],
    );
    // Picker and manual entry must remember the same session paths; otherwise
    // a successful native selection disappears as soon as the app restarts.
    _persistSessionPaths(
      inputPath: _snapshot.inputPath,
      outputDirectory: selectedDirectory,
    );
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
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, _s.logChooseEpubFile],
      );
      return false;
    }

    _sessionPathRevision += 1;
    final int inputPathRevision = ++_inputPathRevision;
    final String? inferredOutput = _snapshot.outputDirectory.isEmpty
        ? await _tryDefaultOutputDirectory(
            normalizedPath,
            isCurrent: () => inputPathRevision == _inputPathRevision,
          )
        : _snapshot.outputDirectory;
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
    final String outputDirectory = _snapshot.outputDirectory.isEmpty
        ? inferredOutput
        : _snapshot.outputDirectory;
    final String base = path.basename(normalizedPath);
    // Same as setInputPath: a newly picked/dropped book discards the profile
    // and any in-flight generation, so the edit markers go too.
    _styleFieldsEditedDuringGeneration.clear();
    // Pick/drop must release the same strong chapter-list reference as manual
    // entry; waiting for the next estimate retains the previous whole book.
    _estimateMemoizer.reset();
    _snapshot = _snapshot.copyWith(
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
        ..._snapshot.logs,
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
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, message],
      );
    }
  }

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
    _snapshot = _snapshot.copyWith(
      permissionNoticeId: _snapshot.permissionNoticeId + 1,
      logs: <String>[..._snapshot.logs, _s.storagePermissionPermanentlyDenied],
    );
    return true;
  }
}
