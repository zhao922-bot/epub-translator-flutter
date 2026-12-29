import 'dart:async';

import 'package:epub_translator_flutter/translation_engine.dart';
import 'package:epub_translator_flutter/features/translation/domain/translation_pause.dart';
import 'package:flutter_test/flutter_test.dart';

const _book = InspectedChapter(
  path: 'a.xhtml',
  title: 'A',
  body: '',
  originalHtml: '',
  category: ChapterCategory.content,
  recommendedForTranslation: true,
  includeInTranslation: true,
  sourceIdentity: EpubSourceIdentity(inputPath: 'a.epub', sha256: 'digest'),
  blocks: [
    ExtractedBlock(
      id: 'p-1',
      tagName: 'p',
      sourceHtml: '<p>A</p>',
      sourceText: 'A',
    ),
    ExtractedBlock(
      id: 'p-2',
      tagName: 'p',
      sourceHtml: '<p>B</p>',
      sourceText: 'B',
    ),
  ],
);
const _running = TranslationJob(
  id: 'book',
  inputPath: 'a.epub',
  outputPath: 'out',
  status: TranslationJobStatus.running,
  phase: TranslationJobPhase.cacheRestoration,
  progress: 1,
  totalBlocks: 2,
  completedBlocks: 2,
  cachedBlocks: 1,
  selectedChapterPaths: ['a.xhtml'],
  archiveDigest: 'digest',
);

class _Pending {
  _Pending(this.progress, this.cancelled, this.gate);
  final TranslationProgressCallback progress;
  final TranslationCancellationCheck cancelled;
  final TranslationPause gate;
  final done = Completer<TranslationRunResult>();

  void finish() {
    final job = _running.copyWith(
      status: TranslationJobStatus.completed,
      phase: TranslationJobPhase.translation,
      outputPath: 'out/a.epub',
    );
    progress(job, '');
    done.complete(TranslationRunResult(job: job, chapters: const [_book]));
  }
}

