import 'dart:async';
import 'dart:io';

import 'package:epub_translator_flutter/features/translation/domain/batch_budget.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspection_result.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_run_result.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_style_profile.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/session_path_store.dart';

class BlockingRepository implements TranslationRepository {
  final Completer<InspectionResult> inspectionCompleter =
      Completer<InspectionResult>();

  int startCount = 0;
  int cancelCount = 0;
  String? cancelledJobId;

  @override
  Future<void> cancelJob(String jobId) async {
    cancelCount += 1;
    cancelledJobId = jobId;
  }

  @override
  Future<InspectionResult> startJob({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
  }) {
    startCount += 1;
    onProgress?.call(
      TranslationJob(
        id: 'running-job',
        inputPath: inputPath,
        outputPath: outputDirectory,
        status: TranslationJobStatus.running,
        progress: 0.2,
        currentChapter: 'Scanning',
      ),
      'Scanning EPUB...',
    );
    return inspectionCompleter.future;
  }

  @override
  Future<String> testConnection({required TranslationConfig config}) async {
    return 'OK';
  }

  @override
  Future<TranslationStyleProfile> generateStyleProfile({
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationCancellationCheck? isCancelled,
  }) async {
    return TranslationStyleProfile.empty;
  }

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) {
    throw UnimplementedError();
  }
}

/// A repository whose style-profile generation blocks on a completer, so a
/// test can observe the `isGeneratingStyleProfile` window and cancel inside
/// it.
class BlockingStyleProfileRepository extends BlockingRepository {
  final Completer<TranslationStyleProfile> profileCompleter =
      Completer<TranslationStyleProfile>();

  @override
  Future<TranslationStyleProfile> generateStyleProfile({
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationCancellationCheck? isCancelled,
  }) {
    return profileCompleter.future;
  }
}

class DelayedCancelRepository extends BlockingRepository {
  final Completer<void> releaseCancellation = Completer<void>();
  final Completer<void> releaseSecondCancellation = Completer<void>();
  final Completer<InspectionResult> secondInspectionCompleter =
      Completer<InspectionResult>();

  @override
  Future<InspectionResult> startJob({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
  }) {
    if (startCount == 0) {
      return super.startJob(
        inputPath: inputPath,
        outputDirectory: outputDirectory,
        config: config,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }
    startCount += 1;
    onProgress?.call(
      TranslationJob(
        id: 'running-job',
        inputPath: inputPath,
        outputPath: outputDirectory,
        status: TranslationJobStatus.running,
        progress: 0.7,
        currentChapter: 'Scanning again',
      ),
      'Scanning EPUB again...',
    );
    return secondInspectionCompleter.future;
  }

  @override
  Future<void> cancelJob(String jobId) async {
    await super.cancelJob(jobId);
    await (cancelCount == 1
        ? releaseCancellation.future
        : releaseSecondCancellation.future);
  }
}

class SuccessfulInspectionRepository implements TranslationRepository {
  SuccessfulInspectionRepository({this.blockCount = 1});
  final translatedInputs = <String>[];
  int attemptCost = 0;

  final int blockCount;
  int startCount = 0;
  String? lastInputPath;
  String? lastOutputDirectory;
  int styleGenerateCount = 0;
  TranslationStyleProfile? lastConfirmedStyleProfile;
  TranslationStyleProfile generatedStyleProfile = TranslationStyleProfile.empty;

  @override
  Future<void> cancelJob(String jobId) async {}

  @override
  Future<InspectionResult> startJob({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
  }) async {
    startCount += 1;
    lastInputPath = inputPath;
    lastOutputDirectory = outputDirectory;
    final List<InspectedChapter> chapters = <InspectedChapter>[
      InspectedChapter(
        path: 'chapter.xhtml',
        title: 'Chapter',
        body: '',
        originalHtml: '',
        blocks: List<ExtractedBlock>.generate(
          blockCount,
          (int index) => ExtractedBlock(
            id: 'block-$index',
            tagName: 'p',
            sourceHtml: 'short text $index',
            sourceText: 'short text $index',
          ),
        ),
        category: ChapterCategory.content,
        recommendedForTranslation: true,
        includeInTranslation: true,
      ),
    ];
    final TranslationJob job = TranslationJob(
      id: 'job-1',
      inputPath: inputPath,
      outputPath: outputDirectory,
      status: TranslationJobStatus.inspected,
      progress: 1,
      completedFiles: 1,
      totalFiles: 1,
      completedBlocks: blockCount,
      totalBlocks: blockCount,
    );
    onProgress?.call(job, 'Inspection complete.');
    return InspectionResult(job: job, chapters: chapters);
  }

