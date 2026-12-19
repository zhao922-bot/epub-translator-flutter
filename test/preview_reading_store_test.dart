import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:epub_translator_flutter/features/preview/application/preview_block_reader.dart';
import 'package:epub_translator_flutter/features/preview/application/preview_reading_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final first = 'a' * 64;
  final second = 'b' * 64;
  const bookmark = (chapter: 2, passage: 17, page: 1);
  const start = (chapter: 0, passage: 0, page: 0);

  test(
    'only book digests, numeric positions and reading options round trip',
    () async {
      final root = await Directory.systemTemp.createTemp('folio_reader_');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/reading.json');
      final store = PreviewReadingStore(file: () async => file);
      addTearDown(store.dispose);
      await store.remember('private-title.epub', bookmark);
      await store.remember(first, bookmark);
      await store.remember(second, start);
      await store.configure(
        mode: ReadingMode.translation,
        fontSize: 20,
        lineHeight: 16,
      );
      expect(jsonDecode(await file.readAsString()), {
        'positions': {
          first: [2, 17, 1],
          second: [0, 0, 0],
        },
        'mode': 'translation',
        'fontSize': 20,
        'lineHeight': 16,
      });
      final reopened = PreviewReadingStore(file: () async => file);
      addTearDown(reopened.dispose);
      await reopened.ready;
      expect(reopened.position(first), bookmark);
      expect(reopened.position(second), start);
      expect(reopened.mode, ReadingMode.translation);
      expect(reopened.fontSize, 20);
      expect(reopened.lineHeight, 16);
    },
  );

  test(
    'late preferences respect navigation, clamp sizes and ignore invalid coordinates',
    () async {
      final root = await Directory.systemTemp.createTemp('folio_reader_');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/reading.json');
      await file.writeAsString(
        jsonEncode({
          'positions': {
            first: [5, 2, 0],
            second: [1, -3, 0],
          },
          'mode': 'unknown',
          'fontSize': 900,
          'lineHeight': 0,
        }),
      );
      final pending = Completer<File>();
      final store = PreviewReadingStore(file: () => pending.future);
      addTearDown(store.dispose);
      final write = store.remember(first, bookmark);
      pending.complete(file);
      await write;
      expect(store.position(first), bookmark);
      expect(store.position(second), start);
      expect(store.mode, ReadingMode.bilingual);
      expect(store.fontSize, 28);
      expect(store.lineHeight, 12);
    },
  );

  test('long passages preserve a Unicode pair across page boundaries', () {
    final prefix = 'x' * (previewPageSize - 1);
    final body = '$prefix📖end';
    expect(previewPageText(body, 0), prefix);
    expect(previewPageText(body, 1), '📖end');
    expect(previewPageText(body, 2), isEmpty);
  });
}
