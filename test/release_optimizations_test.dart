import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/glossary_files.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/glossary_library_store.dart';
import 'package:epub_translator_flutter/features/settings/application/api_profile.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_run_estimate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const book = TranslationRunEstimate(
    selectedChapters: 2,
    totalBlocks: 100,
    estimatedApiBatches: 10,
    estimatedInputTokens: 10000,
  );
  test('reuse only discounts variable translation work', () {
    TranslationRunEstimate estimate(int hits) => book.withProgress(
      completedBlocks: hits,
      totalBlocks: 100,
      styleEnabled: true,
      reviewEnabled: true,
      reviewBudget: 2000,
      reserveFullAuxiliary: true,
    );
    expect(estimate(100).bookTokensHigh, 3100);
    expect(estimate(100).bookTokensLow, 0);
    expect(
      estimate(90).bookTokensLow,
      closeTo(estimate(0).bookTokensLow / 10, 1),
    );
    expect(
      estimate(90).bookTokensHigh - 3100,
      closeTo((estimate(0).bookTokensHigh - 3100) / 10, 1),
    );
    expect(
      book
          .withProgress(
            completedBlocks: 100,
            totalBlocks: 100,
            reviewEnabled: true,
            reviewBudget: 500,
          )
          .bookTokensHigh,
      0,
    );
  });
  const g = GlossaryLibrary(
    name: '术语',
    id: 'id',
    content: 'Alice => 爱丽丝\n# note\nMétro => 地铁',
    updatedAtMs: 42,
  );
  test(
    'Windows native file picker round trip never overwrites an export',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('epub_translator/windows_native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final dir = await Directory.systemTemp.createTemp('portable-glossary-');
      addTearDown(() => dir.delete(recursive: true));
      String? selected;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'pickDirectory' => dir.path,
          'pickGlossary' => selected,
          _ => throw StateError(call.method),
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const files = GlossaryFiles();
      selected = await files.save(g, GlossaryFormat.json);
      expect((await files.pick())?.content, g.content);
      final second = await files.save(g, GlossaryFormat.json);
      expect(second, isNot(selected));
      expect(
        File(selected!).readAsBytesSync(),
        File(second!).readAsBytesSync(),
      );
    },
    skip: !Platform.isWindows,
  );

  for (final format in GlossaryFormat.values) {
    for (final markerCount in [1, 2]) {
      test(
        'UTF-8 BOM x$markerCount in ${format.name} does not become glossary text',
        () {
          const commentFirst = GlossaryLibrary(
            id: 'external',
            name: '外部',
            content: '# 注释\nAlice => 爱丽丝',
            updatedAtMs: 0,
          );
          final data = [
            for (int i = 0; i < markerCount; i++) ...[0xef, 0xbb, 0xbf],
            ...GlossaryFiles.encode(commentFirst, format),
          ];
          final doc = GlossaryFiles.decode('外部.${format.name}', data);
          expect(doc.content, commentFirst.content);
        },
      );
    }

    test(
      'portable glossary in ${format.name} preserves notes without internal identifiers',
      () {
        final data = GlossaryFiles.encode(g, format);
        expect(utf8.decode(data), isNot(contains('updatedAtMs')));
        final doc = GlossaryFiles.decode('术语.${format.name}', data);
        expect(doc.name, g.name);
        expect(doc.content, g.content);
      },
    );
  }
  test('bad or oversized imports are rejected', () {
    for (final invalid in [
      <int>[0xff],
      <int>[0],
      List.filled(GlossaryFiles.maxBytes + 1, 65),
    ]) {
      expect(
        () => GlossaryFiles.decode('x.txt', invalid),
        throwsFormatException,
      );
    }
    expect(
      () => GlossaryFiles.decode('x.csv', utf8.encode('a,b')),
      throwsFormatException,
    );
    expect(
      () => GlossaryFiles.decode('x.json', utf8.encode('{"name":"bad"}')),
      throwsFormatException,
    );
    expect(
      () => GlossaryFiles.decode('x.tsv', utf8.encode('a\tb\tc')),
      throwsFormatException,
    );
    expect(
      GlossaryFiles.decode(
        'a.tsv',
        utf8.encode('\ufeffcat\t猫\r\ndog\t狗'),
      ).content,
      'cat => 猫\ndog => 狗',
    );
  });
  test(
    'same endpoint and model with a different key is not the active profile',
    () {
      TranslationConfig config(String key) => TranslationConfig.defaults()
          .copyWith(apiKey: key, deepseekApiKey: key);
      final saved = ApiProfile.capture('primary', config('sample-secret'))!;
      expect(
        saved.matches(ApiProfile.preview(config('sample-secret'))),
        isTrue,
      );
      expect(
        saved.matches(ApiProfile.preview(config('other-secret'))),
        isFalse,
      );
      expect(jsonEncode(saved.toJson()), isNot(contains('sample-secret')));
    },
  );
}