class _Fake implements TranslationRepository {
  final calls = <_Pending>[];
  final stops = <String>[];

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
    final pending = _Pending(
      onProgress!,
      isCancelled!,
      TranslationPause.current!,
    );
    calls.add(pending);
    pending.progress(_running, 'working');
    return pending.done.future;
  }

  @override
  Future<void> cancelJob(String id) async {
    stops.add(id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Fake repo;
  late TranslationEngine engine;
  setUp(() {
    repo = _Fake();
    engine = TranslationEngine(repo);
    addTearDown(engine.close);
  });
  Future<TranslationRunResult> start() => engine.translate(
    inputPath: 'a.epub',
    outputDirectory: 'out',
    chapters: const [_book],
    config: TranslationConfig.defaults(),
  );

  test(
    'a restarted host receives the original run identity and verified count',
    () async {
      final initial = _running.copyWith(
        id: 'user-run',
        status: TranslationJobStatus.queued,
        runStartedAt: 100,
        recordRevision: 3,
      );
      final future = engine.translate(
        inputPath: 'a.epub',
        outputDirectory: 'out',
        chapters: const [_book],
        config: TranslationConfig.defaults(),
        initialJob: initial,
      );
      final active = (await engine.watch().first).job!;
      expect(active.id, 'user-run');
      expect(active.runStartedAt, 100);
      expect(active.recordRevision, greaterThan(3));
      expect(active.verifiedBlocks, 1);
      repo.calls.first.finish();
      final result = (await future).job;
      expect(result.id, active.id);
      expect(result.recordRevision, greaterThan(active.recordRevision));
      expect(engine.current!.job!.recordRevision, result.recordRevision);
      expect(result.selectedChapterPaths, ['a.xhtml']);
      expect(result.archiveDigest, 'digest');
      expect(result.outputDirectory, 'out');
    },
  );

  test('cancelling must not hide an independent translation error', () async {
    final task = start();
    await engine.cancel();
    final failed = expectLater(task, throwsFormatException);
    repo.calls.single.done.completeError(const FormatException('bad data'));
    await failed;
    expect(engine.current!.job!.status, TranslationJobStatus.failed);
  });

  test('recovering a saved scan reports only the verified fraction', () {
    final resumed = TranslationHistory.restoreInterruptedJob(
      _running,
      language: UiLanguage.chinese,
    );
    expect(resumed.status, TranslationJobStatus.cancelled);
    expect(resumed.progress, 0.5);
    expect(resumed.verifiedBlocks, 1);
    expect(resumed.currentChapter, contains('翻译'));
    expect(_running.status, TranslationJobStatus.running);
    expect(
      TranslationHistory.mergeHistorySnapshots(
        [resumed],
        [_running.copyWith(status: TranslationJobStatus.completed)],
      ).single.status,
      TranslationJobStatus.completed,
    );
  });

  test(
    'a saved selection must match the inspected chapters in reading order',
    () {
      final selection = TranslationSelection([
        _book,
        _book.copyWith(path: 'hidden.xhtml', includeInTranslation: false),
        _book.copyWith(path: 'b.xhtml'),
      ]);
      expect(selection.matchesSavedPaths(['a.xhtml', 'b.xhtml']), isTrue);
      for (final changed in [
        <String>[],
        ['a.xhtml'],
        ['a.xhtml', 'a.xhtml'],
        ['b.xhtml', 'a.xhtml'],
        ['a.xhtml', 'hidden.xhtml'],
      ]) {
        expect(selection.matchesSavedPaths(changed), isFalse);
      }
    },
  );

  test(
    'detaching and reattaching replays the same paused task, no new work',
    () async {
      final events = <TranslationTaskSnapshot>[];
      final listener = engine.watch().listen(events.add);
      final task = start();
      final generation = engine.current!.generation;
      await Future<void>.delayed(Duration.zero);
      expect(events.last.job?.progress, 0.5, reason: 'only one verified block');
      await listener.cancel();
      expect(engine.setPaused(true), isTrue);
      expect(repo.calls.single.gate.paused, isTrue);
      final state = await engine.watch().first;
      expect(state.generation, generation);
      expect(state.paused, isTrue);
      expect(state.active, isTrue);
      expect(repo.stops, isEmpty);
      await expectLater(start(), throwsStateError);
      expect(repo.calls, hasLength(1));
      expect(engine.setPaused(false), isTrue);
      await repo.calls.single.gate.wait();
      repo.calls.single.finish();
      await task;
      expect(engine.current!.active, isFalse);
      expect(engine.current!.job!.hasExportableEpub, isTrue);
      expect(TranslationPause.current, isNull);
    },
  );

  test('a suspended observer resumes with one current snapshot', () async {
    final events = <TranslationTaskSnapshot>[];
    final listener = engine.watch().listen(events.add);
    addTearDown(listener.cancel);
    final task = start();
    await Future<void>.delayed(Duration.zero);
    listener.pause();
    final delivered = events.length;
    for (var i = 0; i < 1000; i++) {
      repo.calls.single.progress(_running.copyWith(currentBlock: 'p$i'), '');
    }
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(delivered));
    expect(engine.current!.paused, isFalse);
    listener.resume();
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(delivered + 1));
    expect(events.last.job!.currentBlock, 'p999');
    repo.calls.single.finish();
    await task;
  });

  test(
    'cancelling a paused task wakes it once and stale controls cannot target the next run',
    () async {
      final first = start();
      final previous = engine.current!.generation;
      final old = repo.calls.single;
      engine.setPaused(true);
      final wait = expectLater(
        old.gate.wait(),
        throwsA(isA<TranslationCancelledException>()),
      );
      await Future.wait([engine.cancel(), engine.cancel()]);
      await wait;
      expect(repo.stops, ['book']);
      expect(old.cancelled(), isTrue);
      final failed = expectLater(
        first,
        throwsA(isA<TranslationCancelledException>()),
      );
      old.done.completeError(const TranslationCancelledException());
      await failed;
      expect(engine.current!.job?.status, TranslationJobStatus.cancelled);
      final second = start();
      old.progress(_running.copyWith(cachedBlocks: 0), 'late');
      expect(engine.setPaused(true, generation: previous), isFalse);
      await engine.cancel(generation: previous);
      expect(repo.stops, hasLength(1));
      expect(engine.current!.job?.cachedBlocks, 1);
      expect(repo.calls.last.cancelled(), isFalse);
      repo.calls.last.finish();
      await second;
    },
  );

  test(
    'an older terminal callback may drain after a replacement has started',
    () async {
      final first = start();
      final old = repo.calls.first;
      old.progress(
        _running.copyWith(status: TranslationJobStatus.completed),
        'done',
      );
      final next = start();
      final generation = engine.current!.generation;
      old.finish();
      await first;
      expect(engine.current!.generation, generation);
      expect(engine.current!.active, isTrue);
      repo.calls.last.finish();
      await next;
    },
  );

  test(
    'closing the owner cancels the active task and rejects new launches',
    () async {
      final task = start();
      final old = repo.calls.first;
      await engine.close();
      expect(repo.stops, ['book']);
      expect(old.cancelled(), isTrue);
      final stopped = expectLater(
        task,
        throwsA(isA<TranslationCancelledException>()),
      );
      old.done.completeError(const TranslationCancelledException());
      await stopped;
      await expectLater(start(), throwsStateError);
    },
  );

  test(
    'queued recovery keeps only confirmed counts and matching cumulative usage',
    () {
      final plan = TranslationSelection(const [_book]);
      final prior = _running.copyWith(
        status: TranslationJobStatus.budgetPaused,
        apiUsage: const {'chargedTokensEstimate': 180, 'requests': 3},
      );
      TranslationJob queue(TranslationJob previous) => plan.queuedJob(
        inputPath: 'a.epub',
        outputDirectory: 'out',
        config: TranslationConfig.defaults(),
        newId: () => 'new',
        runStartedAt: 300,
        previous: previous,
      );
      final queued = queue(prior);
      expect(queued.id, 'book');
      expect(queued.completedBlocks, 0);
      expect(queued.resumeCheckpointBlocks, 1);
      expect(queued.apiUsage['priorChargedTokensEstimate'], 180);
      for (final changed in [
        prior.copyWith(inputPath: 'b.epub'),
        prior.copyWith(archiveDigest: 'other'),
        prior.copyWith(totalBlocks: 3),
        prior.copyWith(selectedChapterPaths: ['another.xhtml']),
      ]) {
        final next = queue(changed);
        expect(next.id, 'new');
        expect(next.resumeCheckpointBlocks, 0);
        expect(next.apiUsage, isNot(contains('priorChargedTokensEstimate')));
      }
    },
  );
}
