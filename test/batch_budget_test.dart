import 'dart:io';

import 'package:epub_translator_flutter/features/translation/domain/batch_budget.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_api_metrics.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_book_budget.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_budget_paused.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory directory;
  const estimate = (input: 40, output: 60);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('batch_budget_test_');
    addTearDown(() => directory.delete(recursive: true));
  });

  Future<TranslationBookBudget> open({int cap = 0, String name = 'a'}) async {
    final book = await TranslationBookBudget.open(
      file: Future.value(File(path.join(directory.path, name))),
      maxTokens: cap,
      throwIfCancelled: () {},
    );
    addTearDown(book.close);
    return book;
  }

  Future<TranslationBookReservation> reserve(
    TranslationBookBudget book, {
    String kind = 'blocks',
    int tokens = 100,
  }) => book.reserve(
    kind: kind,
    estimate: (input: 40, output: tokens - 40),
    throwIfCancelled: () {},
  );

  TranslationApiMetrics attempt(int total, {String kind = 'blocks'}) =>
      TranslationApiMetrics()..recordAttempt(
        kind: kind,
        estimate: estimate,
        usage: {'total_tokens': total},
      );

  final batchPause = throwsA(
    isA<TranslationBudgetPausedException>().having(
      (error) => error.apiUsage['batchBudgetPaused'],
      'batchBudgetPaused',
      true,
    ),
  );

  test(
    'prior charges and style attribution never duplicate queue spend',
    () async {
      final prior = await open();
      await prior.settle(await reserve(prior), attempt(70));
      await reserve(prior); // Recovered on the next open as a prior attempt.
      await prior.close();

      final batch = BatchBudget(limit: 120);
      await batch.run(() async {
        final profile = await open();
        expect(profile.apiUsage['priorChargedTokensEstimate'], 170);
        expect(batch.spent, 0);
        final style = attempt(20, kind: 'style');
        final request = await reserve(profile, kind: 'style');
        await profile.settle(request, style);
        await profile.settle(request, style);
        await profile.close();
        expect(batch.spent, 20);

        final book = await open();
        book.includeStyleUsage(style);
        expect(book.apiUsage['priorChargedTokensEstimate'], 190);
        expect(batch.spent, 20);
        await book.settle(await reserve(book), null);
        expect(batch.spent, 20);
        await book.settle(
          await reserve(book),
          TranslationApiMetrics()
            ..recordAttempt(kind: 'blocks', estimate: estimate, failed: true),
        );
        expect(book.apiUsage['requests'], 2);
        expect(book.apiUsage['chargedTokensEstimate'], 290);
        expect(batch.spent, 120);
        expect(batch.exhausted, isTrue);
        expect(batch.refused, isFalse);
        await book.close();

        final next = await open(name: 'b');
        await expectLater(reserve(next), batchPause);
        expect(next.apiUsage['maxBookTokens'], 0);
        expect(next.apiUsage['nextRequestEstimatedTokens'], 100);
        expect(batch.refused, isTrue);
      });
      expect(BatchBudget.current, isNull);
    },
  );

  test(
    'cumulative book cap can pause a book independently of the queue',
    () async {
      final prior = await open();
      await prior.settle(await reserve(prior), attempt(70));
      await prior.close();
      final batch = BatchBudget(limit: 100);
      final book = await batch.run(() => open(cap: 150));
      await expectLater(
        reserve(book),
        throwsA(isA<TranslationBudgetPausedException>()),
      );
      expect(book.apiUsage, isNot(contains('batchBudgetPaused')));
      expect(book.apiUsage['maxBookTokens'], 150);
      expect(batch.refused, isFalse);
      expect(batch.spent, 0);
    },
  );

  test(
    'contending requests wait for settlement and retain reported overage',
    () async {
      final batch = BatchBudget(limit: 120);
      final book = await batch.run(() => open(cap: 500));
      final first = await reserve(book);
      var admitted = false;
      final waiting = reserve(book).then((request) {
        admitted = true;
        return request;
      });
      await Future<void>.delayed(Duration.zero);
      expect(admitted, isFalse);
      expect(batch.refused, isFalse);
      await book.settle(first, attempt(20));
      await book.settle(await waiting, attempt(130));
      expect(batch.spent, 150);
      expect(batch.exhausted, isTrue);
      await expectLater(reserve(book), batchPause);
      expect(book.apiUsage['maxBookTokens'], 500);
    },
  );

  test(
    'reset and limit changes release refusal while retaining usage',
    () async {
      final batch = BatchBudget();
      final first = await batch.run(() => open());
      await first.settle(await reserve(first), attempt(80));
      expect(batch.exhausted, isFalse);
      batch.setLimit(150);
      await expectLater(reserve(first), batchPause);
      expect(batch.refused, isTrue);
      expect(batch.exhausted, isFalse);
      await first.close();

      batch.resetRefusal();
      expect(batch.refused, isFalse);
      final next = await batch.run(() => open(name: 'b'));
      await next.settle(await reserve(next, tokens: 70), attempt(50));
      await expectLater(reserve(next), batchPause);
      batch.setLimit(230);
      expect(batch.refused, isFalse);
      expect(batch.spent, 130);
      await next.settle(await reserve(next), attempt(100));
      expect(next.apiUsage, isNot(contains('batchBudgetPaused')));
      expect(batch.exhausted, isTrue);
      batch.setLimit(0);
      await next.settle(await reserve(next), attempt(10));
      expect(batch.exhausted, isFalse);
      expect(batch.spent, 240);
    },
  );

  test('a corrupt ledger fails closed even with no book cap', () async {
    await File(path.join(directory.path, 'a')).writeAsString('corrupt');
    final batch = BatchBudget(limit: 100);
    await expectLater(
      batch.run(() => open()),
      throwsA(isA<TranslationBudgetAccountingException>()),
    );
    expect(batch.spent, 0);
    expect(batch.refused, isFalse);
  });

  test(
    'TranslationJob JSON roundtrip preserves top-level batchBudgetPaused only when true',
    () {
      final paused = TranslationJob(
        id: 'job-batch',
        inputPath: 'a.epub',
        outputPath: '',
        status: TranslationJobStatus.budgetPaused,
        phase: TranslationJobPhase.translation,
        progress: 0,
        apiUsage: const {
          'batchBudgetPaused': true,
          'cumulativeUsage': {'batchBudgetPaused': true},
        },
      );
      final restored = TranslationJob.fromJson(paused.toJson());
      expect(restored.apiUsage['batchBudgetPaused'], isTrue);
      expect(
        (restored.apiUsage['cumulativeUsage'] as Map?)?.containsKey(
          'batchBudgetPaused',
        ),
        isFalse,
      );

      final nonBool = TranslationJob.fromJson({
        ...paused.toJson(),
        'apiUsage': {'batchBudgetPaused': 'true'},
      });
      expect(nonBool.apiUsage.containsKey('batchBudgetPaused'), isFalse);

      final falseFlag = TranslationJob.fromJson({
        ...paused.toJson(),
        'apiUsage': {'batchBudgetPaused': false},
      });
      expect(falseFlag.apiUsage.containsKey('batchBudgetPaused'), isFalse);
    },
  );
}
