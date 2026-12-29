import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:epub_translator_flutter/features/jobs/presentation/widgets/editions_button.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/edition_opener.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/edition_store.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/translation_review_store.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'support/review_baseline_fixture.dart';

void main() {
  late Directory temp, index;
  late EditionStore store;
  late String output;
  late TranslationJob job;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('editions-');
    index = Directory(path.join(temp.path, 'private'));
    store = EditionStore(directory: index);
    output = path.join(temp.path, '译本 & reader.epub');
    job = TranslationJob(
      id: 'private-job-id',
      inputPath: path.join(temp.path, 'source.epub'),
      outputPath: output,
      status: TranslationJobStatus.completedWithWarnings,
      phase: TranslationJobPhase.translation,
      progress: 1,
      errorMessage: 'private diagnostics',
      currentBlock: 'private block',
    );
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Future<bool> record({bool bilingual = false}) => store.recordTranslation(
    job,
    bilingual: bilingual,
    targetLanguage: 'Chinese',
  );

  test(
    'a large export remains compatible with the stored SHA-256 and detects edits',
    () async {
      final source = Uint8List(1024 * 1024 + 1)..last = 17;
      final file = File(output)..writeAsBytesSync(source);
      final stamp = file.lastModifiedSync();
      expect(await record(), isTrue);
      final stored = (await store.load([job])).single;
      expect(stored.fingerprint, sha256.convert(source).toString());
      expect(await stored.status(verify: true), EditionStatus.present);
      source.last++;
      file.writeAsBytesSync(source);
      file.setLastModifiedSync(stamp);
      expect(await stored.status(verify: true), EditionStatus.changed);
    },
  );
  test(
    'restarts preserve versions and detect replacements with equal size and mtime',
    () async {
      final file = File(output)..writeAsStringSync('original');
      final modified = file.lastModifiedSync();
      expect(await record(), isTrue);
      file.writeAsStringSync('modified');
      file.setLastModifiedSync(modified);
      expect(await record(bilingual: true), isTrue);
      final records = await EditionStore(directory: index).load([job, job]);
      expect(records, hasLength(2));
      final old = records.singleWhere((e) => e.bilingual == false);
      final current = records.singleWhere((e) => e.bilingual == true);
      expect(await old.status(verify: true), EditionStatus.changed);
      expect(await current.status(verify: true), EditionStatus.present);
      file.renameSync('$output.moved');
      expect(await current.status(), EditionStatus.missing);
      expect(File('$output.moved').readAsStringSync(), 'modified');
    },
  );

  test('local re-exports inherit the source and store only metadata', () async {
    final rendering = writeReviewBaselineFixture(output)
      ..['completeSnapshot'] = true
      ..['sourceLanguages'] = ['en'];
    expect(await record(), isTrue);
    final report = File('$output.quality.json')
      ..writeAsStringSync(
        jsonEncode({
          'version': 2,
          'outputPath': output,
          'rendering': rendering,
          'corrections': [],
        }),
      );
    const review = TranslationReviewStore();
    const key = 'story.xhtml\u0000p-1';
    final reviewed = await review.export(
      reportPath: report.path,
      baseOutputPath: output,
      accepted: {},
      manuallyReviewed: {key},
      editionStore: store,
    );
    final edited = await review.export(
      reportPath: report.path,
      baseOutputPath: output,
      accepted: {},
      bilingual: true,
      manuallyReviewed: {key},
      manualEdits: {key: '<p>她伤心地哭泣。</p>'},
      editionStore: store,
    );
    final records = await store.load();
    expect(records, hasLength(3));
    expect(records.map((e) => e.sourcePath).toSet(), {job.inputPath});
    final manual = records.singleWhere((e) => e.outputPath == edited);
    expect(manual.bilingual, isTrue);
    expect(manual.edited, 1);
    expect(manual.reviewed, 1);
    expect(manual.localExport, isTrue);
    expect(manual.language, 'zh-CN');
    expect(await store.verifyReview(edited), EditionStatus.present);
    File(edited).writeAsStringSync('changed');
    expect(await store.verifyReview(edited), EditionStatus.changed);
    expect(records.singleWhere((e) => e.outputPath == reviewed).edited, 0);
    for (final file in index.listSync().whereType<File>()) {
      final json = file.readAsStringSync();
      for (final secret in [
        'private-job-id',
        'private diagnostics',
        'private block',
        'Alas',
        '哭泣',
        '喜极而泣',
        'story.xhtml',
        'lockedGlossary',
      ]) {
        expect(json, isNot(contains(secret)));
      }
    }
  });

  test(
    'invalid entries are isolated and legacy history stays unverified',
    () async {
      index.createSync();
      File(path.join(index.path, 'invalid.json')).writeAsStringSync('{');
      File(
        path.join(index.path, 'unknown.json'),
      ).writeAsStringSync('{"version":4}');
      writeReviewBaselineFixture(output);
      final records = await store.load([
        job,
        job,
        job.copyWith(status: TranslationJobStatus.failed),
        job.copyWith(outputPath: '$output.exe'),
      ]);
      final legacy = records.single;
      expect(legacy.bilingual, isNull);
      expect(await legacy.status(verify: true), EditionStatus.unverified);
      expect(await store.load(), isEmpty);
      expect(await record(), isTrue);
      expect((await store.load([job])).single.legacy, isFalse);
      await expectLater(
        openEditionFile('$output.exe'),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test(
    'missing outputs and inaccessible catalogue cannot fail a translation',
    () async {
      expect(await record(), isFalse);
      File(index.path).writeAsStringSync('occupied');
      writeReviewBaselineFixture(output);
      expect(await record(), isFalse);
      expect(File(output).existsSync(), isTrue);
      expect(File(index.path).readAsStringSync(), 'occupied');
    },
  );

  testWidgets('editions fit a phone screen and filter by output name', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 730);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final editions = await tester.runAsync(() async {
      writeReviewBaselineFixture(output);
      await record();
      return store.load([
        job.copyWith(outputPath: path.join(temp.path, 'older.epub')),
      ]);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EditionsDialog(
            strings: AppStrings(UiLanguage.english),
            load: () async => editions!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('source.epub · 2'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'OLDER');
    await tester.pumpAndSettle();
    expect(find.text('source.epub · 1'), findsOneWidget);
    expect(find.textContaining('Unknown format'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'OLDER',
    );
    expect(find.text('source.epub · 1'), findsOneWidget);
  });

  test(
    'hasWindowsAlternateDataStream allows extended-length drive paths and blocks ADS',
    () {
      expect(hasWindowsAlternateDataStream(r'C:\books\a.epub'), isFalse);
      expect(hasWindowsAlternateDataStream(r'\\?\C:\books\a.epub'), isFalse);
      expect(hasWindowsAlternateDataStream(r'\\.\C:\books\a.epub'), isFalse);
      expect(
        hasWindowsAlternateDataStream(r'\\?\UNC\server\share\a.epub'),
        isFalse,
      );
      expect(hasWindowsAlternateDataStream(r'C:\books\a.epub:stream'), isTrue);
      expect(
        hasWindowsAlternateDataStream(r'\\?\C:\books\a.epub:stream'),
        isTrue,
      );
      expect(
        hasWindowsAlternateDataStream(r'\\?\UNC\server\share\a.epub:stream'),
        isTrue,
      );
    },
  );
}
