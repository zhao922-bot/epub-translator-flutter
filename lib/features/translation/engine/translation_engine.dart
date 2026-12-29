import 'dart:async';

import '../domain/models/inspected_chapter.dart';
import '../domain/models/inspection_result.dart';
import '../domain/models/translation_config.dart';
import '../domain/models/translation_job.dart';
import '../domain/models/translation_run_result.dart';
import '../domain/models/translation_style_profile.dart';
import '../domain/repositories/translation_repository.dart';
import '../domain/translation_pause.dart';
import 'translation_selection.dart';

enum TranslationOperation { inspect, style, translate }

/// An observer may go away and attach again without keeping a request, book
/// body or API credentials alive. The generation also scopes late controls.
final class TranslationTaskSnapshot {
  const TranslationTaskSnapshot._({
    required this.generation,
    required this.operation,
    required this.job,
    required this.active,
    required this.paused,
    required this.cancelRequested,
  });

  final int generation;
  final TranslationOperation operation;
  final TranslationJob? job;
  final bool active;
  final bool paused;
  final bool cancelRequested;
}

final class _Task {
  _Task(this.generation, this.operation, this.job)
    : pause = operation == TranslationOperation.translate
          ? TranslationPause()
          : null;

  final int generation;
  final TranslationOperation operation;
  final TranslationPause? pause;
  TranslationJob? job;
  bool finished = false;
  bool cancelRequested = false;
}

/// Owns a single repository's lifecycle, independent of widgets and providers.
/// Losing the last subscriber does not cancel a run. Only the owner closes it.
final class TranslationEngine {
  TranslationEngine(this._repository);

  final TranslationRepository _repository;
  final _updates = StreamController<TranslationTaskSnapshot>.broadcast();
  int _serial = 0;
  bool _closed = false;
  _Task? _task;
  TranslationTaskSnapshot? _current;

  TranslationTaskSnapshot? get current => _current;
  Duration? get elapsed => _task?.pause?.elapsed.elapsed;

  /// Each subscription first sees the most recent snapshot, then new events.
  /// A suspended view needs only the latest state when it becomes visible
  /// again. Unsubscribe while paused so a long book cannot queue every update.
  Stream<TranslationTaskSnapshot> watch() => Stream.multi((sink) {
    StreamSubscription<TranslationTaskSnapshot>? subscription;
    TranslationTaskSnapshot? delivered;
    void forward(TranslationTaskSnapshot snapshot) {
      if (identical(delivered, snapshot)) return;
      delivered = snapshot;
      sink.add(snapshot);
    }

    void attach() {
      final existing = _current;
      if (existing != null) forward(existing);
      subscription = _updates.stream.listen(forward, onDone: sink.close);
    }

    sink.onPause = () {
      unawaited(subscription?.cancel());
      subscription = null;
    };
    sink.onResume = attach;
    sink.onCancel = () => subscription?.cancel();
    attach();
  });

  void _publish(_Task task) {
    if (_closed || !identical(_task, task)) return;
    final event = TranslationTaskSnapshot._(
      generation: task.generation,
      operation: task.operation,
      job: task.job,
      active: !task.finished,
      paused: !task.finished && (task.pause?.paused ?? false),
      cancelRequested: task.cancelRequested,
    );
    _current = event;
    if (_updates.hasListener) _updates.add(event);
  }

  bool setPaused(bool value, {int? generation}) {
    final task = _task;
    final gate = task?.pause;
    if (_closed ||
        task == null ||
        gate == null ||
        task.finished ||
        task.cancelRequested ||
        gate.paused == value ||
        (generation != null && generation != task.generation)) {
      return false;
    }
    if (value) {
      gate.pause();
    } else {
      gate.resume();
    }
    _publish(task);
    return true;
  }

  Future<void> cancel({int? generation, String? jobId}) async {
    final task = _task;
    if (task == null ||
        task.finished ||
        task.cancelRequested ||
        (generation != null && generation != task.generation)) {
      return;
    }
    task.cancelRequested = true;
    task.pause?.cancel();
    _publish(task);
    await _repository.cancelJob(
      jobId ?? task.job?.id ?? task.generation.toString(),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await cancel();
    } finally {
      _task = null;
      _current = null;
      unawaited(_updates.close());
    }
  }

  Future<InspectionResult> inspect({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    TranslationJob? initialJob,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
  }) => _run<InspectionResult>(
    TranslationOperation.inspect,
    initialJob,
    onProgress,
    isCancelled,
    (progress, cancelled) => _repository.startJob(
      inputPath: inputPath,
      outputDirectory: outputDirectory,
      config: config,
      onProgress: progress,
      isCancelled: cancelled,
    ),
    (result) => result.job,
  );