  @override
  Future<String> testConnection({required TranslationConfig config}) async {
    return 'OK';
  }

  @override
  Future<TranslationStyleProfile> generateStyleProfile({
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationCancellationCheck? isCancelled,
  }) async {
    styleGenerateCount += 1;
    return generatedStyleProfile;
  }

  int translateCount = 0;
  bool pauseNextTranslation = false;
  TranslationConfig? lastTranslationConfig;

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    if (pauseNextTranslation) {
      pauseNextTranslation = false;
      final job = TranslationJob(
        id: 'budget-paused-job',
        inputPath: inputPath,
        outputPath: '',
        status: TranslationJobStatus.budgetPaused,
        phase: TranslationJobPhase.translation,
        progress: 0.5,
        completedFiles: 0,
        totalFiles: 1,
        completedBlocks: 0,
        totalBlocks: blockCount,
        apiUsage: const {'chargedTokensEstimate': 50},
      );
      onProgress?.call(job, 'Budget limit reached.');
      return TranslationRunResult(job: job, chapters: chapters);
    }
    translatedInputs.add(inputPath);
    BatchBudget.current?.record(attemptCost);
    translateCount += 1;
    lastTranslationConfig = config;
    lastConfirmedStyleProfile = confirmedStyleProfile;
    final String outputPath =
        '$outputDirectory\\${inputPath.split(RegExp(r'[\\/]')).last.replaceAll('.epub', '')}_translated.epub';
    final TranslationJob job = TranslationJob(
      id: 'translated-job',
      inputPath: inputPath,
      outputPath: outputPath,
      status: TranslationJobStatus.completed,
      phase: TranslationJobPhase.translation,
      progress: 1,
      completedFiles: 1,
      totalFiles: 1,
      completedBlocks: blockCount,
      totalBlocks: blockCount,
    );
    onProgress?.call(job, 'Translation complete.');
    return TranslationRunResult(job: job, chapters: chapters);
  }
}

class BlockingTranslationRepository extends SuccessfulInspectionRepository {
  BlockingTranslationRepository({required super.blockCount});

  final Completer<void> translationStarted = Completer<void>();
  final Completer<void> releaseTranslation = Completer<void>();

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    if (!translationStarted.isCompleted) {
      translationStarted.complete();
    }
    await releaseTranslation.future;
    return super.translateChapters(
      inputPath: inputPath,
      outputDirectory: outputDirectory,
      config: config,
      chapters: chapters,
      confirmedStyleProfile: confirmedStyleProfile,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }
}

/// A repository whose translation run throws a genuine failure (not a
/// cancellation signal) once released, so tests can race it against a
/// concurrent cancel request.
class ErrorTranslationRepository extends SuccessfulInspectionRepository {
  ErrorTranslationRepository({super.blockCount = 1});

  final Completer<void> translationStarted = Completer<void>();
  final Completer<Object> releaseTranslation = Completer<Object>();

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    if (!translationStarted.isCompleted) {
      translationStarted.complete();
    }
    throw await releaseTranslation.future;
  }
}

class WarningTranslationRepository extends SuccessfulInspectionRepository {
  WarningTranslationRepository() : super(blockCount: 2);

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    translateCount += 1;
    final TranslationJob job = TranslationJob(
      id: 'warning-result',
      inputPath: inputPath,
      outputPath: '$outputDirectory\\book_translated.epub',
      status: TranslationJobStatus.completedWithWarnings,
      phase: TranslationJobPhase.translation,
      progress: 1,
      completedFiles: 1,
      totalFiles: 1,
      completedBlocks: 2,
      totalBlocks: 2,
      degradedBlockCount: 1,
    );
    onProgress?.call(job, 'Translation completed with warnings.');
    return TranslationRunResult(job: job, chapters: chapters);
  }
}

