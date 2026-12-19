import 'dart:async';

import 'package:epub_translator_flutter/features/translation/domain/repositories/translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/domain/translation_pause.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_work_queue.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'pause drains active work, stops new claims and resumes in order',
    () async {
      final gate = TranslationPause();
      final sent = <int>[];
      final released = Completer<void>();
      final started = Completer<void>();
      final result = gate.run(
        () => const TranslationWorkQueue().map<int, int>(
          [1, 2, 3, 4, 5],
          concurrency: 2,
          process: (item, index) async {
            expect(TranslationPause.current, same(gate));
            sent.add(item);
            if (item == 2) started.complete();
            await released.future;
            return item;
          },
        ),
      );
      await started.future;
      gate.pause();
      released.complete();
      await Future<void>.delayed(Duration.zero);
      expect(sent, [1, 2]);
      expect(TranslationPause.current, isNull);
      gate.resume();
      gate.pause();
      await Future<void>.delayed(Duration.zero);
      expect(sent, [1, 2]);
      gate.resume();
      expect(await result, [1, 2, 3, 4, 5]);
      expect(sent, [1, 2, 3, 4, 5]);
    },
  );

  test('cancelling a pause releases all permits without sending', () async {
    final gate = TranslationPause()..pause();
    final budget = TranslationRequestBudget(1);
    var sent = 0;
    final ready = gate.run(
      () => Future.wait([
        for (var i = 0; i < 4; i++) budget.run(() async => sent++),
      ]),
    );
    final done = expectLater(
      ready,
      throwsA(isA<TranslationCancelledException>()),
    );
    await Future<void>.delayed(Duration.zero);
    gate.cancel();
    await done;
    expect(sent, 0);
    await budget.run(() async => sent++);
    expect(sent, 1);
  });
}
