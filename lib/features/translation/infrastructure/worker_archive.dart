part of 'epub_isolate_worker.dart';

OpenedEpubArchive _openEpubArchive(
  String inputPath,
  String? expectedFingerprint,
) {
  return openStreamingEpubArchiveSync(
    inputPath: inputPath,
    expectedSourceFingerprint: expectedFingerprint,
    onFingerprintMismatch: checkEpubSourceHash,
    isFileLockError: EpubOutputRecovery.isFileLockError,
  );
}

({Map<String, Uint8List> files, String fingerprint}) _loadArchiveSnapshotSync(
  String inputPath,
) {
  final OpenedEpubArchive opened = _openEpubArchive(inputPath, null);
  try {
    final Archive archive = opened.archive;
    final Map<String, Uint8List> files = <String, Uint8List>{};
    int totalInflatedBytes = 0;
    for (final ArchiveFile file in archive) {
      if (!file.isFile) {
        continue;
      }
      final int remainingBudget =
          _kMaxEpubUncompressedBytes - totalInflatedBytes;
      final List<int> content = _fileBytes(
        file,
        inputPath: inputPath,
        limitBytesOverride: remainingBudget < 0 ? 0 : remainingBudget,
      );
      final Uint8List inflated =
          content is Uint8List &&
              content.offsetInBytes == 0 &&
              content.buffer.lengthInBytes == content.length
          ? content
          : Uint8List.fromList(content);
      totalInflatedBytes += inflated.length;
      if (totalInflatedBytes > _kMaxEpubUncompressedBytes) {
        throw EpubDecompressionLimitException(
          inputPath: inputPath,
          compressedBytes: opened.compressedBytes,
          uncompressedBytes: totalInflatedBytes,
          limitBytes: _kMaxEpubUncompressedBytes,
        );
      }
      files[file.name] = inflated;
    }
    return (files: files, fingerprint: opened.fingerprint);
  } finally {
    opened.closeSync();
  }
}

const int _kMaxEpubUncompressedBytes = kMaxEpubUncompressedBytes;

/// Inflates [file]'s content, guarding against zip-bomb entries that lie
/// about their header-declared size.
///
/// The preflight ([checkArchiveLimitsForTest]) only accumulates the
/// header-declared [ArchiveFile.size], so a malicious entry can declare a
/// tiny size while inflating to gigabytes and sail through it. Lazily
/// decoded entries (whose [ArchiveFile.rawContent] is a [ZipFile]) are
/// therefore inflated through [_GuardedInflateStream], which counts the
/// ACTUAL decompressed bytes as they arrive and throws
/// [EpubDecompressionLimitException] the moment the cap is exceeded — the
/// inflate aborts mid-stream instead of materializing the payload first.
/// Already-materialized entries (built in memory by the repacker) hold no
/// attacker-controlled bytes and take the direct path. Like the old
/// `rawContent.getStream()` shape, this never memoizes into
/// [ArchiveFile.content], so [ArchiveFile.isCompressed] stays intact for
/// the repacker's compressed pass-through.
List<int> _fileBytes(
  ArchiveFile file, {
  String inputPath = '',
  Map<ArchiveFile, List<int>>? bytesCache,
  void Function(ArchiveFile file, List<int> inserted)? onCacheInsert,
  // Test-only: shrinks the per-entry inflate cap (P2-#14) so the guard is
  // exercisable without a 512 MiB bomb.
  int? limitBytesOverride,
}) {
  final FileContent? raw = file.rawContent;
  if (raw is ZipFile) {
    // P-#44: callers that inflate the same entry twice in a row (CRC
    // verification followed by the repair path) share one cache so the
    // second call reuses the first call's bytes instead of inflating
    // again. The cache is caller-owned and never escapes the operation,
    // and nothing is memoized into ArchiveFile.content, so
    // ArchiveFile.isCompressed stays intact for the repacker.
    final int limit = limitBytesOverride ?? _kMaxEpubUncompressedBytes;
    if (bytesCache != null) {
      return bytesCache.putIfAbsent(file, () {
        final List<int> bytes = _inflateZipFileGuarded(
          inputPath: inputPath,
          file: file,
          zipFile: raw,
          limitBytes: limit,
        );
        onCacheInsert?.call(file, bytes);
        return bytes;
      });
    }
    return _inflateZipFileGuarded(
      inputPath: inputPath,
      file: file,
      zipFile: raw,
      limitBytes: limit,
    );
  }
  final Object content = file.content;
  if (content is Uint8List) {
    return content;
  }
  if (content is List<int>) {
    return content;
  }
  if (content is String) {
    return utf8.encode(content);
  }
  return <int>[];
}

