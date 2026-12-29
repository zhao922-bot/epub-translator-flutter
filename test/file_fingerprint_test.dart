import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:epub_translator_flutter/shared/io/file_fingerprint.dart';
import 'package:epub_translator_flutter/shared/io/native_sha256.dart';
import 'package:flutter_test/flutter_test.dart';

/// A failing native provider cannot return a partial digest or reopen a path.
class _BrokenHash implements FileHash {
  _BrokenHash({this.failAtFinish = false});

  final bool failAtFinish;
  @override
  final buffer = Uint8List(FileFingerprint.chunkBytes);
  int chunks = 0;
  int disposed = 0;

  @override
  void add(int length) {
    chunks++;
    if (!failAtFinish && chunks == 2) throw const NativeHashFailure();
  }

  @override
  String finish() => throw const NativeHashFailure();

  @override
  void dispose() => disposed++;
}

void main() {
  late Directory temp;
  late File file;
  late RandomAccessFile handle;
  final bytes = Uint8List.fromList(
    List.generate(4 * 256 * 1024 + 31, (i) => (i * 113 + 29) & 255),
  );
  final reference = sha256.convert(bytes).toString();
  final platformHash =
      Platform.isWindows || (Platform.isAndroid && RustFileHash.available);

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('folio-file-hash');
    file = await File('${temp.path}/input.epub').writeAsBytes(bytes);
    handle = file.openSync();
  });
  tearDown(() async {
    await handle.close();
    await temp.delete(recursive: true);
  });

  for (final asyncRead in [false, true]) {
    group('streaming SHA-256 (async=$asyncRead)', () {
      Future<FileFingerprintResult> read(FileFingerprint reader) async {
        if (!asyncRead) return reader.readSync(handle);
        return reader.read(handle, checkCancelled: () {});
      }

      test(
        'real provider hashes full and partial chunks without modifying the handle',
        () async {
          final seen = <int>[];
          final reader = FileFingerprint(
            length: bytes.length,
            checkSize: (n) => expect(n, lessThanOrEqualTo(bytes.length)),
            onProgress: (n, total) {
              expect(total, bytes.length);
              seen.add(n);
            },
          );
          final result = await read(reader);
          expect(result.digest, reference);
          expect(result.bytesRead, bytes.length);
          expect(result.usedNative, platformHash);
          expect(seen, [262144, 524288, 786432, 1048576, 1048607]);
          expect(handle.positionSync(), bytes.length);
          handle.setPositionSync(10);
          expect(handle.readByteSync(), bytes[10]);
        },
      );
      for (final atEnd in [false, true]) {
        test(
          'restarts once from byte zero on native failure (finish=$atEnd)',
          () async {
            final native = _BrokenHash(failAtFinish: atEnd);
            final seen = <int>[];
            final guarded = <int>[];
            final result = await read(
              FileFingerprint(
                length: bytes.length,
                checkSize: guarded.add,
                onProgress: (n, _) => seen.add(n),
                accelerator: () => native,
              ),
            );
            expect(native.disposed, 1);
            expect(result.digest, reference);
            expect(result.bytesRead, bytes.length);
            expect(result.usedNative, isFalse);
            expect(seen, [262144, 524288, 786432, 1048576, 1048607]);
            expect(guarded.where((n) => n == 262144), hasLength(2));
          },
        );
      }

      test(
        'a size violation aborts immediately, without native retry',
        () async {
          final hash = _BrokenHash();
          await expectLater(
            read(
              FileFingerprint(
                length: bytes.length,
                accelerator: () => hash,
                checkSize: (_) => throw const FormatException('size limit'),
              ),
            ),
            throwsFormatException,
          );
          expect(hash.disposed, 1);
          expect(hash.chunks, 0);
          expect(handle.positionSync(), 262144);
        },
      );
    });
  }

  test('cancellation aborts a native stream before another read', () async {
    final hash = _BrokenHash();
    var cancelled = false;
    final reader = FileFingerprint(
      length: bytes.length,
      checkSize: (_) {},
      onProgress: (_, _) => cancelled = true,
      accelerator: () => hash,
    );
    await expectLater(
      reader.read(
        handle,
        checkCancelled: () {
          if (cancelled) throw StateError('cancel');
        },
      ),
      throwsStateError,
    );
    expect(hash.chunks, 1);
    expect(hash.disposed, 1);
    expect(handle.positionSync(), 262144);
  });

  test('unavailable provider falls back to the complete Dart digest', () {
    final reader = FileFingerprint(
      length: bytes.length,
      checkSize: (_) {},
      accelerator: () => throw const NativeHashFailure(),
    );
    expect(reader.readSync(handle).digest, reference);
  });

  test(
    'size threshold selects an available platform provider for large files',
    () {
      for (final n in [
        0,
        1,
        31,
        262143,
        262144,
        262145,
        1048575,
        1048576,
        bytes.length,
      ]) {
        final input = Uint8List.sublistView(bytes, 0, n);
        final other = File('${temp.path}/sized.epub')..writeAsBytesSync(input);
        final opened = other.openSync();
        try {
          final result = FileFingerprint(
            length: n,
            checkSize: (_) {},
          ).readSync(opened);
          expect(
            result.digest,
            sha256.convert(input).toString(),
            reason: 'size $n',
          );
          expect(result.bytesRead, n);
          expect(
            result.usedNative,
            platformHash && n >= 1048576,
            reason: 'size $n',
          );
        } finally {
          opened.closeSync();
        }
      }
    },
  );
}
