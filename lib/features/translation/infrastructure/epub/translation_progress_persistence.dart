import 'dart:math' show max;

import '../../domain/models/job_resume_state.dart';
import '../../domain/models/translation_job.dart';
import '../translation_cache_store.dart';
import 'translation_work_queue.dart';

/// Run-local, serialized checkpoints. Concurrent workers must not overwrite a
/// newer checkpoint with an older snapshot or reset another worker's counters.
class TranslationProgressPersistence {
  TranslationProgressPersistence({
    required this.cacheStore,
    required this.stateFor,
    required this.onCacheError,
    required this.onCheckpointError,
  });

  final TranslationCacheStore cacheStore;
  final JobResumeState Function(TranslationJob) stateFor;
  final void Function(Object, bool firstFailure) onCacheError;
  final void Function(Object, bool firstFailure) onCheckpointError;
  bool _cacheFailed = false;
  bool _checkpointFailed = false;
  int _completedSinceSave = 0;
  int _savedCompleted = 0;
  int _maxSavedCompletedBlocks = 0;
  int _maxSavedCompletedFiles = 0;
  DateTime _lastSave = DateTime.now();
  Future<void> _tail = Future<void>.value();

  void blockCompleted() => _completedSinceSave += 1;

  // Concurrent batches and fallback writes share the same disk budget.
  // A pause stops new requests but must never strand a paid response.
  static final _writes = TranslationConcurrencyLimit(8);

  static Future<void> writeBlock(
    TranslationCacheStore store,
    String key,
    String html,
  ) => _writes.run(() => store.putBlockTranslation(key, html));

  static Future<Object?> putError(
    TranslationCacheStore store,
    String key,
    String html,
  ) async {
    try {
      await writeBlock(store, key, html);
      return null;
    } catch (error) {
      return error;
    }
  }

  Future<bool> putBlock(String key, String html) async {
    final Object? error = await putError(cacheStore, key, html);
    if (error == null) return true;
    final bool first = !_cacheFailed;
    _cacheFailed = true;
    onCacheError(error, first);
    return false;
  }

  Future<void> save(TranslationJob job, {bool force = false}) {
    // Capture the count with the snapshot, not after awaiting a disk write.
    final int completedAtEnqueue = _completedSinceSave;
    final Future<void> operation = _tail.then((_) async {
      final DateTime now = DateTime.now();
      if (!force &&
          completedAtEnqueue - _savedCompleted < 20 &&
          now.difference(_lastSave) < const Duration(seconds: 10)) {
        return;
      }
      try {
        final int effectiveBlocks = max(
          job.completedBlocks,
          _maxSavedCompletedBlocks,
        );
        final int effectiveFiles = max(
          job.completedFiles,
          _maxSavedCompletedFiles,
        );
        final TranslationJob monotonicJob =
            (effectiveBlocks == job.completedBlocks &&
                effectiveFiles == job.completedFiles)
            ? job
            : job.copyWith(
                completedBlocks: effectiveBlocks,
                completedFiles: effectiveFiles,
                progress: job.totalBlocks > 0
                    ? effectiveBlocks / job.totalBlocks
                    : job.progress,
              );
        await cacheStore.saveJobState(stateFor(monotonicJob));
        _lastSave = now;
        _savedCompleted = completedAtEnqueue;
        _maxSavedCompletedBlocks = effectiveBlocks;
        _maxSavedCompletedFiles = effectiveFiles;
      } catch (error) {
        final bool first = !_checkpointFailed;
        _checkpointFailed = true;
        onCheckpointError(error, first);
      }
    });
    _tail = operation;
    return operation;
  }
}