class ZeroBlockStyleRepository extends SuccessfulInspectionRepository {
  ZeroBlockStyleRepository() : super(blockCount: 0);

  @override
  Future<TranslationStyleProfile> generateStyleProfile({
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationCancellationCheck? isCancelled,
  }) async {
    styleGenerateCount += 1;
    return const TranslationStyleProfile(
      primaryGenre: 'illustrated reference',
      confidence: TranslationStyleConfidence.high,
    );
  }
}

class AllDegradedTranslationRepository extends SuccessfulInspectionRepository {
  AllDegradedTranslationRepository() : super(blockCount: 2);

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    translateCount += 1;
    const String error =
        'Every selected text block fell back after translation failures.';
    final TranslationJob job = TranslationJob(
      id: 'all-degraded-result',
      inputPath: inputPath,
      outputPath: '$outputDirectory\\book_translated.epub',
      status: TranslationJobStatus.failed,
      phase: TranslationJobPhase.translation,
      progress: 1,
      currentChapter: 'Translation failed',
      completedFiles: 1,
      totalFiles: 1,
      completedBlocks: 2,
      totalBlocks: 2,
      degradedBlockCount: 2,
      errorMessage: error,
    );
    onProgress?.call(job, error);
    return TranslationRunResult(job: job, chapters: chapters);
  }
}

class CacheProgressRepository extends SuccessfulInspectionRepository {
  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    onProgress?.call(
      TranslationJob(
        id: 'cache-progress',
        inputPath: inputPath,
        outputPath: outputDirectory,
        status: TranslationJobStatus.running,
        phase: TranslationJobPhase.cacheRestoration,
        progress: 1,
        completedBlocks: 1,
        totalBlocks: 1,
        cachedBlocks: 1,
        resumedBlocks: 1,
        resumeCheckpointBlocks: 1,
        cacheScanScannedBlocks: 1,
        cacheScanTotalBlocks: 1,
      ),
      'Cache scan 1/1: verified 1 reusable block.',
    );
    return super.translateChapters(
      inputPath: inputPath,
      outputDirectory: outputDirectory,
      config: config,
      chapters: chapters,
      confirmedStyleProfile: confirmedStyleProfile,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }
}

class FailThenBlockTranslationRepository
    extends SuccessfulInspectionRepository {
  FailThenBlockTranslationRepository() : super(blockCount: 10);

  final Completer<void> secondTranslationStarted = Completer<void>();
  final Completer<void> releaseSecondTranslation = Completer<void>();
  int attempts = 0;

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    attempts += 1;
    if (attempts == 1) {
      onProgress?.call(
        TranslationJob(
          id: 'failed-progress',
          inputPath: inputPath,
          outputPath: outputDirectory,
          status: TranslationJobStatus.running,
          phase: TranslationJobPhase.translation,
          progress: 0.2,
          completedBlocks: 2,
          totalBlocks: 10,
        ),
        'Translated 2/10 blocks.',
      );
      throw StateError('temporary failure');
    }
    secondTranslationStarted.complete();
    await releaseSecondTranslation.future;
    return super.translateChapters(
      inputPath: inputPath,
      outputDirectory: outputDirectory,
      config: config,
      chapters: chapters,
      confirmedStyleProfile: confirmedStyleProfile,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }
}

class RestorationCancellationRepository extends SuccessfulInspectionRepository {
  RestorationCancellationRepository() : super(blockCount: 10);
  TranslationProgressCallback? publish;

