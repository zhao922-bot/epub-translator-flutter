import 'dart:math';

import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_dom.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/xhtml_depth.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('simple nesting accepts only a provable upper bound', () {
    const valid =
        '<?xml version="1.0"?><!DOCTYPE html><html><x:p id="a>b">💡<br/></x:p></html>';
    expect(hasSimpleXhtmlNesting(valid, 2), isTrue);
    expect(hasSimpleXhtmlNesting(valid, 1), isFalse);
    for (final source in [
      '<a><b></a></b>',
      '<script>"</script>"',
      '<STYLE>x</STYLE>',
      '<!-- </a> --><a/>',
      '<![CDATA[<a>]]>',
      '<a b=">',
      '<a:b:c/>',
      '<a::p/>',
      '<名></名>',
      '<b <i>',
      '<?xml >',
      '<b></B>',
      '<a></a><',
      '<h:style>text</h:style>',
    ]) {
      expect(hasSimpleXhtmlNesting(source, 128), isFalse, reason: source);
    }
    expect(
      () => validateEpubMarkupDepth('<a>' * 129 + '</a>' * 129),
      throwsFormatException,
    );
    expect(
      () => validateEpubMarkupDepth('<a>' * 128 + '</a>' * 128),
      returnsNormally,
    );
  });
  test(
    'fast and token paths agree at depth boundaries including adversarial markup',
    () {
      // A neutral comment forces the token fallback without changing the stack.
      bool valid(String markup, int limit) {
        try {
          validateEpubMarkupDepth(markup, maxDepth: limit);
          return true;
        } on FormatException {
          return false;
        }
      }

      final rng = Random(121);
      const samples = [
        '<b>',
        '</b>',
        '<q/>',
        '<s x=">">',
        '</s>',
        '<i a="<b>">',
        '</i>',
        '<B>',
        '<script>',
        '</script>',
        '<style/>',
        '<br>',
        '<div/>',
        '<!--',
        '-->',
        '<span a="',
        '"/>',
        '<svg:path/>',
        '<名>',
        '</名>',
        '<!--<b>-->',
        '<!DOCTYPE html>',
        '<?xml version="1.0"?>',
        '\n',
        '中文🙂',
      ];
      for (var i = 0; i < 2000; i++) {
        final text = List.generate(
          1 + rng.nextInt(26),
          (_) => samples[rng.nextInt(samples.length)],
        ).join();
        final limit = rng.nextInt(5);
        expect(valid(text, limit), valid('<!-- -->$text', limit), reason: text);
      }
    },
  );
}
