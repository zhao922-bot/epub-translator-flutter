import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';

import 'file_hash.dart';
import 'native_sha256.dart';

export 'file_hash.dart';

part 'windows_file_hash.dart';

typedef FileFingerprintResult = ({
  int bytesRead,
  String digest,
  bool usedNative,
});

/// Hash a just-opened file, leaving it open for ZIP decoding. The guard is
/// checked after every read because the file can grow after length() returns.
class FileFingerprint {
  const FileFingerprint({
    required this.length,
    required this.checkSize,
    this.onProgress,
    this.accelerator,
  });

  static const chunkBytes = FileHash.chunkBytes;
  static bool canAccelerate(int length) =>
      length >= 1024 * 1024 &&
      (Platform.isWindows || (Platform.isAndroid && RustFileHash.available));

  /// Whole-file checks that don't decode a ZIP (e.g. verifying an edition).
  /// ZIP readers supply their own open handle and compressed-size guard.
  static Future<String> digestFile(
    File file, {
    void Function()? checkCancelled,
  }) async {
    checkCancelled?.call();
    final handle = await file.open();
    try {
      checkCancelled?.call();
      final reader = FileFingerprint(
        length: await handle.length(),
        checkSize: (_) {},
      );
      final result = await reader.read(
        handle,
        checkCancelled: checkCancelled ?? () {},
      );
      return result.digest;
    } finally {
      await handle.close();
    }
  }

  final int length;
  final void Function(int) checkSize;
  final void Function(int, int)? onProgress;
  final FileHash Function()? accelerator;

  FileHash _start() {
    var create = accelerator;
    if (create == null && canAccelerate(length)) {
      create = Platform.isWindows ? _WindowsFileHash.open : RustFileHash.open;
    }
    if (create != null) {
      try {
        return create();
      } on NativeHashFailure {
        // Either native provider may be unavailable.
      }
    }
    return _DartHash();
  }

  FileFingerprintResult readSync(RandomAccessFile file) {
    final scan = _FingerprintScan(this);
    try {
      while (true) {
        try {
          while (scan.accept(file.readIntoSync(scan.buffer))) {}
          return scan.finish();
        } on NativeHashFailure {
          scan.restartInDart();
          file.setPositionSync(0);
        }
      }
    } finally {
      scan.dispose();
    }
  }

  Future<FileFingerprintResult> read(
    RandomAccessFile file, {
    required void Function() checkCancelled,
  }) async {
    final scan = _FingerprintScan(this);
    try {
      while (true) {
        try {
          int chunks = 0;
          while (true) {
            checkCancelled();
            if (!scan.accept(await file.readInto(scan.buffer))) break;
            if (++chunks % 4 == 0) await Future<void>.delayed(Duration.zero);
          }
          checkCancelled();
          return scan.finish();
        } on NativeHashFailure {
          checkCancelled();
          scan.restartInDart();
          await file.setPosition(0);
        }
      }
    } finally {
      scan.dispose();
    }
  }
}

class _FingerprintScan {
  _FingerprintScan(this.reader) : _hash = reader._start();

  final FileFingerprint reader;
  FileHash _hash;
  int _total = 0;
  int _reported = 0;

  Uint8List get buffer => _hash.buffer;

  bool accept(int count) {
    if (count == 0) return false;
    _total += count;
    reader.checkSize(_total);
    _hash.add(count);
    if (_total > _reported) {
      _reported = _total;
      reader.onProgress?.call(_total, reader.length);
    }
    return true;
  }

  // A provider failure invalidates the entire partial digest. Rewind the
  // same descriptor once, enforcing limits again without replaying progress.
  void restartInDart() {
    if (_hash is _DartHash) throw const NativeHashFailure();
    _hash.dispose();
    _hash = _DartHash();
    _total = 0;
  }

  FileFingerprintResult finish() => (
    bytesRead: _total,
    digest: _hash.finish(),
    usedNative: _hash is _WindowsFileHash || _hash is RustFileHash,
  );

  void dispose() => _hash.dispose();
}

class _DartHash implements FileHash {
  @override
  final buffer = Uint8List(FileFingerprint.chunkBytes);
  final _output = _DigestSink();
  late final ByteConversionSink _input = sha256.startChunkedConversion(_output);

  @override
  void add(int length) => _input.add(
    length == buffer.length ? buffer : Uint8List.sublistView(buffer, 0, length),
  );

  @override
  String finish() {
    _input.close();
    return _output.value.toString();
  }

  @override
  void dispose() => _output.close();
}

class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
