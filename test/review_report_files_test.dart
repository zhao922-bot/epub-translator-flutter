import 'dart:convert';
import 'dart:io';

import 'package:epub_translator_flutter/features/translation/infrastructure/review_report_files.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late File index;
  late File records;
  final hash = '0' * 64;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('review_file_bounds_');
    index = File('${dir.path}/book.epub.quality.json');
    records = File('${index.path}.bin');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  Map<String, dynamic> descriptor(int length, {int offset = 0}) => {
    'length': length,
    'offset': offset,
    'blocks': 1,
    'sha256': hash,
    'baseHtmlSha256': hash,
  };
  for (final delta in [-1, 0, 1]) {
    test('a chapter record at 64 MiB + $delta bytes', () async {
      final size = ReviewReportFiles.maxRecordBytes + delta;
      final handle = await records.open(mode: FileMode.write);
      try {
        await handle.truncate(size);
      } finally {
        await handle.close();
      }
      void read() => ReviewReportFiles.validateIndex(index.path, {
        'body': descriptor(size),
      });
      expect(read, delta > 0 ? throwsFormatException : returnsNormally);
    });
  }
  test(
    'index rejects overlap, gaps, trailing bytes and path substitution',
    () async {
      await records.writeAsBytes([1, 2, 3, 4]);
      for (final offset in [0, 1, 3]) {
        expect(
          () => ReviewReportFiles.validateIndex(index.path, {
            'a': descriptor(2),
            'b': descriptor(2, offset: offset),
          }),
          throwsFormatException,
        );
      }
      expect(
        () => ReviewReportFiles.validateIndex(index.path, {'a': descriptor(2)}),
        throwsFormatException,
      );
      expect(
        () => ReviewReportFiles.readChapter({
          'version': 3,
          'indexPath': index.path,
        }, descriptor(4)),
        throwsFormatException,
      );
    },
  );
  Map<String, dynamic> report(String text) => {
    'version': 2,
    'rendering': {
      'chapters': {
        'c.xhtml': {
          'originalHtml': text,
          'translations': {'a': '译文'},
          'baseHtmlSha256': hash,
        },
      },
    },
  };
  test(
    'UTF-8 expansion over 8 MiB uses a companion and checks its bytes on every read',
    () async {
      final content = '测' * (3 * 1024 * 1024);
      await ReviewReportFiles.writeInitial(index, report(content));
      final opened = OpenedReview(
        index.path,
        jsonDecode(await index.readAsString()) as Map<String, dynamic>,
      );
      expect(opened['version'], 3);
      expect(await index.length(), lessThan(4096));
      final record = opened['rendering']['chapters']['c.xhtml'] as Map;
      expect(
        (ReviewReportFiles.readChapter(opened, record)['originalHtml']
                as String)
            .length,
        content.length,
      );
      final length = await records.length();
      final handle = await records.open(mode: FileMode.append);
      try {
        await handle.setPosition(123);
        await handle.writeByte(0);
      } finally {
        await handle.close();
      }
      expect(await records.length(), length);
      expect(
        () => ReviewReportFiles.readChapter(opened, record),
        throwsFormatException,
      );
    },
  );
  test('existing directory is preserved when it blocks an index', () async {
    await Directory(index.path).create();
    await expectLater(
      ReviewReportFiles.writeInitial(index, report('a' * (8 * 1024 * 1024))),
      throwsA(isA<FileSystemException>()),
    );
    expect(await records.exists(), isFalse);
    expect(await Directory(index.path).exists(), isTrue);
  });
  test('invalid split metadata leaves no unfinished companion', () async {
    final invalid = report('a' * (8 * 1024 * 1024));
    invalid['rendering']['chapters']['c.xhtml']['baseHtmlSha256'] = 'bad';
    await expectLater(
      ReviewReportFiles.writeInitial(index, invalid),
      throwsFormatException,
    );
    expect(await records.exists(), isFalse);
    expect(await index.exists(), isFalse);
  });
  test('an existing index cannot be replaced by an initial write', () async {
    await index.writeAsString('prior report');
    await expectLater(
      ReviewReportFiles.writeInitial(index, report('new')),
      throwsA(isA<FileSystemException>()),
    );
    expect(await index.readAsString(), 'prior report');
    expect(await records.exists(), isFalse);
  });
}
