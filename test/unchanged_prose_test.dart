import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/unchanged_prose_check.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const sentence = 'The ferry arrived at its destination.';
  ExtractedBlock block(
    int id, {
    String text = sentence,
    String? source,
    String? result,
    bool signature = false,
  }) => ExtractedBlock(
    id: 'p-$id',
    tagName: 'p',
    sourceText: text,
    sourceHtml: source ?? '<p>$text</p>',
    isAuthorSignature: signature,
    translatedHtml: result ?? source ?? '<p>$text</p>',
  );
  test(
    'chapter and book ratios use only eligible prose and include cached translations',
    () {
      final checks = UnchangedProseCheck();
      void add(String chapter, List<ExtractedBlock> blocks) =>
          checks.addChapter(chapter, blocks, glossary: '', degraded: {});
      add('one', [block(1), block(2)]);
      expect(checks.suspiciousKeys, isEmpty);
      add('two', [
        block(1),
        block(2, result: '<p>The <b>ferry</b> arrived at its destination.</p>'),
      ]);
      expect(checks.suspiciousKeys, hasLength(4));
      add(
        'three',
        List.generate(
          20,
          (n) => block(n, result: '<p>Le ferry est arrivé.</p>'),
        ),
      );
      expect(checks.suspiciousKeys, isEmpty);
      add('four', [
        block(1),
        block(2),
        block(3),
        block(4),
        block(5, result: '<p>Le ferry est arrivé.</p>'),
      ]);
      expect(checks.suspiciousKeys, hasLength(4));
      expect(
        checks.suspiciousKeys.every((k) => k.startsWith('four\u0000')),
        isTrue,
      );
    },
  );
  test(
    'names, quotations, protected markup, mappings and fallbacks do not trigger an alert',
    () {
      final checks = UnchangedProseCheck();
      checks.addChapter(
        'one',
        [
          for (int i = 0; i < 5; ++i)
            block(i, text: 'Rose Alice Margaret Mary Peterson'),
          block(5, text: 'On deck.'),
          block(6, source: '<p><code>$sentence</code></p>'),
          block(7, source: '<p translate="no">$sentence</p>'),
          block(8, text: '“$sentence”'),
          block(9, signature: true),
          block(10, text: 'The journey across the wide blue sea.'),
          block(11),
          block(12),
        ],
        glossary:
            'The journey across the wide blue sea => The journey across the wide blue sea',
        degraded: {'one\u0000p-11'},
      );
      expect(checks.suspiciousKeys, isEmpty);
    },
  );
}
