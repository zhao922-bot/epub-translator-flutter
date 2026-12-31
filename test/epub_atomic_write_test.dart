import 'dart:io';
import 'dart:convert';
import 'dart:async';

import 'package:archive/archive.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub_output_recovery.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub_isolate_worker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:epub_translator_flutter/shared/io/output_file_lock.dart';

void main() {
  group('atomic EPUB write', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('epub_atomic_write_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    for (final suffix in [
      '',
      '.quality.json',
      '.quality.json.bin',
      '.diagnostics.json',
    ]) {
      test('a late edition or report reserves its name: "$suffix"', () async {
        final output = File(path.join(tempDir.path, 'same.epub'));
        final prior = File('${output.path}$suffix');
        await prior.writeAsString('PRIOR');
        final temp = File('${output.path}.tmp.new');
        await temp.writeAsString('NEW');
        late String spare;
        try {
          await EpubOutputRecovery.commitTempFile(
            temp,
            output,
            requireNewOutput: true,
          );
          fail('Conflicting output was accepted.');
        } on OutputFileRecoveryException catch (error) {
          spare = error.tempFilePath;
        }
        expect(await prior.readAsString(), 'PRIOR');
        expect(await output.exists(), suffix.isEmpty);
        expect(await File(spare).readAsString(), 'NEW');
      });
    }
    test(
      'two translators racing for one name preserve both payloads',
      () async {
        final output = File(path.join(tempDir.path, 'same.epub'));
        Future<File> commit(String text) async {
          final temp = File('${output.path}.tmp.$text');
          await temp.writeAsString(text);
          try {
            expect(
              await EpubOutputRecovery.commitTempFile(
                temp,
                output,
                requireNewOutput: true,
              ),
              isTrue,
            );
            return output;
          } on OutputFileRecoveryException catch (error) {
            return File(error.tempFilePath);
          }
        }

        final files = await Future.wait([commit('A'), commit('B')]);
        expect(files.where((file) => file.path == output.path), hasLength(1));
        expect(await Future.wait(files.map((file) => file.readAsString())), [
          'A',
          'B',
        ]);
      },
    );
    test(
      'cancelled competing process cannot restore A backup over A output',
      () async {
        final output = File(path.join(tempDir.path, 'race.epub'));
        final temp = File('${output.path}.tmp.B');
        await output.writeAsString('OLD');
        await temp.writeAsString('B');
        final dart = path.join(
          path.dirname(Platform.resolvedExecutable),
          '..',
          '..',
          '..',
          'dart-sdk',
          'bin',
          Platform.isWindows ? 'dart.exe' : 'dart',
        );
        final process = await Process.start(dart, [
          'test/fixtures/output_lock_process.dart',
          output.path,
        ]);
        addTearDown(() => process.kill());
        final errors = process.stderr.transform(utf8.decoder).join();
        expect(
          await process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first,
          'backup-moved',
        );
        var finished = false;
        var cancelled = false;
        final competing =
            EpubIsolateWorker.commitTempFile(
              temp,
              output,
              shouldCommit: () => !cancelled,
            ).then((value) {
              finished = true;
              return value;
            });
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(finished, isFalse);
        expect(await output.exists(), isFalse);
        expect(await File('${output.path}.bak.process').readAsString(), 'OLD');
        cancelled = true;
        expect(await competing.timeout(const Duration(seconds: 2)), isFalse);
        expect(await temp.exists(), isFalse);
        expect(await output.exists(), isFalse);
        final timeoutTemp = File('${output.path}.tmp.timeout');
        await timeoutTemp.writeAsString('timeout');
        await expectLater(
          EpubIsolateWorker.commitTempFile(
            timeoutTemp,
            output,
            lockTimeout: const Duration(milliseconds: 200),
          ),
          throwsA(isA<TimeoutException>()),
        );
        expect(await timeoutTemp.exists(), isFalse);
        expect(await File('${output.path}.bak.process').readAsString(), 'OLD');
        process.stdin.writeln('commit');
        await process.stdin.flush();
        expect(await process.exitCode, 0, reason: await errors);
        expect(await competing, isFalse);
        expect(await output.readAsString(), 'A_COMMITTED');
      },
    );

    test('process lock release lets retry commit successfully', () async {
      final output = File(path.join(tempDir.path, 'release.epub'));
      final temp = File('${output.path}.tmp.B');
      await output.writeAsString('OLD');
      await temp.writeAsString('B');
      final dart = path.join(
        path.dirname(Platform.resolvedExecutable),
        '..',
        '..',
        '..',
        'dart-sdk',
        'bin',
        Platform.isWindows ? 'dart.exe' : 'dart',
      );
      final process = await Process.start(dart, [
        'test/fixtures/output_lock_process.dart',
        output.path,
      ]);
      addTearDown(() => process.kill());
      final errors = process.stderr.transform(utf8.decoder).join();
      expect(
        await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first,
        'backup-moved',
      );
      var finished = false;
      final commit = EpubIsolateWorker.commitTempFile(temp, output).then((
        value,
      ) {
        finished = true;
        return value;
      });
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(finished, isFalse);
      process.stdin.writeln('release');
      await process.stdin.flush();
      expect(await process.exitCode, 0, reason: await errors);
      expect(await commit.timeout(const Duration(seconds: 2)), isTrue);
      expect(await output.readAsString(), 'B');
      expect(await temp.exists(), isFalse);
    });

    test(
      'queued cancellation keeps successors behind owner; timeout cleans temp',
      () async {
        final output = File(path.join(tempDir.path, 'queue.epub'));
        final entered = Completer<void>();
        final release = Completer<void>();
        final owner = OutputFileLock.run(output, () async {
          entered.complete();
          await release.future;
        });
        await entered.future;
        var cancelled = false;
        final cancelledTemp = File('${output.path}.tmp.cancel');
        await cancelledTemp.writeAsString('cancel');
        final waiter = EpubIsolateWorker.commitTempFile(
          cancelledTemp,
          output,
          shouldCommit: () => !cancelled,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        cancelled = true;
        expect(await waiter.timeout(const Duration(seconds: 2)), isFalse);
        expect(await cancelledTemp.exists(), isFalse);
        final timeoutTemp = File('${output.path}.tmp.timeout');
        await timeoutTemp.writeAsString('timeout');
        await expectLater(
          EpubIsolateWorker.commitTempFile(
            timeoutTemp,
            output,
            lockTimeout: const Duration(milliseconds: 100),
          ),
          throwsA(isA<TimeoutException>()),
        );
        expect(await timeoutTemp.exists(), isFalse);
        var successorEntered = false;
        final successor = OutputFileLock.run(output, () async {
          successorEntered = true;
        });
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(successorEntered, isFalse);
        release.complete();
        await owner;
        await successor;
        expect(successorEntered, isTrue);
      },
    );

    test(
      'same-isolate competing cancellation preserves successful output',
      () async {
        final output = File(path.join(tempDir.path, 'local.epub'));
        final a = File('${output.path}.tmp.A');
        final b = File('${output.path}.tmp.B');
        await output.writeAsString('OLD');
        await a.writeAsString('A');
        await b.writeAsString('B');
        final results = await Future.wait([
          EpubIsolateWorker.commitTempFile(a, output),
          EpubIsolateWorker.commitTempFile(
            b,
            output,
            shouldCommit: () => false,
          ),
        ]);
        expect(results, [true, false]);
        expect(await output.readAsString(), 'A');
      },
    );

    test(
      'writes via temp file and replaces without corrupting existing output',
      () async {
        final File input = File(path.join(tempDir.path, 'book.epub'));
        final File output = File(path.join(tempDir.path, 'book_out.epub'));
        await _writeMinimalEpub(input, body: 'original');
        await output.writeAsString('EXISTING_OUTPUT_MARKER', flush: true);

        final bool committed = await EpubIsolateWorker.writeTranslatedEpub(
          inputPath: input.path,
          outputFilePath: output.path,
          translatedHtmlByPath: const <String, String>{
            'OEBPS/chapter.xhtml':
                '<?xml version="1.0"?><html><body><p>translated</p></body></html>',
          },
        );

        expect(committed, isTrue);
        expect(await output.exists(), isTrue);
        final List<int> bytes = await output.readAsBytes();
        expect(
          String.fromCharCodes(bytes),
          isNot(contains('EXISTING_OUTPUT_MARKER')),
        );
        // No leftover temp files in the output directory.
        final List<FileSystemEntity> leftovers = tempDir
            .listSync()
            .where(
              (FileSystemEntity entity) =>
                  entity.path.contains('.tmp.') ||
                  entity.path.contains('.bak.'),
            )
            .toList();
        expect(leftovers, isEmpty);

        final Map<String, List<int>> files =
            await EpubIsolateWorker.loadArchiveFiles(output.path);
        expect(utf8Body(files['OEBPS/chapter.xhtml']!), contains('translated'));
      },
    );

    test(
      'refusing commit deletes temp and leaves existing final file intact',
      () async {
        final File input = File(path.join(tempDir.path, 'book.epub'));
        final File output = File(path.join(tempDir.path, 'book_out.epub'));
        await _writeMinimalEpub(input, body: 'original');
        const String existing = 'PREVIOUS_GOOD_EPUB_BYTES';
        await output.writeAsString(existing, flush: true);

        final bool committed = await EpubIsolateWorker.writeTranslatedEpub(
          inputPath: input.path,
          outputFilePath: output.path,
          translatedHtmlByPath: const <String, String>{
            'OEBPS/chapter.xhtml':
                '<?xml version="1.0"?><html><body><p>new</p></body></html>',
          },
          shouldCommit: () => false,
        );

        expect(committed, isFalse);
        expect(await output.readAsString(), existing);
        final List<FileSystemEntity> leftovers = tempDir
            .listSync()
            .where((FileSystemEntity entity) => entity.path.contains('.tmp.'))
            .toList();
        expect(leftovers, isEmpty);
      },
    );

    test(
      'commitTempFileSync restores backup if promotion fails path is isolated',
      () {
        final File finalFile = File(path.join(tempDir.path, 'final.epub'));
        final File tempFile = File(path.join(tempDir.path, 'final.epub.tmp.1'));
        finalFile.writeAsStringSync('OLD');
        tempFile.writeAsStringSync('NEW');

        EpubIsolateWorker.commitTempFileSyncForTest(tempFile, finalFile);

        expect(finalFile.readAsStringSync(), 'NEW');
        expect(tempFile.existsSync(), isFalse);
      },
    );

    test(
      'abort after backup move restores old final and cleans temp/bak',
      () async {
        final File finalFile = File(path.join(tempDir.path, 'final.epub'));
        final File tempFile = File(
          path.join(tempDir.path, 'final.epub.tmp.race'),
        );
        const String oldContent = 'OLD_FINAL_CONTENT';
        await finalFile.writeAsString(oldContent, flush: true);
        await tempFile.writeAsString('NEW_TEMP_CONTENT', flush: true);

        // 1st check (before backup): true
        // 2nd check (after backup, before promote): false
        int checks = 0;
        final bool committed = await EpubIsolateWorker.commitTempFile(
          tempFile,
          finalFile,
          shouldCommit: () {
            checks += 1;
            return checks <= 1;
          },
        );

        expect(committed, isFalse);
        expect(checks, 2);
        expect(await finalFile.readAsString(), oldContent);
        expect(await tempFile.exists(), isFalse);
        final List<FileSystemEntity> leftovers = tempDir
            .listSync()
            .where(
              (FileSystemEntity entity) =>
                  entity.path.contains('.tmp.') ||
                  entity.path.contains('.bak.'),
            )
            .toList();
        expect(leftovers, isEmpty);
      },
    );

    test(
      'writeTranslatedEpub aborts after backup when later shouldCommit is false',
      () async {
        final File input = File(path.join(tempDir.path, 'book.epub'));
        final File output = File(path.join(tempDir.path, 'book_out.epub'));
        await _writeMinimalEpub(input, body: 'original');
        const String existing = 'PREVIOUS_GOOD_BYTES';
        await output.writeAsString(existing, flush: true);

        // Three shouldCommit gates, all true except the last: before commit
        // preparation, during message handling inside the isolate, and the
        // outer commit check just before the backup move (false) — the
        // commit aborts with the previous good output untouched.
        int checks = 0;
        final bool committed = await EpubIsolateWorker.writeTranslatedEpub(
          inputPath: input.path,
          outputFilePath: output.path,
          translatedHtmlByPath: const <String, String>{
            'OEBPS/chapter.xhtml':
                '<?xml version="1.0"?><html><body><p>new</p></body></html>',
          },
          shouldCommit: () {
            checks += 1;
            return checks <= 2;
          },
        );

        expect(committed, isFalse);
        expect(checks, 3);
        expect(await output.readAsString(), existing);
        final List<FileSystemEntity> leftovers = tempDir
            .listSync()
            .where(
              (FileSystemEntity entity) =>
                  entity.path.contains('.tmp.') ||
                  entity.path.contains('.bak.'),
            )
            .toList();
        expect(leftovers, isEmpty);
      },
    );
    test(
      'reclaims a stale .bak backup left by an interrupted commit',
      () async {
        final File finalFile = File(path.join(tempDir.path, 'final.epub'));
        final File tempFile = File(path.join(tempDir.path, 'final.epub.tmp.1'));
        // Simulate a crash between moving the original aside and promoting
        // the temp file: the final is missing but a .bak.* backup survived.
        final File staleBackup = File('${finalFile.path}.bak.123456789');
        await staleBackup.writeAsString('OLD_BACKUP_CONTENT', flush: true);
        await tempFile.writeAsString('NEW_TEMP_CONTENT', flush: true);

        final bool committed = await EpubIsolateWorker.commitTempFile(
          tempFile,
          finalFile,
        );

        expect(committed, isTrue);
        // The backup was restored first, then the normal commit promoted
        // the temp file over it.
        expect(await finalFile.readAsString(), 'NEW_TEMP_CONTENT');
        expect(await tempFile.exists(), isFalse);
        final List<FileSystemEntity> bakLeftovers = tempDir
            .listSync()
            .where((FileSystemEntity entity) => entity.path.contains('.bak.'))
            .toList();
        expect(bakLeftovers, isEmpty);
      },
    );

    test('failed stale-backup restore leaves the backup in place', () async {
      // finalFile.path is an existing directory: File.exists() reports
      // false for it, so _reclaimStaleBackups attempts a restore, but the
      // rename onto a directory fails.
      final Directory dirAsFinal = Directory(
        path.join(tempDir.path, 'final.epub'),
      );
      await dirAsFinal.create();
      final File finalFile = File(dirAsFinal.path);
      final File olderBackup = File('${finalFile.path}.bak.111');
      final File newestBackup = File('${finalFile.path}.bak.999');
      await olderBackup.writeAsString('OLDER', flush: true);
      await newestBackup.writeAsString('NEWEST', flush: true);
      final File tempFile = File(path.join(tempDir.path, 'final.epub.tmp.1'));
      await tempFile.writeAsString('NEW_TEMP_CONTENT', flush: true);

      // The commit itself also fails (rename onto a directory), which is
      // fine: this test only cares about backup preservation.
      await expectLater(
        EpubIsolateWorker.commitTempFile(tempFile, finalFile),
        throwsA(isA<FileSystemException>()),
      );

      // The failed restore must not delete the only surviving copy.
      expect(await newestBackup.exists(), isTrue);
      expect(await newestBackup.readAsString(), 'NEWEST');
      // Older stale backups are still cleaned up.
      expect(await olderBackup.exists(), isFalse);
    });

    test(
      'non-lock commit failure deletes the temp file and rethrows',
      () async {
        final Directory dirAsFinal = Directory(
          path.join(tempDir.path, 'dir_as_final'),
        );
        await dirAsFinal.create();
        final File tempFile = File(path.join(tempDir.path, 'final.epub.tmp.1'));
        await tempFile.writeAsString('NEW_TEMP_CONTENT', flush: true);

        // Renaming a file onto an existing directory throws
        // FileSystemException (EISDIR on Linux) — a non-lock failure, so
        // the old behavior (delete temp, rethrow as-is) must hold.
        Object? caught;
        try {
          await EpubIsolateWorker.commitTempFile(
            tempFile,
            File(dirAsFinal.path),
          );
        } catch (e) {
          caught = e;
        }
        expect(caught, isA<FileSystemException>());
        expect(caught is OutputFileLockedException, isFalse);
        expect(await tempFile.exists(), isFalse);
      },
    );

    test('isFileLockError recognizes Windows sharing violations', () {
      expect(
        EpubIsolateWorker.isFileLockError(
          FileSystemException('rename failed', 'a', OSError('x', 32)),
        ),
        isTrue,
      );
      expect(
        EpubIsolateWorker.isFileLockError(
          FileSystemException('rename failed', 'a', OSError('x', 33)),
        ),
        isTrue,
      );
      expect(
        EpubIsolateWorker.isFileLockError(
          FileSystemException(
            'Cannot rename file to "b" (The process cannot access the file '
                'because it is being used by another process.)',
            'a',
          ),
        ),
        isTrue,
      );
      // Other filesystem failures are not locks: access denied...
      expect(
        EpubIsolateWorker.isFileLockError(
          FileSystemException('rename failed', 'a', OSError('x', 5)),
        ),
        isFalse,
      );
      // ...and neither is a generic I/O error.
      expect(
        EpubIsolateWorker.isFileLockError(
          FileSystemException('No space left on device', 'a'),
        ),
        isFalse,
      );
      // A file whose own name contains the lock phrase must not be
      // misclassified: the path is stripped before matching.
      expect(
        EpubIsolateWorker.isFileLockError(
          FileSystemException(
            'Cannot rename file to "C:\\out\\being used by another process.epub" (Access is denied.)',
            'C:\\out\\being used by another process.epub',
            OSError('x', 5),
          ),
        ),
        isFalse,
      );
    });

    test(
      'OutputFileLockedException carries the localized message and temp path',
      () {
        const String message = '文件被占用';
        const String tempPath = '/tmp/book.epub.tmp.1';
        final OutputFileLockedException error = OutputFileLockedException(
          message,
          tempPath,
        );
        expect(error.toString(), message);
        expect(error.tempFilePath, tempPath);
      },
    );
  });
}

String utf8Body(List<int> bytes) => String.fromCharCodes(bytes);

Future<void> _writeMinimalEpub(File file, {required String body}) async {
  final Archive archive = Archive();
  final List<int> mimetype = 'application/epub+zip'.codeUnits;
  archive.add(ArchiveFile.noCompress('mimetype', mimetype.length, mimetype));
  final String container = '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';
  archive.add(ArchiveFile.bytes('META-INF/container.xml', container.codeUnits));
  final String opf = '''<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Test</dc:title>
    <dc:identifier id="id">test-id</dc:identifier>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="c1" href="chapter.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="c1"/>
  </spine>
</package>''';
  archive.add(ArchiveFile.bytes('OEBPS/content.opf', opf.codeUnits));
  final String chapter =
      '<?xml version="1.0"?><html><body><p>$body</p></body></html>';
  archive.add(ArchiveFile.bytes('OEBPS/chapter.xhtml', chapter.codeUnits));
  final List<int> bytes = ZipEncoder().encodeBytes(archive);
  await file.writeAsBytes(bytes, flush: true);
}