  final Completer<void> restorationStarted = Completer<void>();
  final Completer<void> releaseTranslation = Completer<void>();

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    publish = onProgress;
    onProgress?.call(
      TranslationJob(
        id: 'restoring-cancel',
        inputPath: inputPath,
        outputPath: outputDirectory,
        status: TranslationJobStatus.running,
        phase: TranslationJobPhase.cacheRestoration,
        progress: 0.6,
        completedBlocks: 6,
        totalBlocks: 10,
        cachedBlocks: 2,
        resumedBlocks: 2,
        resumeCheckpointBlocks: 6,
        cacheScanScannedBlocks: 2,
        cacheScanTotalBlocks: 10,
      ),
      'Cache scan 2/10: verified 2 reusable blocks.',
    );
    restorationStarted.complete();
    await releaseTranslation.future;
    throw const TranslationCancelledException();
  }
}

/// Emits one cache-restoration progress report that carries a stale
/// checkpoint (progress 0.9 / 9 blocks) while only 3 blocks are actually
/// verified, then blocks so the test can inspect the controller state.
class StaleCheckpointProgressRepository extends SuccessfulInspectionRepository {
  final Completer<void> progressEmitted = Completer<void>();
  final Completer<void> releaseTranslation = Completer<void>();

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    onProgress?.call(
      TranslationJob(
        id: 'stale-checkpoint',
        inputPath: inputPath,
        outputPath: outputDirectory,
        status: TranslationJobStatus.running,
        phase: TranslationJobPhase.cacheRestoration,
        progress: 0.9,
        completedBlocks: 9,
        totalBlocks: 10,
        cachedBlocks: 3,
        resumedBlocks: 3,
        resumeCheckpointBlocks: 9,
        cacheScanScannedBlocks: 4,
        cacheScanTotalBlocks: 10,
      ),
      'Cache scan 4/10: verified 3 reusable blocks.',
    );
    progressEmitted.complete();
    await releaseTranslation.future;
    return super.translateChapters(
      inputPath: inputPath,
      outputDirectory: outputDirectory,
      config: config,
      chapters: chapters,
      confirmedStyleProfile: confirmedStyleProfile,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }
}

class ControlledSessionPathStore extends SessionPathStore {
  final Completer<({String inputPath, String outputDirectory})> loadCompleter =
      Completer<({String inputPath, String outputDirectory})>();

  @override
  Future<SessionPathResult> load() async {
    final paths = await loadCompleter.future;
    return SessionPathResult(
      inputPath: paths.inputPath,
      outputDirectory: paths.outputDirectory,
    );
  }

  @override
  Future<void> save({
    required String inputPath,
    required String outputDirectory,
  }) async {}
}

class RecordingSessionPathStore extends SessionPathStore {
  final List<({String inputPath, String outputDirectory})> saves = [];

  @override
  Future<SessionPathResult> load() async => const SessionPathResult();

  @override
  Future<void> save({
    required String inputPath,
    required String outputDirectory,
  }) async {
    saves.add((inputPath: inputPath, outputDirectory: outputDirectory));
  }
}

class DelayedSessionPathStore extends SessionPathStore {
  DelayedSessionPathStore({this.failFirstWrite = false});

  final bool failFirstWrite;
  final Completer<void> releaseFirstWrite = Completer<void>();
  final Completer<void> firstWriteFinished = Completer<void>();
  final Completer<void> secondWriteFinished = Completer<void>();
  int writeCount = 0;
  String savedInputPath = '';

  @override
  Future<SessionPathResult> load() async => const SessionPathResult();

  @override
  Future<void> save({
    required String inputPath,
    required String outputDirectory,
  }) async {
    final int writeNumber = ++writeCount;
    if (writeNumber == 1) {
      await releaseFirstWrite.future;
      if (failFirstWrite) {
        firstWriteFinished.complete();
        throw StateError('First write failed');
      }
    }
    savedInputPath = inputPath;
    if (writeNumber == 1) {
      firstWriteFinished.complete();
    } else if (writeNumber == 2) {
      secondWriteFinished.complete();
    }
  }
}

class ControlledHistoryStore extends JobHistoryStore {
  final Completer<List<TranslationJob>> loadCompleter =
      Completer<List<TranslationJob>>();
  List<TranslationJob> saved = const <TranslationJob>[];

