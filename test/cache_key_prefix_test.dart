import 'dart:convert';
import 'dart:ffi';
import 'package:crypto/crypto.dart';
import 'package:epub_translator_flutter/shared/io/cache_key_prefix.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('prepared keys keep the exact UTF-8 and field separators', () {
    for (final glossary in [
      '',
      'a' * 65,
      '世界 => world\n' * 1200,
      '\u0000\ud800|\u0301🙂',
    ]) {
      final head = 'settings|$glossary|';
      final prepared = CacheKeyPrefix(head);
      for (final tail in [
        '',
        'chapter|p-1|<p>Tom &amp; Jerry</p>',
        '章|B|🔒',
        '\udfff',
        '同样',
        '同样',
      ]) {
        expect(
          prepared.digest(tail),
          sha256.convert(utf8.encode('$head$tail')).toString(),
        );
      }
    }
  });
  test('a UTF-16 pair split across the boundary is encoded only once', () {
    final head = 'a' * 512;
    expect(
      CacheKeyPrefix('$head\ud83d').digest('\ude03'),
      sha256.convert(utf8.encode('$head😃')).toString(),
    );
  });
  test('a library without the expected ABI falls back to Dart', () {
    final head = 'term => 源\n' * 128;
    final prepared = CacheKeyPrefix(head, library: DynamicLibrary.process());
    expect(prepared.isAccelerated, isFalse);
    expect(
      prepared.digest('text'),
      sha256.convert(utf8.encode('${head}text')).toString(),
    );
  });
}
