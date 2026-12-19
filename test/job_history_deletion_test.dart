import 'dart:convert';
import 'dart:io';

import 'package:epub_translator_flutter/features/translation/application/dashboard_job_history_helper.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/job_history_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late File history;
  late JobHistoryStore store;
  late TranslationJob book;
  late TranslationJob other;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('folio-entry-');
    history = File('${temp.path}/job-history.json');
    store = JobHistoryStore(historyFileProvider: () async => history);
    book = TranslationJob(
      id: 'book',
      inputPath: '${temp.path}/book.epub',
      outputPath: '${temp.path}/translated.epub',
      qualityReportPath: '${temp.path}/report.json',
      status: TranslationJobStatus.completed,
      phase: TranslationJobPhase.translation,
      runStartedAt: 100,
      recordRevision: 3,
      apiUsage: const {'completionTokens': 7, 'requests': 2},
      progress: 1,
    );
    other = book.copyWith(id: 'other', runStartedAt: 200);
  });
  tearDown(() => temp.delete(recursive: true));

  Future<bool> remove(
    TranslationJob expected, {
    int clearedAt = 0,
    bool current = true,
  }) => store.deleteEntry(
    expected,
    clearedAtEpochMs: clearedAt,
    stillCurrent: () => current,
  );

  test(
    'deletes only the confirmed record and leaves files and peer updates intact',
    () async {
      final files = [
        book.inputPath,
        book.outputPath,
        book.qualityReportPath!,
      ].map(File.new);
      for (final file in files) {
        await file.writeAsString('preserve');
      }
      await store.save([book], clearedAtEpochMs: 40);
      final seen = await store.loadWithTombstone();
      final peer = JobHistoryStore(historyFileProvider: () async => history);
      await peer.saveMerged(
        merge: (jobs, _) => [other, ...jobs],
        clearedAtEpochMs: 40,
      );
      expect(await remove(seen.jobs.single, clearedAt: seen.clearedAt), isTrue);
      final remaining = await peer.loadWithTombstone();
      expect(remaining.clearedAt, 40);
      expect(remaining.jobs.single.id, other.id);
      for (final file in files) {
        expect(await file.readAsString(), 'preserve');
      }
    },
  );

  test(
    'stale merges and saves cannot restore a removal, but newer runs survive',
    () async {
      await store.save([book]);
      expect(await remove(book), isTrue);
      final peer = JobHistoryStore(historyFileProvider: () async => history);
      await peer.saveMerged(
        merge: (jobs, _) => DashboardJobHistoryHelper.mergeHistorySnapshots([
          book,
          other,
        ], jobs),
        clearedAtEpochMs: 0,
      );
      expect((await store.load()).single.id, other.id);
      await peer.save([book, other]);
      expect((await store.load()).single.id, other.id);
      await peer.saveMerged(
        merge: (jobs, _) => [book.copyWith(runStartedAt: 101), ...jobs],
        clearedAtEpochMs: 0,
      );
      expect((await store.load()).map((row) => row.runStartedAt), [101, 200]);
      await peer.saveMerged(merge: (_, _) => [], clearedAtEpochMs: 50);
      expect(
        jsonDecode(await history.readAsString()),
        isNot(contains('deletedRuns')),
      );
    },
  );

  test(
    'refuses stale revisions, concurrent clears, running jobs and a late lock',
    () async {
      final latest = book.copyWith(recordRevision: 4);
      final live = other.copyWith(status: TranslationJobStatus.running);
      await store.save([latest, live], clearedAtEpochMs: 5);
      final before = await history.readAsString();
      expect(await remove(book, clearedAt: 5), isFalse);
      expect(await remove(live, clearedAt: 5), isFalse);
      expect(await remove(latest), isFalse);
      expect(await remove(latest, clearedAt: 5, current: false), isFalse);
      expect(await history.readAsString(), before);
    },
  );

  test(
    'a stale row does not displace another job at the history limit',
    () async {
      final originals = [
        for (var i = 19; i > 0; i--)
          book.copyWith(id: 'old-$i', runStartedAt: i),
      ];
      await store.save([book, ...originals]);
      expect(await remove(book), isTrue);
      await store.saveMerged(
        merge: (jobs, _) => [other, ...jobs],
        clearedAtEpochMs: 0,
      );
      await store.saveMerged(
        merge: (jobs, _) =>
            DashboardJobHistoryHelper.mergeHistorySnapshots([book], jobs),
        clearedAtEpochMs: 0,
      );
      final remaining = await store.load();
      expect(remaining, hasLength(20));
      expect(remaining.last.id, 'old-1');
      expect(remaining.any((job) => job.id == book.id), isFalse);
    },
  );

  test('serializes independent deletions from legacy history', () async {
    await history.writeAsString(jsonEncode([book.toJson(), other.toJson()]));
    expect(await Future.wait([remove(book), remove(other)]), [true, true]);
    expect(await store.load(), isEmpty);
    expect(await remove(book), isFalse);
  });
}