Uint8List _inflateZipFileGuarded({
  required String inputPath,
  required ArchiveFile file,
  required ZipFile zipFile,
  required int limitBytes,
}) {
  // getStream(decompress: false) returns the raw payload stream, decrypting
  // first when needed (mirroring ZipFile.decompress). The stream position
  // is restored in finally: ZipFile.decompress does not restore it when the
  // output throws, and our guard aborts mid-inflate by throwing — without
  // this, a guarded entry would be left at EOS for any later use.
  final InputStream compressed = zipFile.getStream(decompress: false);
  final int savePos = compressed.position;
  try {
    if (zipFile.compressionMethod == CompressionType.deflate) {
      final output = _GuardedInflateStream(
        inputPath: inputPath,
        entryName: file.name,
        compressedBytes: zipFile.compressedSize,
        limitBytes: limitBytes,
      );
      _decodeRawInflateChunked(compressed, output);
      return output.getBytes();
    }
    if (zipFile.compressionMethod == CompressionType.bzip2) {
      final output = _GuardedInflateStream(
        inputPath: inputPath,
        entryName: file.name,
        compressedBytes: zipFile.compressedSize,
        limitBytes: limitBytes,
      );
      // BZip2Decoder.decodeStream writes to the output incrementally
      // (byte by byte), so the guard aborts mid-stream here without help.
      BZip2Decoder().decodeStream(compressed, output);
      return output.getBytes();
    }
    // Stored (uncompressed) entries need no inflate work: bound the
    // payload and hand back the source bytes directly instead of copying
    // them through the guard stream's growable buffer (P-#43). The
    // returned view aliases the decoded archive buffer; callers never
    // mutate it.
    if (compressed.length > limitBytes) {
      throw EpubDecompressionLimitException(
        inputPath: '$inputPath!${file.name}',
        compressedBytes: zipFile.compressedSize,
        uncompressedBytes: compressed.length,
        limitBytes: limitBytes,
      );
    }
    return compressed.toUint8List();
  } finally {
    compressed.setPosition(savePos);
  }
}

/// Incrementally inflates raw deflate data, feeding the guard stream chunk
/// by chunk as the native decoder emits them.
///
/// P1-#1: `ZLibDecoder().decodeStream` cannot back the guard — its io
/// implementation funnels the whole decompressed payload through a
/// `ChunkedConversionSink.withCallback` that only fires on close, so the
/// full payload materializes before the guard ever sees a byte. Driving
/// the chunked conversion manually lets the guard count actual output
/// bytes per chunk and abort mid-stream the moment the cap is exceeded.
void _decodeRawInflateChunked(
  InputStream compressed,
  _GuardedInflateStream output,
) {
  final Sink<List<int>> inSink = ZLibCodec(
    raw: true,
  ).decoder.startChunkedConversion(_GuardedChunkSink(output));
  while (!compressed.isEOS) {
    final int remaining = compressed.length;
    final int chunkSize = remaining < 64 * 1024 ? remaining : 64 * 1024;
    inSink.add(compressed.readBytes(chunkSize).toUint8List());
  }
  inSink.close();
}

/// True when the decoded entry's stored CRC32 matches its payload, so the
/// compressed payload can be passed through to the encoder untouched. A
/// null stored CRC is fine: the encoder recomputes it. Only duplicate
/// entry names can corrupt the stored value (the decoder keeps the first
/// duplicate's payload but overwrites crc32 with the last duplicate's),
/// so callers only need this check for duplicates.
bool _storedCrcMatchesPayload(
  ArchiveFile file, {
  String inputPath = '',
  Map<ArchiveFile, List<int>>? bytesCache,
  void Function(ArchiveFile file, List<int> inserted)? onCacheInsert,
}) {
  final int? stored = file.crc32;
  if (stored == null) {
    return true;
  }
  try {
    return getCrc32(
          _fileBytes(
            file,
            inputPath: inputPath,
            bytesCache: bytesCache,
            onCacheInsert: onCacheInsert,
          ),
        ) ==
        stored;
  } on EpubDecompressionLimitException {
    // A lying entry must abort via the limit handling, not degrade into a
    // "CRC mismatch → recompress" retry that would inflate it again.
    rethrow;
  } catch (_) {
    return false;
  }
}
