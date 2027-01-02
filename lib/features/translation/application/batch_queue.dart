part of 'translation_dashboard_controller.dart';

enum BatchStage {
  waiting,
  inspecting,
  style,
  translating,
  done,
  warnings,
  failed,
  stopped,
  bookBudget,
  queueBudget,
  skipped,
}

enum BatchFileStatus { ready, duplicate, unsupported, unavailable }

typedef BatchFile = ({String input, BatchFileStatus status});

enum BatchNotice {
  none,
  collision,
  settingsChanged,
  missingApi,
  pickFailed,
  invalidPath,
  finished,
  paused,
  cancelled,
  failed,
  bookBudget,
  queueBudget,
  style,
}

class BatchEntry {
  BatchEntry(this.input);
  final String input;
  BatchStage _stage = BatchStage.waiting;
  BatchStage get stage => _stage;
  bool get _pending =>
      stage != BatchStage.done &&
      stage != BatchStage.warnings &&
      stage != BatchStage.skipped;
  int? _inspection;
  String? _output;
  String? _jobId;
}

/// One in-memory queue per dashboard. No credentials or book contents are
/// copied into entries. Only the dashboard's current inspection can be reused.
class BatchQueue extends ChangeNotifier {
  BatchQueue._(this._dashboard) {
    draftReady = _loadDraft();
  }
  late final Future<void> draftReady;
  Future<void> _draftFlushed = Future.value();
  BatchDraft? _savedDraft;
  int _draftRevision = 0;
  bool _keepDraft = false, _draftError = false, _draftLoaded = false;
  final TranslationDashboardController _dashboard;
  TranslationDashboardState get _state => _dashboard._snapshot;
  final _entries = <BatchEntry>[];
  List<BatchEntry> get entries => List.unmodifiable(_entries);
  BatchBudget _budget = BatchBudget();
  int get spent => _budget.spent;
  int get limit => _budget.limit;
  BatchNotice _notice = BatchNotice.none;
  BatchNotice get notice => _notice;
  bool _running = false, _picking = false, _stop = false, _disposed = false;
  bool get running => _running;
  bool get picking => _picking;
  bool get canEdit => _editable;

  /// Check availability without parsing the books, replacing the open book,
  /// or starting any provider work. Keep failed entries in their original order.
  Future<List<BatchFile>> reviewFiles(Iterable<String> inputs) async {
    final keys = _entries.map((e) => _key(e.input)).toSet();
    final files = <BatchFile>[];
    for (final raw in inputs) {
      final input = raw.trim();
      BatchFileStatus status;
      if (input.isEmpty || input.contains('\u0000')) {
        status = BatchFileStatus.unavailable;
      } else if (path.extension(input).toLowerCase() != '.epub') {
        status = BatchFileStatus.unsupported;
      } else if (!keys.add(_key(input))) {
        status = BatchFileStatus.duplicate;
      } else {
        try {
          status = await File(input).exists()
              ? BatchFileStatus.ready
              : BatchFileStatus.unavailable;
        } catch (_) {
          status = BatchFileStatus.unavailable;
        }
      }
      files.add((input: input, status: status));
    }
    return files;
  }

  bool get _editable => !_disposed && !running && !picking;
  BatchEntry? _single;
  BatchEntry? get _next {
    final target = _single;
    if (target != null) return target._pending ? target : null;
    return _entries.where((e) => e._pending).firstOrNull;
  }

  TranslationJob? resultFor(BatchEntry entry) {
    final id = entry._jobId;
    if (id == null || !_entries.contains(entry)) return null;
    final job = _dashboard._findKnownJob(id);
    return job != null &&
            job.hasExportableEpub &&
            job.outputPath == entry._output &&
            job.inputPath == entry.input
        ? job
        : null;
  }