  @override
  Future<({List<TranslationJob> jobs, int clearedAt})> loadWithTombstone() =>
      loadCompleter.future.then(
        (List<TranslationJob> jobs) => (jobs: jobs, clearedAt: 0),
      );

  @override
  Future<void> save(
    List<TranslationJob> jobs, {
    int clearedAtEpochMs = 0,
  }) async {
    saved = jobs;
  }

  @override
  Future<({bool written, int fileClearedAt})> saveMerged({
    required List<TranslationJob> Function(List<TranslationJob>, int) merge,
    required int clearedAtEpochMs,
  }) async {
    saved = merge(const <TranslationJob>[], 0);
    return (written: true, fileClearedAt: 0);
  }
}

class FailingTranslationRepository extends SuccessfulInspectionRepository {
  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    translateCount += 1;
    throw StateError(
      'Request failed with Authorization: Bearer sk-live-secret1234567890 api_key=sk-query-secret',
    );
  }
}

class ProgressThenErrorRepository extends SuccessfulInspectionRepository {
  ProgressThenErrorRepository() : super(blockCount: 10);
  final started = Completer<void>();
  final release = Completer<Object>();
  late void Function(int) progress;

  @override
  Future<TranslationRunResult> translateChapters({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    TranslationStyleProfile? confirmedStyleProfile,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    void Function(String chapterPath)? onChapterSourcesReleased,
  }) async {
    progress = (completed) => onProgress?.call(
      TranslationJob(
        id: 'repository-run',
        inputPath: inputPath,
        outputPath: '$outputDirectory/not-created.epub',
        status: TranslationJobStatus.running,
        phase: TranslationJobPhase.translation,
        progress: completed / 10,
        completedBlocks: completed,
        totalBlocks: 10,
      ),
      'Progress',
    );
    progress(2);
    started.complete();
    throw await release.future;
  }
}

class FailingHistoryStore extends JobHistoryStore {
  FailingHistoryStore({this.initial = const <TranslationJob>[]});

  final List<TranslationJob> initial;

  @override
  Future<({List<TranslationJob> jobs, int clearedAt})>
  loadWithTombstone() async => (jobs: initial, clearedAt: 0);

  @override
  Future<void> save(
    List<TranslationJob> jobs, {
    int clearedAtEpochMs = 0,
  }) async {
    throw const FileSystemException('disk full');
  }

  @override
  Future<({bool written, int fileClearedAt})> saveMerged({
    required List<TranslationJob> Function(List<TranslationJob>, int) merge,
    required int clearedAtEpochMs,
  }) async {
    throw const FileSystemException('disk full');
  }
}

class FailingInspectionRepository extends SuccessfulInspectionRepository {
  @override
  Future<InspectionResult> startJob({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
  }) async {
    final running = TranslationJob(
      id: 'failing-inspection',
      inputPath: inputPath,
      outputPath: outputDirectory,
      status: TranslationJobStatus.running,
      phase: TranslationJobPhase.inspection,
      progress: 0.25,
    );
    onProgress?.call(running, 'inspection started');
    onProgress?.call(
      running.copyWith(progress: 0.5),
      'inspection read chapter',
    );
    throw const FormatException('cannot decode chapter');
  }
}

class MemoryJobHistoryStore extends JobHistoryStore {
  MemoryJobHistoryStore({this.initial = const <TranslationJob>[]});

  final List<TranslationJob> initial;
  List<TranslationJob> saved = const <TranslationJob>[];

  @override
  Future<({List<TranslationJob> jobs, int clearedAt})>
  loadWithTombstone() async => (jobs: initial, clearedAt: 0);

  @override
  Future<void> save(
    List<TranslationJob> jobs, {
    int clearedAtEpochMs = 0,
  }) async {
    saved = jobs;
  }

  @override
  Future<({bool written, int fileClearedAt})> saveMerged({
    required List<TranslationJob> Function(List<TranslationJob>, int) merge,
    required int clearedAtEpochMs,
  }) async {
    saved = merge(initial, 0);
    return (written: true, fileClearedAt: 0);
  }
}
