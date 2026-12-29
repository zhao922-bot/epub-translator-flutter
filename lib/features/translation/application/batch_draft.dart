part of 'translation_dashboard_controller.dart';

typedef BatchRestoreReview = ({
  BatchDraft draft,
  List<BatchFile> files,
  bool modelChanged,
  bool outputChanged,
  bool outputAvailable,
  bool bookLimitChanged,
  bool apiReady,
  String output,
  String modelKey,
  int bookLimit,
});

extension BatchDraftActions on BatchQueue {
  bool get supportsDrafts => _dashboard.batchDraftStore != null;
  bool get keepingDraft => _keepDraft;
  bool get draftLoaded => _draftLoaded;
  bool get hasDraft => _savedDraft != null;
  bool get draftError => _draftError;
  Future<void> get draftFlushed => _draftFlushed;

  /// Android may prune old imports when a picker opens. Keep the files of
  /// an unreviewed draft even if the user is working on another queue.
  Future<Set<String>> referencedInputs() async {
    await draftReady;
    return {for (final entry in _entries) entry.input, ...?_savedDraft?.inputs};
  }

  Future<void> _loadDraft() async {
    final store = _dashboard.batchDraftStore;
    if (store == null) return;
    try {
      _savedDraft = await store.load();
    } catch (_) {
      _draftError = true;
    } finally {
      _draftLoaded = true;
      _notifyDraft();
    }
  }

  Future<void> keepDraft(bool enabled) async {
    await draftReady;
    if (!_editable ||
        !supportsDrafts ||
        (enabled && (_next == null || hasDraft))) {
      return;
    }
    _keepDraft = enabled;
    _savedDraft = null;
    _saveDraft();
    _notifyDraft();
    await _draftFlushed;
  }

  void _saveDraft() {
    final store = _dashboard.batchDraftStore;
    if (store == null) return;
    final pending = [
      for (final entry in _entries)
        if (entry._pending) entry.input,
    ];
    if (pending.isEmpty) _keepDraft = false;
    final config = _config ?? _state.config;
    final snapshot = _keepDraft
        ? BatchDraft(
            inputs: pending,
            output: _directory ?? _state.outputDirectory,
            modelKey: config.pricingKey,
            limit: limit,
            spent: spent,
            bookLimit: config.maxBookTokens,
          )
        : null;
    final revision = ++_draftRevision;
    _draftFlushed = _draftFlushed.then((_) async {
      if (revision != _draftRevision) return;
      try {
        await store.save(snapshot);
        _draftError = false;
      } catch (_) {
        _draftError = true;
      }
      _notifyDraft();
    });
  }

  /// Merely loading the saved paths neither edits the live queue nor inspects
  /// a book. Only a deliberate restore can add waiting entries to an empty queue.
  Future<BatchRestoreReview?> reviewDraft() async {
    await draftReady;
    await _dashboard.settingsReady?.call();
    final draft = _savedDraft;
    if (draft == null ||
        !_editable ||
        _entries.isNotEmpty ||
        _state.isRunActive) {
      return null;
    }
    final config = _state.config;
    final output = _state.outputDirectory.trim();
    final files = await reviewFiles(draft.inputs);
    bool available = false;
    try {
      available = output.isEmpty || await Directory(output).exists();
    } catch (_) {
      available = false;
    }
    if (!_editable || _entries.isNotEmpty || _savedDraft != draft) return null;
    return (
      draft: draft,
      files: List<BatchFile>.unmodifiable(files),
      output: output,
      modelKey: config.pricingKey,
      bookLimit: config.maxBookTokens,
      modelChanged: draft.modelKey != config.pricingKey,
      outputChanged: draft.output.trim() != output,
      outputAvailable: available,
      bookLimitChanged: draft.bookLimit != config.maxBookTokens,
      apiReady: [
        config.apiKey,
        config.model,
        config.apiBaseUrl,
      ].every((s) => s.trim().isNotEmpty),
    );
  }

  bool restoreDraft(BatchRestoreReview review) {
    if (!_editable ||
        _entries.isNotEmpty ||
        _state.isRunActive ||
        _savedDraft != review.draft ||
        _state.config.pricingKey != review.modelKey ||
        _state.outputDirectory.trim() != review.output ||
        _state.config.maxBookTokens != review.bookLimit) {
      return false;
    }
    final ready = review.files.where(
      (file) => file.status == BatchFileStatus.ready,
    );
    if (ready.isEmpty) return false;
    _budget = BatchBudget(limit: review.draft.limit)
      ..record(review.draft.spent);
    _savedDraft = null;
    _keepDraft = true;
    add(ready.map((f) => f.input));
    return true;
  }
}