  Future<String?> openResult(BatchEntry entry) async {
    final job = resultFor(entry);
    if (job == null || !_editable || _state.isRunActive) {
      return _dashboard._s.logNoOutputForHistory;
    }
    return _dashboard.openJobOutput(job.id);
  }

  Future<void> retryOnly(BatchEntry entry) async {
    if (!_editable ||
        _single != null ||
        !_entries.contains(entry) ||
        !{
          BatchStage.failed,
          BatchStage.stopped,
          BatchStage.style,
          BatchStage.bookBudget,
          BatchStage.queueBudget,
        }.contains(entry.stage)) {
      return;
    }
    _single = entry;
    try {
      await run();
    } finally {
      _single = null;
      if (!_disposed &&
          !running &&
          _next != null &&
          _notice == BatchNotice.finished) {
        _publish();
      }
    }
  }

  String? get current => _next?.input;
  Completer<void>? _hold;
  bool get pauseRequested => _hold != null || (running && _state.isPaused);
  TranslationConfig? _config;
  String? _directory;
  bool get _changed =>
      !identical(_config, _state.config) ||
      _directory != _state.outputDirectory;
  bool get _owned => identical(BatchBudget.current, _budget);
  bool get _allowed => !_running || (_owned && !_stop && !_changed);
  bool get waitingForStyle =>
      !running &&
      _next?.stage == BatchStage.style &&
      _state.job?.status == TranslationJobStatus.inspected &&
      _canReuse(_next!);
  bool _canReuse(BatchEntry entry) {
    final status = _state.job?.status;
    final reusable =
        status == TranslationJobStatus.inspected ||
        status == TranslationJobStatus.budgetPaused ||
        status == TranslationJobStatus.failed ||
        status == TranslationJobStatus.cancelled;
    return entry._inspection == _dashboard._translationRunGeneration &&
        entry.input == _state.inputPath &&
        reusable &&
        _state.inspectedChapters.isNotEmpty;
  }

  void _publish([BatchNotice value = BatchNotice.none]) {
    if (_disposed) return;
    _notice = value;
    if (_keepDraft) _saveDraft();
    notifyListeners();
  }

  void _notifyDraft() {
    if (!_disposed) notifyListeners();
  }

