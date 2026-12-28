import 'dart:io';

import 'package:epub_translator_flutter/features/translation/application/translation_dashboard_controller.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspection_result.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/chapter_selection_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'bug_audit_round3_regression_test.dart' as fixture;

class _Book extends fixture.RetryProbeRepository {
  String digest = 'a' * 64;
  String chapter = 'OPS/second.xhtml';
  @override
  Future<InspectionResult> startJob({
    required String inputPath,
    required String outputDirectory,
    required TranslationConfig config,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
  }) async {
    final result = await super.startJob(
      inputPath: inputPath,
      outputDirectory: outputDirectory,
      config: config,
    );
    return InspectionResult(
      job: result.job,
      chapters: [
        for (final (i, c) in result.chapters.indexed)
          c.copyWith(
            sourceIdentity: EpubSourceIdentity(
              inputPath: inputPath,
              sha256: digest,
            ),
            path: i == 1 ? chapter : 'OPS/first.xhtml',
            includeInTranslation: true,
          ),
      ],
    );
  }
}

void main() {
  late Directory dir;
  late File file;
  late _Book book;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('folio-draft-');
    file = File(p.join(dir.path, 'selection.json'));
    book = _Book();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<TranslationDashboardController> inspect({
    String path = 'private-book.epub',
    TranslationJob? restart,
  }) async {
    final c = TranslationDashboardController(
      repository: book,
      selectionStore: ChapterSelectionStore(fileProvider: () async => file),
      historyStore: restart == null ? null : fixture.SeedHistory(restart),
      windowsPathObserverOverride: (_) async {},
    );
    addTearDown(c.dispose);
    if (restart != null) {
      await Future<void>.delayed(Duration.zero);
      await c.prepareInterruptedJob(c.state.interruptedJob!);
    } else {
      c.setInputPath(path);
      c.setOutputDirectory('out');
      await c.startInspection(generateStyle: false);
    }
    return c;
  }

  List<String> selection(TranslationDashboardController c) => [
    for (final ch in c.state.inspectedChapters)
      if (ch.includeInTranslation) ch.path,
  ];
  test(
    'only the last confirmed selection is restored for identical bytes under another name',
    () async {
      final c = await inspect();
      c.selectChapterPaths({'OPS/first.xhtml'});
      c.selectChapterPaths({'OPS/second.xhtml'});
      await c.selectionStore!.flushed;
      final reopened = await inspect(path: 'moved.epub');
      expect(selection(reopened), ['OPS/second.xhtml']);
      expect(reopened.state.draftStatus, ChapterDraftStatus.restored);
      expect(reopened.state.runEstimate!.totalBlocks, 1);
      final json = file.readAsStringSync();
      for (final sensitive in [
        'private-book.epub',
        'second.xhtml',
        'Hello.',
        '你好',
      ]) {
        expect(json, isNot(contains(sensitive)));
      }
      expect(book.styleRequests, 0);
      expect(book.selections, isEmpty);
    },
  );
  test(
    'replacement at the same path and changed chapter names do not restore a stale scope',
    () async {
      final c = await inspect();
      c.selectChapterPaths({'OPS/second.xhtml'});
      await c.selectionStore!.flushed;
      book.digest = 'b' * 64;
      final changed = await inspect();
      expect(selection(changed), hasLength(2));
      expect(changed.state.draftStatus, ChapterDraftStatus.changed);
      book.digest = 'a' * 64;
      book.chapter = 'OPS/replaced.xhtml';
      final mismatch = await inspect();
      expect(selection(mismatch), hasLength(2));
      expect(mismatch.state.draftStatus, ChapterDraftStatus.changed);
    },
  );
  test(
    'explicit reinspection resets an empty selection, including after restart',
    () async {
      final c = await inspect();
      c.selectChapterPaths({});
      await c.selectionStore!.flushed;
      final same = await inspect();
      expect(selection(same), isEmpty);
      await same.startInspection(generateStyle: false);
      await same.selectionStore!.flushed;
      expect(selection(same), hasLength(2));
      final next = await inspect();
      expect(selection(next), hasLength(2));
    },
  );
  test(
    'an interrupted job cannot silently restore scope on replaced bytes',
    () async {
      final original = TranslationJob(
        id: 'run',
        inputPath: 'book.epub',
        outputPath: 'out',
        status: TranslationJobStatus.running,
        phase: TranslationJobPhase.translation,
        archiveDigest: 'c' * 64,
        progress: .5,
        selectedChapterPaths: ['OPS/first.xhtml'],
        totalBlocks: 2,
        completedBlocks: 1,
      );
      final c = await inspect(
        restart: TranslationJob.fromJson(original.toJson()),
      );
      expect(selection(c), hasLength(2));
      expect(c.state.draftStatus, ChapterDraftStatus.changed);
      expect(c.state.resumePreparation, isNull);
      expect(book.styleRequests, 0);
      expect(book.selections, isEmpty);
    },
  );
  test('corrupt draft never stops local inspection', () async {
    file.writeAsStringSync('{invalid');
    final c = await inspect();
    expect(selection(c), hasLength(2));
    expect(c.state.job?.status, TranslationJobStatus.inspected);
  });
}