  Future<TranslationStyleProfile> generateStyleProfile({
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationJob? initialJob,
    TranslationCancellationCheck? isCancelled,
  }) => _run<TranslationStyleProfile>(
    TranslationOperation.style,
    initialJob,
    null,
    isCancelled,
    (_, cancelled) => _repository.generateStyleProfile(
      config: config,
      chapters: chapters,
      isCancelled: cancelled,
    ),
    (_) => initialJob,
  );

  Future<TranslationRunResult> translate({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationJob? initialJob,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) {
    // A repository may use its own temporary ID. All observers, including
    // a new host after reattachment, must see the same resumable record.
    final selection = TranslationSelection(chapters);
    var id = initialJob?.id;
    var revision = initialJob?.recordRevision ?? 0;
    final startedAt =
        initialJob?.runStartedAt ?? DateTime.now().microsecondsSinceEpoch;
    TranslationJob record(TranslationJob job) => job.copyWith(
      id: id ??= job.id,
      runStartedAt: startedAt,
      recordRevision: ++revision,
      outputDirectory: outputDirectory,
      selectedChapterPaths: selection.paths,
      archiveDigest: selection.archiveDigest,
    );

    return _run<TranslationRunResult>(
      TranslationOperation.translate,
      initialJob,
      onProgress,
      isCancelled,
      (progress, cancelled) async {
        final result = await _repository.translateChapters(
          inputPath: inputPath,
          outputDirectory: outputDirectory,
          config: config,
          chapters: chapters,
          confirmedStyleProfile: confirmedStyleProfile,
          onProgress: (job, line) => progress(record(job), line),
          isCancelled: cancelled,
          onChapterSourcesReleased: onChapterSourcesReleased == null
              ? null
              : (chapter) {
                  if (!cancelled()) onChapterSourcesReleased(chapter);
                },
        );
        final terminal = record(result.job).withVerifiedProgress();
        return TranslationRunResult(
          job: terminal.copyWith(
            apiUsage: result.apiUsage.isNotEmpty
                ? result.apiUsage
                : terminal.apiUsage,
            qualityReportPath: terminal.isBudgetPaused
                ? null
                : result.qualityReportPath,
            outputPath: terminal.isBudgetPaused ? '' : terminal.outputPath,
            phase: terminal.phase == TranslationJobPhase.cacheRestoration
                ? TranslationJobPhase.cacheRestoration
                : TranslationJobPhase.translation,
          ),
          chapters: result.chapters,
          apiUsage: result.apiUsage,
          qualityReportPath: result.qualityReportPath,
        );
      },
      (result) => result.job,
    );
  }

  Future<T> _run<T>(
    TranslationOperation operation,
    TranslationJob? initialJob,
    TranslationProgressCallback? observer,
    TranslationCancellationCheck? externalCancelled,
    Future<T> Function(
      TranslationProgressCallback,
      TranslationCancellationCheck,
    )
    execute,
    TranslationJob? Function(T) terminal,
  ) async {
    if (_closed) throw StateError('Translation engine is closed.');
    if (_task?.finished == false) {
      throw StateError('A translation task is already active.');
    }
    final task = _task = _Task(++_serial, operation, initialJob);
    _publish(task);
    bool cancelled() =>
        _closed ||
        task.cancelRequested ||
        !identical(task, _task) ||
        (externalCancelled?.call() ?? false);
    void progress(TranslationJob job, String line) {
      if (task.finished || cancelled()) return;
      final next = job.withVerifiedProgress();
      task.job = next;
      // A finished job can be followed by a new inspection while the old
      // repository is still draining final checkpoint writes.
      if (next.status != TranslationJobStatus.queued &&
          next.status != TranslationJobStatus.running) {
        task.finished = true;
      }
      _publish(task);
      observer?.call(next, line);
    }

    final pause = task.pause;
    try {
      if (cancelled()) throw const TranslationCancelledException();
      final result = await (pause == null
          ? execute(progress, cancelled)
          : pause.run(() => execute(progress, cancelled)));
      task.job = terminal(result)?.withVerifiedProgress();
      return result;
    } catch (error) {
      // A concurrent cancel must not hide the original service/storage error.
      final stopped = error is TranslationCancelledException;
      if (operation != TranslationOperation.style) {
        task.job = task.job?.copyWith(
          recordRevision: task.job!.revisionAfterInterruption,
          status: stopped
              ? TranslationJobStatus.cancelled
              : TranslationJobStatus.failed,
        );
      }
      rethrow;
    } finally {
      pause?.elapsed.stop();
      task.finished = true;
      _publish(task);
    }
  }
}
