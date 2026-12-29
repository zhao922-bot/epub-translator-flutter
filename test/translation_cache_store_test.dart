import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/translation_cache_store.dart';
import 'package:epub_translator_flutter/shared/io/atomic_file_writer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

final int _envelopeBytes = 'epub-translation-cache-v1:sha256:'.length + 65;

void main() {
  group('incremental cache maintenance', () {
    late Directory root;
    late TranslationCacheStore store;
    late DateTime now;
    int scans = 0;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('incremental_cache_');
      now = DateTime(2026);
      scans = 0;
      store = TranslationCacheStore(
        cacheRoot: root,
        now: () => now,
        onMaintenanceScan: () async {
          scans++;
        },
      );
    });
    tearDown(() async {
      await store.waitForMaintenanceForTest();
      await root.delete(recursive: true);
    });

    test('UTF-8 writes preserve v1 bytes after a bucket disappears', () async {
      const key = 'abunicode';
      final file = File(path.join(root.path, 'blocks', 'ab', '$key.html'));
      store.suspendAutoMaintenanceForTest = true;
      await store.putBlockTranslation(key, 'old');
      await file.parent.delete(recursive: true);
      const html = '\uFEFF<p>渡口🛶\r\n&amp; é</p>';
      await store.putBlockTranslation(key, html);
      final digest = sha256.convert(utf8.encode(html));
      final expected = utf8.encode(
        'epub-translation-cache-v1:sha256:$digest\n$html',
      );
      expect(await file.readAsBytes(), expected);
      expect(store.estimatedCacheBytesForTest, expected.length);
      expect(await store.getBlockTranslation(key), html);
    });

    test('binary and text atomic writes share the same path gate', () async {
      final file = File(path.join(root.path, 'mixed'));
      await Future.wait([
        writeBytesAtomically(file, utf8.encode('original' * 8192)),
        writeFileAtomically(file, 'next'),
        writeBytesAtomically(file, utf8.encode('最后🌸')),
      ]);
      expect(await file.readAsString(), '最后🌸');
      expect(await root.list().length, 1);
    });

    test(
      'direct reads distinguish missing files from other IO errors',
      () async {
        expect(await store.getBlockTranslation('abmissing'), isNull);
        final file = File(path.join(root.path, 'blocks', 'ab', 'abkey.html'));
        await file.parent.create(recursive: true);
        await file.writeAsString('<p>cached</p>');
        expect(await store.getBlockTranslation('abkey'), '<p>cached</p>');
        await file.delete();
        expect(await store.getBlockTranslation('abkey'), isNull);
        await Directory(file.path).create();
        await expectLater(
          store.getBlockTranslation('abkey'),
          throwsA(isA<FileSystemException>()),
        );
      },
    );

    test('overwrites and parallel keys count bytes once', () async {
      final existing = File(path.join(root.path, 'blocks', 'ab', 'abkey.html'));
      await existing.parent.create(recursive: true);
      await existing.writeAsString('old' * 100);
      await store.putBlockTranslation('abkey', '你');
      await store.waitForMaintenanceForTest();
      expect(store.estimatedCacheBytesForTest, 3 + _envelopeBytes);
      await Future.wait([
        for (int i = 0; i < 20; i++) store.putBlockTranslation('ab$i', '你好'),
      ]);
      expect(store.estimatedCacheBytesForTest, 123 + 21 * _envelopeBytes);
      expect(scans, 1);
    });

    test('explicit maintenance passes share a serial queue', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      store = TranslationCacheStore(
        cacheRoot: root,
        onMaintenanceScan: () async {
          if (++scans == 1) {
            entered.complete();
            await release.future;
          }
        },
      );
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final first = store.pruneCacheDirectoryForTest(root);
      await entered.future;
      final second = store.pruneCacheDirectoryForTest(root);
      await Future<void>.delayed(Duration.zero);
      expect(scans, 1);
      release.complete();
      await Future.wait([first, second]);
      expect(scans, 2);
    });

    test('time threshold finds external entries', () async {
      await store.putBlockTranslation('abfirst', '你好');
      await store.waitForMaintenanceForTest();
      expect(
        store.estimatedCacheBytesForTest,
        utf8.encode('你好').length + _envelopeBytes,
      );
      for (int i = 0; i < 130; i++) {
        await store.putBlockTranslation('abfirst', 'x');
      }
      expect(scans, 1);
      expect(store.estimatedCacheBytesForTest, 1 + _envelopeBytes);
      final external = File(
        path.join(root.path, 'blocks', 'ab', 'external.html'),
      );
      await external.writeAsString('external');
      now = now.add(const Duration(minutes: 5));
      await store.putBlockTranslation('abfirst', 'x');
      await store.waitForMaintenanceForTest();
      expect(scans, 2);
      expect(store.estimatedCacheBytesForTest, 9 + _envelopeBytes);
    });

    test('capacity triggers oldest-first eviction', () async {
      store = TranslationCacheStore(
        cacheRoot: root,
        maxCacheBytes: ((20 + 2 * _envelopeBytes) / 0.9).ceil(),
        now: () => now,
        onMaintenanceScan: () async {
          scans++;
        },
      );
      await store.putBlockTranslation('abold', 'a' * 10);
      await store.waitForMaintenanceForTest();
      final oldest = File(path.join(root.path, 'blocks', 'ab', 'abold.html'));
      await oldest.setLastModified(
        DateTime.now().subtract(const Duration(hours: 1)),
      );
      await store.putBlockTranslation('abmid', 'b' * 10);
      expect(scans, 1);
      await store.putBlockTranslation('abnew', 'c' * 10);
      await store.waitForMaintenanceForTest();
      expect(scans, 2);
      expect(await store.getBlockTranslation('abold'), isNull);
      expect(await store.getBlockTranslation('abmid'), 'b' * 10);
      expect(await store.getBlockTranslation('abnew'), 'c' * 10);
      expect(store.estimatedCacheBytesForTest, 20 + 2 * _envelopeBytes);
    });

    test('blocked scans allow puts and protect replacements', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      store = TranslationCacheStore(
        cacheRoot: root,
        maxCacheBytes: 5,
        onMaintenanceScan: () async {
          scans++;
          if (scans == 1) {
            entered.complete();
            await release.future;
          }
        },
      );
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      await store.putBlockTranslation('abkey', 'old contents');
      await entered.future;
      // Keep the scan blocked until the writes finish. The test runner's
      // timeout catches a deadlock without timing the serialized disk writes.
      await Future.wait(
        List.generate(
          20,
          (i) => store.putBlockTranslation('abkey', '你' * (i + 1)),
        ),
      );
      await store.putBlockTranslation('abnew', 'z');
      expect(scans, 1, reason: 'in-flight maintenance requests are coalesced');
      release.complete();
      await store.waitForMaintenanceForTest();
      // The first pass protects concurrent replacements; its immediate
      // follow-up evicts the now-stable over-cap entries without another put.
      expect(scans, 2);
      expect(await store.getBlockTranslation('abkey'), isNull);
      expect(await store.getBlockTranslation('abnew'), isNull);
      expect(store.estimatedCacheBytesForTest, lessThanOrEqualTo(5));
    });

    test('maintenance failure is isolated; later maintenance runs', () async {
      store = TranslationCacheStore(
        cacheRoot: root,
        now: () => now,
        onMaintenanceScan: () async {
          if (++scans == 1) throw StateError('scan failure');
        },
      );
      await store.putBlockTranslation('abkey', 'saved');
      await store.waitForMaintenanceForTest();
      expect(await store.getBlockTranslation('abkey'), 'saved');
      now = now.add(const Duration(minutes: 5));
      await store.putBlockTranslation('abkey', 'replacement');
      await store.waitForMaintenanceForTest();
      expect(scans, 2);
      expect(store.estimatedCacheBytesForTest, 11 + _envelopeBytes);
    });
  });
  group('cleanStaleAtomicTempFiles', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('atomic_temp_cleanup_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'keeps fresh temp files, deletes ones older than 30 minutes',
      () async {
        final File fresh = File(path.join(tempDir.path, 'a.html.tmp.1'));
        final File old = File(path.join(tempDir.path, 'b.html.tmp.2'));
        final File regular = File(path.join(tempDir.path, 'c.html'));
        await fresh.writeAsString('fresh');
        await old.writeAsString('old');
        await regular.writeAsString('regular');
        // Simulate an orphan from a process killed 31 minutes ago.
        old.setLastModifiedSync(
          DateTime.now().subtract(const Duration(minutes: 31)),
        );

        await cleanStaleAtomicTempFiles(tempDir);

        expect(
          await fresh.exists(),
          isTrue,
          reason: 'a temp file owned by a possibly live write must survive',
        );
        expect(
          await old.exists(),
          isFalse,
          reason: 'a 31-minute-old orphan must be garbage-collected',
        );
        expect(await regular.exists(), isTrue);
      },
    );

    test('keeps a temp file just under the 30-minute threshold', () async {
      final File almostStale = File(path.join(tempDir.path, 'd.html.tmp.3'));
      await almostStale.writeAsString('almost');
      almostStale.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 29)),
      );

      await cleanStaleAtomicTempFiles(tempDir);

      expect(await almostStale.exists(), isTrue);
    });

    test('tolerates a missing directory', () async {
      await cleanStaleAtomicTempFiles(
        Directory(path.join(tempDir.path, 'does-not-exist')),
      );
    });
  });

  group('tempPathForAtomicWrite', () {
    test('generates unique names across rapid successive calls', () {
      final File target = File(path.join('some', 'dir', 'target.html'));
      final Set<String> names = <String>{
        for (int i = 0; i < 2000; i++) tempPathForAtomicWrite(target),
      };
      expect(names, hasLength(2000));
      for (final String name in names) {
        expect(name, contains('.tmp.'));
        expect(name, startsWith('${target.path}.tmp.'));
      }
    });
  });

  group('writeFileAtomically', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('atomic_race_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('concurrent same-target writes never produce torn content', () async {
      final File target = File(path.join(tempDir.path, 'target.html'));
      final List<String> payloads = List<String>.generate(
        100,
        (int i) => 'PAYLOAD_${i}_' * 64,
      );

      await Future.wait(<Future<void>>[
        for (final String payload in payloads)
          writeFileAtomically(target, payload),
      ]);

      // Every rename promotes a complete file, so the winner must be one
      // of the full payloads, never an interleaved mix.
      expect(payloads, contains(await target.readAsString()));
      final List<FileSystemEntity> leftovers = tempDir
          .listSync()
          .where((FileSystemEntity e) => e.path.contains('.tmp.'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('still commits content and cleans temp on the happy path', () async {
      final File target = File(path.join(tempDir.path, 'ok.html'));
      await writeFileAtomically(target, 'hello');
      expect(await target.readAsString(), 'hello');
      expect(
        tempDir.listSync().where((e) => e.path.contains('.tmp.')),
        isEmpty,
      );
    });
  });

  group('TranslationCacheStore.pruneCacheDirectoryForTest', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('cache_prune_');
    });

    tearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    Future<File> writeBlock(String name, int ageMinutes) async {
      final File file = File(path.join(root.path, 'blocks', 'ab', name));
      await file.parent.create(recursive: true);
      await file.writeAsString('x' * 10);
      file.setLastModifiedSync(
        DateTime.now().subtract(Duration(minutes: ageMinutes)),
      );
      return file;
    }

    Future<File> writeCheckpoint(String name, int ageMinutes) async {
      final File file = File(path.join(root.path, 'jobs', name));
      await file.parent.create(recursive: true);
      await file.writeAsString('{"checkpoint":true}');
      file.setLastModifiedSync(
        DateTime.now().subtract(Duration(minutes: ageMinutes)),
      );
      return file;
    }

    test(
      'never evicts jobs/ checkpoints, even when they are the oldest',
      () async {
        final File oldestBlock = await writeBlock('oldest.html', 120);
        final File midBlock = await writeBlock('mid.html', 60);
        final File newBlock = await writeBlock('new.html', 10);
        final File checkpoint = await writeCheckpoint('job1.json', 180);

        // 3 blocks x 10 bytes = 30 > 25 cap; target is 22, so only the oldest
        // block must go. The checkpoint is the oldest file overall but lives
        // under jobs/ and must survive.
        await TranslationCacheStore().pruneCacheDirectoryForTest(
          root,
          maxBytes: 25,
        );

        expect(await oldestBlock.exists(), isFalse);
        expect(await midBlock.exists(), isTrue);
        expect(await newBlock.exists(), isTrue);
        expect(
          await checkpoint.exists(),
          isTrue,
          reason: 'a resume checkpoint must never be evicted',
        );
      },
    );

    test('jobs/ bytes do not count toward the size cap', () async {
      final File block = await writeBlock('only.html', 5);
      final File checkpoint = await writeCheckpoint('job1.json', 120);
      await checkpoint.writeAsString('y' * 1000);

      // blocks total = 10 bytes < 20 cap; the 1000-byte checkpoint must not
      // trigger any eviction.
      await TranslationCacheStore().pruneCacheDirectoryForTest(
        root,
        maxBytes: 20,
      );

      expect(await block.exists(), isTrue);
      expect(await checkpoint.exists(), isTrue);
    });

    test(
      'sweeps orphan temps across unused shards before evicting blocks',
      () async {
        final block = await writeBlock('valid.html', 120);
        final stale = File(path.join(root.path, 'blocks', 'unused', 'x.tmp.1'));
        await stale.parent.create(recursive: true);
        await stale.writeAsString('x' * 1000);
        await stale.setLastModified(
          DateTime.now().subtract(const Duration(minutes: 31)),
        );
        final fresh = await writeBlock('fresh.html.tmp.2', 0);
        final jobTemp = await writeCheckpoint('job.json.tmp.3', 31);
        final store = TranslationCacheStore();
        await store.pruneCacheDirectoryForTest(root, maxBytes: 25);
        expect(await stale.exists(), isFalse);
        expect(await jobTemp.exists(), isFalse);
        expect(await block.exists(), isTrue);
        expect(await fresh.exists(), isTrue);
        // A later maintenance pass must sweep again, even without shard writes.
        await fresh.setLastModified(
          DateTime.now().subtract(const Duration(minutes: 31)),
        );
        await store.pruneCacheDirectoryForTest(root, maxBytes: 25);
        expect(await fresh.exists(), isFalse);
        expect(await block.exists(), isTrue);
      },
    );

    test('does nothing when blocks/ are under the cap', () async {
      final File block = await writeBlock('small.html', 5);
      final File checkpoint = await writeCheckpoint('job1.json', 5);

      await TranslationCacheStore().pruneCacheDirectoryForTest(
        root,
        maxBytes: 1024,
      );

      expect(await block.exists(), isTrue);
      expect(await checkpoint.exists(), isTrue);
    });
  });
  group('TranslationCacheStore.pruneJobCheckpointsForTest', () {
    late Directory root;
    late Directory jobsDir;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('job_checkpoints_');
      jobsDir = Directory(path.join(root.path, 'jobs'));
      await jobsDir.create(recursive: true);
    });

    tearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    Future<File> writeCheckpoint(String name, int ageMinutes) async {
      final File file = File(path.join(jobsDir.path, name));
      await file.writeAsString('{"job":"$name"}');
      file.setLastModifiedSync(
        DateTime.now().subtract(Duration(minutes: ageMinutes)),
      );
      return file;
    }

    test('prunes the oldest checkpoints beyond the cap', () async {
      final List<File> files = <File>[];
      for (int i = 0; i < 25; i++) {
        files.add(await writeCheckpoint('job$i.json', 25 - i));
      }

      await TranslationCacheStore().pruneJobCheckpointsForTest(
        jobsDir,
        maxCheckpoints: 20,
      );

      for (int i = 0; i < 5; i++) {
        expect(
          await files[i].exists(),
          isFalse,
          reason: 'the oldest checkpoints must be pruned',
        );
      }
      for (int i = 5; i < 25; i++) {
        expect(
          await files[i].exists(),
          isTrue,
          reason: 'the newest checkpoints must be kept',
        );
      }
    });

    test('does nothing when under the cap', () async {
      final File checkpoint = await writeCheckpoint('a.json', 10);

      await TranslationCacheStore().pruneJobCheckpointsForTest(
        jobsDir,
        maxCheckpoints: 20,
      );

      expect(await checkpoint.exists(), isTrue);
    });

    test('leaves non-json temp files alone', () async {
      final File temp = File(path.join(jobsDir.path, 'x.json.tmp.1'));
      await temp.writeAsString('tmp');
      temp.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 1)),
      );
      for (int i = 0; i < 21; i++) {
        await writeCheckpoint('job$i.json', 30 - i);
      }

      await TranslationCacheStore().pruneJobCheckpointsForTest(
        jobsDir,
        maxCheckpoints: 20,
      );

      expect(
        await temp.exists(),
        isTrue,
        reason: 'atomic temp files are reclaimed by the temp sweeper, not here',
      );
    });

    test('tolerates a missing directory', () async {
      await TranslationCacheStore().pruneJobCheckpointsForTest(
        Directory(path.join(jobsDir.path, 'does-not-exist')),
      );
    });
  });

  group('cache_index.json & background isolate scan', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('cache_index_');
    });

    tearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    test(
      'persists index on first scan and reuses hashes on cold start',
      () async {
        final File f1 = File(path.join(root.path, 'blocks', 'aa', 'aa1.html'));
        final File f2 = File(path.join(root.path, 'blocks', 'bb', 'bb2.html'));
        await f1.parent.create(recursive: true);
        await f2.parent.create(recursive: true);
        await f1.writeAsString('alpha payload');
        await f2.writeAsString('beta payload');

        final store1 = TranslationCacheStore(cacheRoot: root);
        await store1.pruneCacheDirectoryForTest(root);
        final stats1 = store1.lastScanStatsForTest!;
        expect(stats1.ranInBackgroundIsolate, isTrue);
        expect(stats1.totalEntries, 2);
        expect(stats1.hashedCount, 2);
        expect(stats1.indexReusedCount, 0);

        final File indexFile = File(path.join(root.path, 'cache_index.json'));
        expect(await indexFile.exists(), isTrue);
        // cache_index.json itself must never inflate cached block byte totals.
        expect(
          store1.estimatedCacheBytesForTest,
          await f1.length() + await f2.length(),
        );

        // Brand-new store on cold start must reuse persisted hashes cleanly.
        final store2 = TranslationCacheStore(cacheRoot: root);
        await store2.pruneCacheDirectoryForTest(root);
        final stats2 = store2.lastScanStatsForTest!;
        expect(stats2.ranInBackgroundIsolate, isTrue);
        expect(stats2.totalEntries, 2);
        expect(stats2.hashedCount, 0);
        expect(stats2.indexReusedCount, 2);

        // Mutating one file on disk invalidates only that entry in the index.
        await f2.writeAsString('beta payload updated!!');
        await f2.setLastModified(
          DateTime.now().add(const Duration(seconds: 2)),
        );
        final store3 = TranslationCacheStore(cacheRoot: root);
        await store3.pruneCacheDirectoryForTest(root);
        final stats3 = store3.lastScanStatsForTest!;
        expect(stats3.hashedCount, 1);
        expect(stats3.indexReusedCount, 1);
      },
    );

    test(
      'large cache files retain their SHA-256 across worker restarts',
      () async {
        final file = File(path.join(root.path, 'blocks', 'aa', 'large.html'));
        await file.parent.create(recursive: true);
        final bytes = utf8.encode('图文书' * 120000);
        await file.writeAsBytes(bytes);
        final first = TranslationCacheStore(cacheRoot: root);
        await first.pruneCacheDirectoryForTest(root);
        final index = File(path.join(root.path, 'cache_index.json'));
        final entry = jsonDecode(
          await index.readAsString(),
        )['entries']['blocks/aa/large.html'];
        expect(entry['d'], sha256.convert(bytes).toString());
        final reopened = TranslationCacheStore(cacheRoot: root);
        await reopened.pruneCacheDirectoryForTest(root);
        expect(reopened.lastScanStatsForTest!.indexReusedCount, 1);
        expect(reopened.lastScanStatsForTest!.hashedCount, 0);
      },
    );
    test(
      'rebuilds an invalid digest and reuses the rest of the index',
      () async {
        final good = File(path.join(root.path, 'blocks', 'aa', 'aa1.html'));
        final invalid = File(path.join(root.path, 'blocks', 'bb', 'bb2.html'));
        await good.parent.create(recursive: true);
        await invalid.parent.create(recursive: true);
        await good.writeAsString('valid entry');
        await invalid.writeAsString('entry with corrupt index metadata');
        await TranslationCacheStore(
          cacheRoot: root,
        ).pruneCacheDirectoryForTest(root);

        final index = File(path.join(root.path, 'cache_index.json'));
        final raw =
            jsonDecode(await index.readAsString()) as Map<String, dynamic>;
        final entries = raw['entries'] as Map<String, dynamic>;
        const invalidPath = 'blocks/bb/bb2.html';
        final invalidEntry = entries[invalidPath] as Map<String, dynamic>;
        final String validDigest = invalidEntry['d'] as String;
        invalidEntry['d'] = 'g' * 64;
        await index.writeAsString(jsonEncode(raw));

        final store = TranslationCacheStore(cacheRoot: root);
        await store.pruneCacheDirectoryForTest(root);
        expect(store.lastScanStatsForTest!.hashedCount, 1);
        expect(store.lastScanStatsForTest!.indexReusedCount, 1);
        expect(
          jsonDecode(await index.readAsString())['entries'][invalidPath]['d'],
          validDigest,
        );
      },
    );

    test('eviction removes evicted files from cache_index.json', () async {
      final File oldFile = File(
        path.join(root.path, 'blocks', 'aa', 'aaold.html'),
      );
      final File newFile = File(
        path.join(root.path, 'blocks', 'bb', 'bbnew.html'),
      );
      await oldFile.parent.create(recursive: true);
      await newFile.parent.create(recursive: true);
      await oldFile.writeAsString('a' * 20);
      await oldFile.setLastModified(
        DateTime.now().subtract(const Duration(hours: 1)),
      );
      await newFile.writeAsString('b' * 20);

      final store = TranslationCacheStore(cacheRoot: root, maxCacheBytes: 30);
      await store.pruneCacheDirectoryForTest(root, maxBytes: 30);
      expect(await oldFile.exists(), isFalse);
      expect(await newFile.exists(), isTrue);

      final indexJson =
          jsonDecode(
                await File(
                  path.join(root.path, 'cache_index.json'),
                ).readAsString(),
              )
              as Map<String, dynamic>;
      final entries = indexJson['entries'] as Map<String, dynamic>;
      expect(entries.keys, ['blocks/bb/bbnew.html']);
    });
  });
}