  String _key(String value) {
    final normalized = path.normalize(path.absolute(value));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  void add(Iterable<String> paths) {
    if (!_editable) return;
    final keys = _entries.map((e) => _key(e.input)).toSet();
    var invalid = false;
    for (final raw in paths) {
      final input = raw.trim();
      if (path.extension(input).toLowerCase() != '.epub') {
        invalid = true;
        continue;
      }
      if (keys.add(_key(input))) _entries.add(BatchEntry(input));
    }
    _publish(invalid ? BatchNotice.invalidPath : BatchNotice.none);
  }

  Future<void> pick() async {
    if (!_editable || _dashboard._isPicking || _state.isRunActive) return;
    _picking = _dashboard._isPicking = true;
    _publish();
    List<String>? result;
    try {
      await _dashboard._protectImports();
      if (!_disposed) {
        result = await NativePlatformBridge.pickEpubFiles().timeout(
          const Duration(minutes: 5),
        );
      }
    } catch (_) {
      _notice = BatchNotice.pickFailed;
    } finally {
      _picking = _dashboard._isPicking = false;
      if (result != null && result.isNotEmpty) {
        add(result);
      } else {
        _publish(_notice);
      }
    }
  }

  void move(int index, int delta) {
    final target = index + delta;
    if (!_editable ||
        index < 0 ||
        index >= _entries.length ||
        target < 0 ||
        target >= _entries.length) {
      return;
    }
    _entries.insert(target, _entries.removeAt(index));
    _publish();
  }

  void remove(int index) {
    if (!_editable) return;
    _entries.removeAt(index);
    if (_entries.isEmpty) _budget = BatchBudget(limit: limit);
    _publish();
  }

  void clear() {
    if (!_editable) return;
    _entries.clear();
    _budget = BatchBudget(limit: limit);
    _publish();
  }

  void skip(int index) {
    if (!_editable || !_entries[index]._pending) return;
    _entries[index]._stage = BatchStage.skipped;
    _publish(_next == null ? BatchNotice.finished : BatchNotice.none);
  }

  void setLimit(int value) {
    if (!_editable || value < 0) return;
    _budget.setLimit(value);
    _publish();
  }

  Future<void> togglePause() async {
    if (!running || _stop) return;
    final isPaused = _hold != null || (_state.canPause && _state.isPaused);
    if (isPaused) {
      _release();
      if (_state.canPause && _state.isPaused) {
        await _dashboard.setTranslationPaused(false);
      }
    } else {
      // Always latch the queue hold so finishing the current book right before
      // hitting the translation pause gate still pauses before the next book.
      _hold ??= Completer<void>();
      if (_state.canPause && !_state.isPaused) {
        await _dashboard.setTranslationPaused(true);
      }
    }
    if (!_disposed && running) {
      _publish(pauseRequested ? BatchNotice.paused : BatchNotice.none);
      // Outside the translation gate (inspection or between books), the
      // queue itself must acknowledge the notification's new pause state.
      final job = _state.job;
      if (!_state.canPause && job != null) {
        _dashboard._updateTranslationForegroundService(job, force: true);
      }
    }
  }

  void _release() {
    _hold?.complete();
    _hold = null;
  }

  Future<void> stop() async {
    if (!running || _stop) return;
    _stop = true;
    _release();
    if (_state.isRunActive) await _dashboard.requestCancel();
  }

  @override
  void dispose() {
    _disposed = _stop = true;
    _release();
    super.dispose();
  }

  Future<bool> _continue(BatchEntry entry) async {
    while (!_stop && _hold != null) {
      await _hold!.future;
    }
    if (_stop || _changed) {
      if (entry._pending) entry._stage = BatchStage.stopped;
      _publish(_stop ? BatchNotice.cancelled : BatchNotice.settingsChanged);
      return false;
    }
    return true;
  }

  bool _collides() {
    final occupied = {
      for (final entry in _entries) _key(entry.input),
      for (final entry in _entries)
        if (entry._output != null) _key(entry._output!),
    };
    for (final entry in _entries.where(
      (e) => e._pending && (_single == null || _single == e),
    )) {
      final output = EpubChapterTranslator.outputFilePath(
        inputPath: entry.input,
        outputDirectory: _directory!,
        suffix: _config!.outputSuffix,
      );
      if (!occupied.add(_key(output))) return true;
    }
    return false;
  }

  Future<void> run() async {
    if (!_editable ||
        _next == null ||
        _state.isRunActive ||
        _dashboard._isPicking ||
        _dashboard._isRetrying ||
        _dashboard._styleProfileInFlight ||
        _state.isSaving ||
        _state.isSharing) {
      return;
    }
    _running = true;
    _stop = false;
    _publish();
    try {
      await _dashboard.settingsReady?.call();
      if (_stop) return;
      final config = _config = _state.config;
      if (!config.hasApiCredential ||
          config.apiBaseUrl.trim().isEmpty ||
          config.model.trim().isEmpty) {
        _publish(BatchNotice.missingApi);
        return;
      }
      if (_state.outputDirectory.trim().isEmpty) {
        final dir = await _dashboard._tryDefaultOutputDirectory(_next!.input);
        if (_stop) return;
        if (dir == null || dir.trim().isEmpty) {
          _publish(BatchNotice.invalidPath);
          return;
        }
        _dashboard.setOutputDirectory(dir);
      }
      _directory = _state.outputDirectory;
      if (_collides()) {
        _publish(BatchNotice.collision);
        return;
      }
      await _budget.run(_process);
    } catch (error) {
      if (!_disposed) {
        AppLogger.warn(
          'Batch stopped (${error.runtimeType}).',
          tag: 'dashboard',
        );
        _next?._stage = BatchStage.failed;
        _publish(BatchNotice.failed);
      }
    } finally {
      _config = null;
      _directory = null;
      _running = false;
      _release();
      try {
        _publish(_stop ? BatchNotice.cancelled : _notice);
      } finally {
        if (!_disposed && !_state.isRunActive) {
          _dashboard._stopTranslationForegroundService();
        }
      }
    }
  }

  bool _budgetBlocked(BatchEntry entry) {
    final batch = _budget.refused || _budget.exhausted;
    if (!batch && _state.job?.isBudgetPaused != true) return false;
    entry._stage = batch ? BatchStage.queueBudget : BatchStage.bookBudget;
    _publish(batch ? BatchNotice.queueBudget : BatchNotice.bookBudget);
    return true;
  }

  Future<void> _process() async {
    while (_next != null) {
      final entry = _next!;
      if (!await _continue(entry)) return;
      _budget.resetRefusal();
      if (_budget.exhausted) {
        _budgetBlocked(entry);
        return;
      }
      if (!_canReuse(entry)) {
        entry._stage = BatchStage.inspecting;
        _dashboard.setInputPath(entry.input);
        // Start from the user-initiated queue while the Activity is still
        // available. The same service protects inspection and later books.
        _dashboard._startTranslationForegroundService();
        _publish();
        await _dashboard.startInspection(generateStyle: false);
        if (_disposed) return;
        if (_stop || _changed) {
          if (entry._pending) entry._stage = BatchStage.stopped;
          _publish(_stop ? BatchNotice.cancelled : BatchNotice.settingsChanged);
          return;
        }
        if (_state.job?.status != TranslationJobStatus.inspected ||
            _state.inputPath != entry.input) {
          entry._stage = BatchStage.failed;
          _publish(BatchNotice.failed);
          return;
        }
        entry._inspection = _dashboard._translationRunGeneration;
        if (_needsStyle) {
          if (!await _continue(entry)) return;
          await _dashboard.generateStyleProfile();
          if (_disposed) return;
          if (_stop || _changed) {
            if (entry._pending) entry._stage = BatchStage.stopped;
            _publish(
              _stop ? BatchNotice.cancelled : BatchNotice.settingsChanged,
            );
            return;
          }
          if (_budgetBlocked(entry)) return;
        }
      }
      if (_needsStyle) {
        entry._stage = BatchStage.style;
        _publish(BatchNotice.style);
        return;
      }
      if (!await _continue(entry)) return;
      entry._stage = BatchStage.translating;
      _publish();
      final started = await _dashboard.startTranslation();
      if (_disposed) return;
      if (_state.inputPath == entry.input &&
          _state.inspectedChapters.isNotEmpty) {
        entry._inspection = _dashboard._translationRunGeneration;
      }
      final job = _state.job;
      if (started &&
          job != null &&
          job.inputPath == entry.input &&
          job.hasExportableEpub) {
        entry._stage = job.status == TranslationJobStatus.completedWithWarnings
            ? BatchStage.warnings
            : BatchStage.done;
        entry._output = job.outputPath;
        entry._jobId = job.id;
        _publish();
        final following = _next;
        if (following == null) break;
        if (!await _continue(following)) return;
        continue;
      }
      if (_stop || _changed) {
        if (entry._pending) entry._stage = BatchStage.stopped;
        _publish(_stop ? BatchNotice.cancelled : BatchNotice.settingsChanged);
        return;
      }
      if (_budgetBlocked(entry)) return;
      entry._stage = BatchStage.failed;
      _publish(BatchNotice.failed);
      return;
    }
    _publish(BatchNotice.finished);
  }

  bool get _needsStyle =>
      _state.requiresStyleProfileConfirmation &&
      _state.inspectedChapters.any(
        (c) => c.includeInTranslation && c.blocks.isNotEmpty,
      );
}
