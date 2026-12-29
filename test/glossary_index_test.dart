import 'dart:math';

import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/proper_name_normalizer.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_batch_planner.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_consistency_checker.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/glossary_index.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/translation_quality.dart';
import 'package:flutter_test/flutter_test.dart';

String _filler(int count) => List.generate(
  count,
  (i) =>
      'Mister ${String.fromCharCode(65 + i ~/ 26)}${String.fromCharCode(65 + i % 26)}ington => 客人$i',
).join('\n');

void main() {
  test('a repeated trigger visits a shared bucket only once', () {
    final words = List<String>.filled(250, 'aaa');
    final index = GlossaryIndex(words);
    expect(
      index.candidates('a' * 20000),
      List.generate(words.length, (i) => i),
    );
  });
  test('index keeps duplicate and overlapping literals in glossary order', () {
    final rng = Random(539);
    const alphabet = [
      'a',
      'b',
      'c',
      'A',
      '_',
      '章',
      '名',
      'ä',
      '\u0301',
      '💡',
      '\u0000',
      '\ud801',
      'à',
      '\n',
    ];
    String sample(int n) =>
        List.generate(n, (_) => alphabet[rng.nextInt(alphabet.length)]).join();
    for (final size in [0, 1, 8, 32, 129, 1024]) {
      final words = [for (var i = 0; i < size; i++) sample(rng.nextInt(11))];
      final index = GlossaryIndex(words);
      for (var i = 0; i < 40; i++) {
        final text = sample(i * 5) + (size > 0 ? words[rng.nextInt(size)] : '');
        expect(index.candidates(text), [
          for (var j = 0; j < size; j++)
            if (text.contains(words[j])) j,
        ]);
      }
    }
    final terms = [
      'she',
      'he',
      'her',
      'hers',
      'he',
      '',
      '🙂',
      '長い語',
      '\u0000here',
      '💡',
    ];
    final fixed = GlossaryIndex(terms);
    terms[1] = 'xyz';
    expect(fixed.candidates('she loves hers 🙂'), [0, 1, 2, 3, 4, 5, 6]);
  });

  test('compiled names preserve markup and first occurrence across a book', () {
    final raw =
        '${_filler(90)}\nAdam Smith => 亚当·斯密\nLi => 李\nAda => 艾达\nBob => Robert\nRobert => 罗伯特\nSmith => 斯密\n';
    final plan = ProperNameNormalizer.compileGlossary(raw);
    final mappings = ProperNameNormalizer.parseGlossary(raw);
    final before = ProperNameNormalizer.bookState(),
        after = ProperNameNormalizer.bookState();
    for (final text in [
      '<p>这是中文，没有英文。</p>',
      '<p title="Li">亚当·斯密（A<em>da</em>m Smi&#116;h）与 Li。</p>',
      '<p>Li 和 Ad<a id="pg"></a>am\u00a0Smith 见面了。</p>',
      '<p>刚刚 Bob 说话了。</p>',
      '<p>再次 Bob 路过。<code>Li</code> https://example.com/Li</p>',
      '<p>艾达 (ADA) 提到《书名》（by Adam Smith）。</p>',
      '<p>排除 alliance 和黑体 <strong>Li</strong>，以及 <a href="#a">Li</a>。</p>',
      '<p>Adam <b>Smith</b>（亚当·斯密）在此。</p>',
      '<p>中 A\uE003da 和 A&#100;a。</p>',
      '<p>Adam Smith 在这里，再次 Adam Smith。</p>',
    ]) {
      final expected = ProperNameNormalizer.normalizeHtml(
        text,
        mappings,
        targetLanguage: 'Chinese',
        state: before,
      );
      expect(
        plan.normalizeHtml(text, targetLanguage: 'Chinese', state: after),
        expected,
        reason: text,
      );
      expect(after.countedNames, before.countedNames);
    }
    const line = '<p>中文 Alice</p>';
    final changed = ProperNameNormalizer.compileGlossary('Alice => 爱丽丝');
    expect(
      changed.normalizeHtml(line, targetLanguage: 'Chinese'),
      contains('爱丽丝'),
    );
    expect(plan.normalizeHtml(line, targetLanguage: 'Chinese'), line);
  });

  test(
    'context index cannot drop inflections, aliases, notes or user overrides',
    () {
      const planner = TranslationBatchPlanner();
      List<String> selected(String input, String text) {
        final result = planner.selectRequestContext(
          context: const TranslationBatchContext(
            bookMemory: {
              'glossary': [
                {'source': 'people', 'target': '自动'},
                {'source': 'King', 'target': '旧版', 'locked': true},
              ],
            },
          ),
          batchBlocks: [
            ExtractedBlock(
              id: 'x',
              tagName: 'p',
              sourceHtml: '<p>$text</p>',
              sourceText: text,
            ),
          ],
          lockedGlossary: '${_filler(210)}\n$input\n原样保留说明',
        );
        expect(result.lockedGlossaryNotes, ['原样保留说明']);
        expect(result.bookMemory?['glossary'] ?? const [], isEmpty);
        return result.lockedGlossary
            .map((e) => '${e['source']}=${e['target']}')
            .toList();
      }

      const g =
          'child => 儿童\nperson|Peoplekind => 人\ngoose => 鹅\nmouse => 鼠\nwoman => 女\ntry => 尝试\nwrite => 写\nrun => 跑\nice-cream => 冰淇淋\n都城 => 京\nLily / Rose => 花\nO’Neil → 欧尼尔\nKing => 王\nKing => 国王';
      expect(
        selected(
          g,
          "Children, people, geese, mice, women tried writing and running. ice cream 在都城中 Lily and Rose O'Neil King.",
        ),
        [
          'child=儿童',
          'person=人',
          'goose=鹅',
          'mouse=鼠',
          'woman=女',
          'try=尝试',
          'write=写',
          'run=跑',
          'ice-cream=冰淇淋',
          '都城=京',
          'Lily / Rose=花',
          'O’Neil=欧尼尔',
          'King=国王',
        ],
      );
      expect(selected(g, 'Blacksmith, joking and kingly'), isEmpty);
      expect(selected('mouse => 小鼠', 'mice'), ['mouse=小鼠']);
    },
  );

  test(
    'review preserves original order when memory and user terms collide',
    () {
      final glossary =
          '${_filler(100)}\nSmith => 史密斯\nMary => 玛丽\nSmith => 斯密\nAda => 艾达';
      final report = const TranslationConsistencyChecker().check(
        config: TranslationConfig.defaults().copyWith(lockedGlossary: glossary),
        sourceHtml: '<p>Ada Mary Li Smith King in alliance.</p>',
        translatedHtml: '<p>他们来了。</p>',
        knownTerms: {'Li': '李', 'Smith': '旧', 'King': '王', 'An': '安'},
      );
      final rows = report.where((e) => e['code'] == 'glossary').toList();
      final keys = [
        'Li => 李',
        'Smith => 斯密',
        'King => 王',
        'Mary => 玛丽',
        'Ada => 艾达',
      ];
      expect(rows.length, keys.length);
      for (var i = 0; i < keys.length; i++) {
        expect(rows[i]['detail'], contains(keys[i]));
      }
    },
  );

  test('residual exemptions still follow the sequential longest-first rules', () {
    final g =
        '${_filler(180)}\nFoo Bar => foo\nLongest => long\nMüller => 姓\nA.*B = 正则字面值\nBob => 鲍勃\n章一 => 1';
    final rules = TranslationQuality.lockedTermRulesForTest(g);
    for (final s in [
      'FooLongestBar',
      'Foo Longest Bar',
      'Foob bob 李Bob',
      'Bob’s Bob_9',
      '章一章一 A.*B Müller',
      'X',
      '',
    ]) {
      final expected = rules.fold<String>(s, (r, p) => r.replaceAll(p, ' '));
      expect(TranslationQuality.stripLockedTermsForTest(s, g), expected);
    }
  });
}
