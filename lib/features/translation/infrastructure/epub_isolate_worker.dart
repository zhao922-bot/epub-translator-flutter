import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;
import 'package:xml/xml.dart' as xml;

import '../../../shared/logging/app_logger.dart';
import 'epub/epub_text_decoder.dart';
import 'epub/epub_navigation.dart';
import 'epub/epub_dom.dart';
import 'epub/epub_source_guard.dart';
import '../domain/repositories/translation_repository.dart';
import '../domain/models/inspected_chapter.dart';
import '../domain/models/translation_run_estimate.dart';
import 'epub/epub_html_extractor.dart';
import 'epub/xhtml_html_compatibility.dart';
import 'epub_output_recovery.dart';
import 'epub_streaming_zip.dart';

export 'epub_output_recovery.dart'
    show
        OutputFileLockedException,
        OutputFileRecoveryException,
        OutputFileRecoveryTimeoutException,
        RecoveryBudgetEntry,
        RecoveryBudgetKind,
        recoveryBudgetDeletions;
export 'epub_streaming_zip.dart'
    show
        DecodedEpubArchive,
        EpubDecompressionLimitException,
        InputFileLockedException;

part 'worker_inspection.dart';
part 'worker_repack.dart';
part 'worker_navigation.dart';
part 'worker_archive.dart';

typedef InspectedChapterBatch = ({
  List<InspectedChapter> chapters,
  Map<String, String> sourceDigests,
  List<ChapterEstimate> estimates,
});

/// Navigation only looks up container, OPF and manifest-selected nav/NCX
/// entries. Indexing names must not inflate unrelated chapter/media payloads.
class _LazyArchiveView extends MapBase<String, List<int>> {
  _LazyArchiveView(Archive archive, {required this.inputPath})
    : _entries = {
        for (final file in archive)
          if (file.isFile) file.name: file,
      };

  /// Carried for the streaming zip-bomb guard: entry inflation counts actual
  /// decompressed bytes and reports over-limit entries against this path.
  final String inputPath;
  final Map<String, ArchiveFile> _entries;
  final Map<String, List<int>> _bytes = {};

  @override
  List<int>? operator [](Object? key) {
    final file = _entries[key];
    if (file == null) return null;
    // Reading via the guarded inflate leaves ArchiveFile.isCompressed intact
    // (nothing is memoized into .content), even for container.xml, which is
    // read for navigation but copied unchanged.
    return _bytes.putIfAbsent(
      file.name,
      () => _fileBytes(file, inputPath: inputPath),
    );
  }

  @override
  bool containsKey(Object? key) => _entries.containsKey(key);

  @override
  Iterable<String> get keys => _entries.keys;

  @override
  void operator []=(String key, List<int> value) =>
      throw UnsupportedError('Read-only archive view');

  @override
  void clear() => throw UnsupportedError('Read-only archive view');

  @override
  List<int>? remove(Object? key) =>
      throw UnsupportedError('Read-only archive view');
}

class _ProgressWork<T> {
  const _ProgressWork(this.operation, this.messages);
  final T Function(void Function(int, int)) operation;
  final SendPort messages;
}

void _progressWorkEntry<T>(_ProgressWork<T> work) {
  try {
    final result = work.operation((done, total) {
      work.messages.send(['progress', done, total]);
    });
    Isolate.exit(work.messages, ['result', result]);
  } catch (error, stack) {
    work.messages.send(['error', error, stack]);
  }
}

class _CancellableAsyncWork<T> {
  const _CancellableAsyncWork(this.operation, this.messages);
  final Future<T> Function(
    void Function(int, int) onProgress,
    bool Function() isCancelled,
  )
  operation;
  final SendPort messages;
}

Future<void> _cancellableAsyncWorkEntry<T>(
  _CancellableAsyncWork<T> work,
) async {
  bool cancelled = false;
  final ReceivePort control = ReceivePort();
  control.listen((dynamic message) {
    if (message == 'cancel') {
      cancelled = true;
    }
  });
  work.messages.send(<Object>['control', control.sendPort]);
  try {
    final T result = await work.operation((int done, int total) {
      work.messages.send(<Object>['progress', done, total]);
    }, () => cancelled);
    control.close();
    Isolate.exit(work.messages, <Object?>['result', result]);
  } catch (error, stack) {
    work.messages.send(<Object>['error', error, stack]);
  } finally {
    control.close();
  }
}

/// [EpubDecompressionLimitException] the moment the total exceeds
/// the configured uncompressed safety limit.
class _GuardedInflateStream extends OutputMemoryStream {
  _GuardedInflateStream({
    required this.inputPath,
    required this.entryName,
    required this.compressedBytes,
    required this.limitBytes,
  });

  final String inputPath;
  final String entryName;
  final int compressedBytes;
  final int limitBytes;

  Never _overflow(int incoming) => throw EpubDecompressionLimitException(
    inputPath: '$inputPath!$entryName',
    compressedBytes: compressedBytes,
    uncompressedBytes: length + incoming,
    limitBytes: limitBytes,
  );

  @override
  void writeByte(int value) {
    if (length + 1 > limitBytes) _overflow(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final int count = length ?? bytes.length;
    if (this.length + count > limitBytes) _overflow(count);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    // Stored (uncompressed) entries arrive whole via writeStream; the cap
    // must apply here too, not just to the incremental inflate writes.
    if (length + stream.length > limitBytes) _overflow(stream.length);
    super.writeStream(stream);
  }
}

/// Forwards each decompressed chunk from the native chunked ZLib decoder
/// straight into the guard stream, so the byte cap is enforced per chunk
/// instead of after the whole payload materialized (see P1-#1).
class _GuardedChunkSink implements ChunkedConversionSink<List<int>> {
  _GuardedChunkSink(this.output);

  final _GuardedInflateStream output;

  @override
  void add(List<int> chunk) => output.writeBytes(chunk);

  @override
  void close() {}
}

/// Heavy ZIP work off the UI isolate (Windows/Android).
class EpubIsolateWorker {
  const EpubIsolateWorker._();

  /// Runs CPU-only preparation with progress messages. Cancellation sends an
  /// immediate isolate control message, so even a single huge DOM parse can
  /// be stopped. File-producing work must reserve its temp path in the parent
  /// and clean it after termination (as writeTranslatedEpub does); killing an
  /// isolate cannot run its finally blocks or report a newly created path.
  /// [finishBeforeCancellation] lets file-producing operations finish their
  /// synchronous work and close native handles before cancellation returns.
  static Future<T> prepareWithProgress<T>({
    required T Function(void Function(int, int)) operation,
    required bool Function() isCancelled,
    void Function(int, int)? onProgress,
    bool finishBeforeCancellation = false,
  }) async {
    if (isCancelled()) throw const TranslationCancelledException();
    final messages = ReceivePort();
    final completed = Completer<T>();
    final exited = Completer<void>();
    Isolate? worker;
    Timer? cancellationPoll;
    final subscription = messages.listen((dynamic message) {
      if (message == null && !exited.isCompleted) exited.complete();
      if (completed.isCompleted) return;
      try {
        if (isCancelled()) throw const TranslationCancelledException();
        if (message == null) {
          throw StateError('EPUB preparation worker exited without a result.');
        }
        final values = message as List<dynamic>;
        switch (values[0]) {
          case 'progress':
            onProgress?.call(values[1] as int, values[2] as int);
          case 'result':
            completed.complete(values[1] as T);
          case 'error':
            completed.completeError(
              values[1] as Object,
              values[2] as StackTrace,
            );
          default:
            // Uncaught isolate errors use the VM's [error, stack] envelope.
            completed.completeError(
              StateError(values[0].toString()),
              StackTrace.fromString(values[1].toString()),
            );
        }
      } catch (error, stack) {
        completed.completeError(error, stack);
      }
    });
    try {
      worker = await Isolate.spawn<_ProgressWork<T>>(
        _progressWorkEntry<T>,
        _ProgressWork(operation, messages.sendPort),
        onError: messages.sendPort,
        onExit: messages.sendPort,
      );
      cancellationPoll = Timer.periodic(const Duration(milliseconds: 10), (_) {
        if (completed.isCompleted) return;
        try {
          if (isCancelled()) throw const TranslationCancelledException();
        } catch (error, stack) {
          completed.completeError(error, stack);
        }
      });
      return await completed.future;
    } finally {
      cancellationPoll?.cancel();
      // Synchronous file operations cannot receive a cooperative port message
      // while encoding. Let file-producing workers unwind and close handles
      // before termination; CPU-only workers remain immediately killable.
      if (finishBeforeCancellation && worker != null) await exited.future;
      worker?.kill(priority: Isolate.immediate);
      // Await termination, not just the kill request. File-producing callers
      // can then clean their owned temp without racing a still-running writer.
      if (worker != null) await exited.future;
      await subscription.cancel();
      messages.close();
    }
  }

  static Future<T> _prepareWithCooperativeCancel<T>({
    required Future<T> Function(
      void Function(int, int) emitProgress,
      bool Function() isCancelled,
    )
    operation,
    required bool Function() isCancelled,
    void Function(int, int)? onProgress,
  }) async {
    if (isCancelled()) throw const TranslationCancelledException();
    final messages = ReceivePort();
    final completed = Completer<T>();
    final exited = Completer<void>();
    SendPort? controlSendPort;
    bool stopRequested = false;
    void requestStop() {
      stopRequested = true;
      controlSendPort?.send('cancel');
    }

    Isolate? worker;
    Timer? cancellationPoll;
    final subscription = messages.listen((dynamic message) {
      if (message == null && !exited.isCompleted) exited.complete();
      if (message is List && message.firstOrNull == 'control') {
        controlSendPort = message[1] as SendPort;
        if (stopRequested) controlSendPort!.send('cancel');
        return;
      }
      if (completed.isCompleted) return;
      try {
        if (isCancelled()) throw const TranslationCancelledException();
        if (message == null) {
          throw StateError('EPUB preparation worker exited without a result.');
        }
        final values = message as List<dynamic>;
        switch (values[0]) {
          case 'progress':
            onProgress?.call(values[1] as int, values[2] as int);
          case 'result':
            completed.complete(values[1] as T);
          case 'error':
            completed.completeError(
              values[1] as Object,
              values[2] as StackTrace,
            );
          default:
            completed.completeError(
              StateError(values[0].toString()),
              StackTrace.fromString(values[1].toString()),
            );
        }
      } catch (error, stack) {
        requestStop();
        completed.completeError(error, stack);
      }
    });
    try {
      worker = await Isolate.spawn<_CancellableAsyncWork<T>>(
        _cancellableAsyncWorkEntry<T>,
        _CancellableAsyncWork(operation, messages.sendPort),
        onError: messages.sendPort,
        onExit: messages.sendPort,
      );
      cancellationPoll = Timer.periodic(const Duration(milliseconds: 10), (_) {
        if (completed.isCompleted) return;
        try {
          if (isCancelled()) throw const TranslationCancelledException();
        } catch (error, stack) {
          requestStop();
          completed.completeError(error, stack);
        }
      });
      return await completed.future;
    } finally {
      cancellationPoll?.cancel();
      // This worker owns a native file handle. Its cooperative operation
      // closes the archive before exit, including on cancellation.
      if (worker != null) await exited.future;
      await subscription.cancel();
      messages.close();
    }
  }

  /// Reads and decodes an EPUB into a name -> bytes map on a background isolate.
  static Future<Map<String, Uint8List>> loadArchiveFiles(String inputPath) {
    return Isolate.run(() => _loadArchiveSnapshotSync(inputPath).files);
  }

  /// Hash and decoded entries come from the same read, so an external save
  /// cannot associate an old inspection with a newer file's hash.
  static Future<({Map<String, Uint8List> files, String fingerprint})>
  loadArchiveSnapshot(String inputPath) {
    return Isolate.run(() => _loadArchiveSnapshotSync(inputPath));
  }

  /// Inflate only package metadata and the entries selected from its OPF.
  /// The selector runs in the worker; binary resources never cross isolates.
  static Future<({Map<String, Uint8List> files, String fingerprint})>
  loadInspectionSnapshot(
    String inputPath, {
    required Set<String> Function(Map<String, List<int>> files, String opfPath)
    selectEntries,
    bool Function()? isCancelled,
    // Test-only: shrinks the cross-entry actual-inflated-bytes cap (P1-#2)
    // so the cumulative enforcement is exercisable without a 512 MiB bomb.
    int? totalInflatedLimitOverrideForTest,
  }) async {
    final cancelled = isCancelled ?? () => false;
    if (cancelled()) throw const TranslationCancelledException();
    return _prepareWithCooperativeCancel(
      operation: _inspectionOperation(
        inputPath,
        selectEntries,
        totalInflatedLimitOverrideForTest,
      ),
      isCancelled: cancelled,
    );
  }

  /// Validate baseline entries in the archive worker, releasing each one
  /// immediately. Returning all inflated XHTML to the review UI can double
  /// the memory footprint of a large book.
  static Future<String> verifyReviewBaseline(
    String inputPath,
    Map<String, String> hashes,
  ) async {
    final snapshot = await _prepareWithCooperativeCancel(
      operation: _inspectionOperation(
        inputPath,
        (_, _) => hashes.keys.toSet(),
        null,
        hashes,
      ),
      isCancelled: () => false,
    );
    return snapshot.fingerprint;
  }

  // Build sendable closures in scopes containing only worker data, never UI
  // cancellation callbacks/tokens (which can capture unsendable state).
  static Future<({Map<String, Uint8List> files, String fingerprint})> Function(
    void Function(int, int),
    bool Function(),
  )
  _inspectionOperation(
    String inputPath,
    Set<String> Function(Map<String, List<int>>, String) selectEntries,
    // Test-only: shrinks the cross-entry actual-inflated-bytes cap (P1-#2)
    // so the cumulative enforcement is exercisable without a 512 MiB bomb.
    // A positional (not optional-named) parameter: this signature's
    // function-typed parameter trips a Dart parser quirk when `{` follows
    // it and the body is a block.
    int? totalInflatedLimitOverride, [
    Map<String, String>? reviewHashes,
  ]) {
    return (
      void Function(int, int) emitProgress,
      bool Function() workerCancelled,
    ) async {
      final OpenedEpubArchive opened = await openStreamingEpubArchiveAsync(
        inputPath: inputPath,
        isFileLockError: EpubOutputRecovery.isFileLockError,
        isCancelled: workerCancelled,
        buildCancelledError: () => const TranslationCancelledException(),
        onHashProgress: emitProgress,
      );
      try {
        final Archive archive = opened.archive;
        final files = <String, Uint8List>{};
        int totalInflatedBytes = 0;
        // Guard cumulative actual-inflated bytes across selected entries.
        final int totalLimit =
            totalInflatedLimitOverride ?? _kMaxEpubUncompressedBytes;
        void read(String name) {
          if (files.containsKey(name)) return;
          final file = archive.find(name);
          if (file == null || !file.isFile) return;
          final int remainingBudget = totalLimit - totalInflatedBytes;
          final content = _fileBytes(
            file,
            inputPath: inputPath,
            limitBytesOverride: remainingBudget < 0 ? 0 : remainingBudget,
          );
          totalInflatedBytes += content.length;
          if (totalInflatedBytes > totalLimit) {
            throw EpubDecompressionLimitException(
              inputPath: inputPath,
              compressedBytes: opened.compressedBytes,
              uncompressedBytes: totalInflatedBytes,
              limitBytes: totalLimit,
            );
          }
          files[name] =
              content is Uint8List &&
                  content.offsetInBytes == 0 &&
                  content.buffer.lengthInBytes == content.length
              ? content
              : Uint8List.fromList(content);
        }

        read('META-INF/container.xml');
        final containerBytes = files['META-INF/container.xml'];
        if (containerBytes == null) {
          throw const FormatException(
            'Invalid EPUB: META-INF/container.xml is missing.',
          );
        }
        final container = xml.XmlDocument.parse(
          decodeEpubText(
            bytes: containerBytes,
            filePath: 'META-INF/container.xml',
            strict: true,
          ),
        );
        final rootfile = container.descendants
            .whereType<xml.XmlElement>()
            .where((e) => e.name.local == 'rootfile')
            .firstOrNull;
        if (rootfile == null) {
          throw const FormatException(
            'Invalid EPUB: META-INF/container.xml is missing a rootfile entry.',
          );
        }
        final opfPath = rootfile.getAttribute('full-path');
        if (opfPath == null || opfPath.isEmpty) {
          throw const FormatException(
            'Invalid EPUB: rootfile entry has an empty full-path attribute.',
          );
        }
        read(opfPath);
        final Set<String> selected = await prepareWithProgress(
          operation: _inspectionSelection(selectEntries, files, opfPath),
          isCancelled: workerCancelled,
        );
        final Stopwatch slice = Stopwatch()..start();
        for (final name in selected) {
          if (workerCancelled()) throw const TranslationCancelledException();
          read(name);
          if (reviewHashes != null) {
            final bytes = files.remove(name);
            if (bytes == null ||
                sha256.convert(bytes).toString() != reviewHashes[name]) {
              throw const FormatException(
                'The review report belongs to an older EPUB.',
              );
            }
          }
          if (slice.elapsedMilliseconds >= 8) {
            await Future<void>.delayed(Duration.zero);
            slice.reset();
          }
        }
        return (files: files, fingerprint: opened.fingerprint);
      } finally {
        opened.closeSync();
      }
    };
  }

  /// Same synchronous extractor semantics, but the outer isolate is killable;
  /// nesting the extractor's Isolate.run would leave that child unmanaged.
  static Future<InspectedChapterBatch> inspectChapterBatchCancellable({
    required Map<String, List<int>> chapters,
    required EpubHtmlExtractor extractor,
    required bool Function() isCancelled,
    bool fingerprintChapters = false,
    int? estimateChunkSize,
  }) => prepareWithProgress(
    operation: _chapterOperation(
      chapters,
      extractor,
      fingerprintChapters,
      estimateChunkSize,
    ),
    isCancelled: isCancelled,
  );

  /// Only the small title crosses the isolate boundary. ZIP limits and source
  /// identity still apply, but only container.xml and its OPF are inflated.
  static Future<String?> readBookTitle(
    String inputPath, {
    String? expectedSourceFingerprint,
  }) {
    return Isolate.run(
      () => _readBookTitleSync(
        inputPath,
        expectedSourceFingerprint: expectedSourceFingerprint,
      ),
    );
  }

  /// Visible for testing: [readBookTitle] with a shrunk inflate cap, so the
  /// P2-#14 loud-failure path is exercisable without a 512 MiB bomb.
  @visibleForTesting
  static Future<String?> readBookTitleForTest(
    String inputPath, {
    required int limitBytes,
  }) => Isolate.run(
    () => _readBookTitleSync(inputPath, limitBytesOverride: limitBytes),
  );

  /// Read only package language declarations; XHTML quotations are not book
  /// languages. Keep the original order for subsequent review conversions.
  static List<String> bookLanguages(Map<String, List<int>> files) {
    final containerBytes = files['META-INF/container.xml'];
    if (containerBytes == null) return [];
    final container = xml.XmlDocument.parse(
      decodeEpubText(
        bytes: containerBytes,
        filePath: 'META-INF/container.xml',
        strict: true,
      ),
    );
    final opfPath = container.descendants
        .whereType<xml.XmlElement>()
        .where((e) => e.name.local == 'rootfile')
        .firstOrNull
        ?.getAttribute('full-path');
    final bytes = files[opfPath];
    if (bytes == null || opfPath == null) return [];
    final opf = xml.XmlDocument.parse(
      decodeEpubText(bytes: bytes, filePath: opfPath, strict: true),
    );
    final metadata = opf.rootElement.childElements
        .where(
          (e) =>
              e.name.local == 'metadata' &&
              (e.namespaceUri == 'http://www.idpf.org/2007/opf' ||
                  e.namespaceUri == null),
        )
        .firstOrNull;
    return (metadata?.childElements ?? const <xml.XmlElement>[])
        .where(
          (e) =>
              e.name.local == 'language' &&
              e.namespaceUri == 'http://purl.org/dc/elements/1.1/',
        )
        .map((e) => e.innerText.trim())
        .where((value) => value.isNotEmpty)
        .toList();
  }

  static Future<List<String>> readBookLanguages(
    String inputPath, {
    String? expectedSourceFingerprint,
  }) => Isolate.run(() {
    final opened = _openEpubArchive(inputPath, expectedSourceFingerprint);
    try {
      return bookLanguages(
        _LazyArchiveView(opened.archive, inputPath: inputPath),
      );
    } finally {
      opened.closeSync();
    }
  });

  /// Repacks an EPUB, replacing selected XHTML payloads, on a background isolate.
  ///
  /// Writes to a same-directory temp file first, then commits to [outputFilePath]
  /// only after encoding succeeds. [shouldCommit] is also polled during ZIP
  /// work; refusal waits for handle closure and cleans its temp. Legacy shouldCommit
  /// callers receive false (the repacker converts it to cancellation); explicit
  /// [isCancelled] callers receive [TranslationCancelledException].
  ///
  /// [navigationLabelsByPath] / [navigationLanguageTag] let the isolate render
  /// OPF/NCX navigation metadata from the same decoded archive in one pass, so
  /// callers never have to load the whole book into the main isolate just to
  /// read three small XML files.
  ///
  /// When [shouldCommit] returns false after the isolate finishes (e.g. cancel),
  /// the temp file is deleted and the existing final output is left untouched.
  /// Returns `true` when the final file was committed, `false` when
  /// [shouldCommit] refused the commit (temp cleaned; final path untouched).
  ///
  /// [lockedMessage] builds the localized error for a locked output file; see
  /// [OutputFileLockedException]. When omitted, a plain English message is
  /// used.
  static Future<bool> writeTranslatedEpub({
    required String inputPath,
    required String outputFilePath,
    required Map<String, String> translatedHtmlByPath,
    Map<String, String> navigationLabelsByPath = const <String, String>{},
    String? navigationLanguageTag,
    List<String>? sourceLanguageTags,
    bool bilingual = false,
    bool Function()? shouldCommit,
    bool Function()? isCancelled,
    String Function(String outputPath, String tempPath)? lockedMessage,
    String? expectedSourceFingerprint,
    String? translatedTitle,
    Map<String, String>? outputHtmlHashes,
    bool requireNewOutput = false,
  }) async {
    // Reserve a unique path in the parent before spawning. A killed worker
    // cannot report its path or run finally; parent ownership enables cleanup.
    final String tempPath =
        '$outputFilePath.tmp.${DateTime.now().microsecondsSinceEpoch}';
    final File tempFile = File(tempPath);
    try {
      final hashes = await prepareWithProgress(
        operation: _exportOperation(
          inputPath,
          outputFilePath,
          tempPath,
          translatedHtmlByPath,
          navigationLabelsByPath,
          navigationLanguageTag,
          bilingual,
          expectedSourceFingerprint,
          translatedTitle,
          sourceLanguageTags,
          outputHtmlHashes != null,
        ),
        isCancelled: () =>
            (isCancelled?.call() ?? false) ||
            (shouldCommit != null && !shouldCommit()),
        finishBeforeCancellation: true,
      );
      if (isCancelled?.call() ?? false) {
        throw const TranslationCancelledException();
      }
      if (shouldCommit != null && !shouldCommit()) {
        await EpubOutputRecovery.deleteQuietly(tempFile);
        return false;
      }
      final committed = await commitTempFile(
        tempFile,
        File(outputFilePath),
        requireNewOutput: requireNewOutput,
        shouldCommit: () =>
            !(isCancelled?.call() ?? false) && (shouldCommit?.call() ?? true),
        lockedMessage: lockedMessage,
      );
      if (committed) outputHtmlHashes?.addAll(hashes);
      return committed;
    } catch (error) {
      // A failed commit keeps its temp file by design (see
      // OutputFileRecoveryException): deleting it here would destroy the
      // recovery path commitTempFile just preserved.
      if (error is! OutputFileRecoveryException) {
        await EpubOutputRecovery.deleteQuietly(tempFile);
      }
      // Keep the established bool contract for commit-veto-only callers;
      // the repacker already turns false into TranslationCancelledException.
      if (error is TranslationCancelledException && isCancelled == null) {
        return false;
      }
      rethrow;
    }
  }

  /// Test seam: write only the temp payload without committing.
  static Future<String> writeTranslatedEpubToTempForTest({
    required String inputPath,
    required String outputFilePath,
    required Map<String, String> translatedHtmlByPath,
    Map<String, String> navigationLabelsByPath = const <String, String>{},
    String? navigationLanguageTag,
    bool bilingual = false,
  }) {
    return Isolate.run(
      () => _writeTranslatedEpubToTempSync(
        inputPath: inputPath,
        outputFilePath: outputFilePath,
        translatedHtmlByPath: translatedHtmlByPath,
        navigationLabelsByPath: navigationLabelsByPath,
        navigationLanguageTag: navigationLanguageTag,
        bilingual: bilingual,
      ),
    );
  }

  /// Renders OPF/NCX navigation metadata replacements (target language tag +
  /// translated chapter labels) from already-decoded archive bytes. Pure
  /// function: safe to call on a background isolate or in tests.
  static Map<String, String> renderNavigationMetadata({
    required Map<String, List<int>> archiveFiles,
    required Map<String, String> labelsByPath,
    required String? languageTag,
    bool bilingual = false,
    Map<String, String> renderedHtmlByPath = const <String, String>{},
    String? translatedTitle,
    List<String>? sourceLanguageTags,
  }) => _renderNavigationMetadata(
    archiveFiles: archiveFiles,
    labelsByPath: labelsByPath,
    languageTag: languageTag,
    bilingual: bilingual,
    renderedHtmlByPath: renderedHtmlByPath,
    translatedTitle: translatedTitle,
    sourceLanguageTags: sourceLanguageTags,
  );

  /// Atomically-ish replace [finalFile] with fully-written [tempFile].
  ///
  /// Never truncates [finalFile] before the new content is ready. On failure the
  /// original [finalFile] is restored when a backup was taken.
  ///
  /// [shouldCommit] is re-checked before each irreversible rename step so a
  /// cancel between awaits cannot leave a half-committed final file.
  /// Returns `false` when [shouldCommit] refuses (backup restored if needed).
  ///
  /// A lock probe before translation cannot close the TOCTOU window (the
  /// user may open the output file mid-run), and probing with
  /// `FileMode.append` only checks WRITE access while the commit rename
  /// needs DELETE. So instead of a bigger probe, the failure path is made
  /// recoverable: a locked target throws [OutputFileLockedException] with
  /// the translated temp file preserved, instead of a raw
  /// FileSystemException with the temp file deleted.
  ///
  /// [lockedMessage] builds the localized lock message from the output and
  /// temp paths; when omitted a plain English message is used.
  static Future<bool> commitTempFile(
    File tempFile,
    File finalFile, {
    bool Function()? shouldCommit,
    String Function(String outputPath, String tempPath)? lockedMessage,
    Duration lockTimeout = const Duration(seconds: 45),
    bool requireNewOutput = false,
  }) => EpubOutputRecovery.commitTempFile(
    tempFile,
    finalFile,
    shouldCommit: shouldCommit,
    lockedMessage: lockedMessage,
    lockTimeout: lockTimeout,
    requireNewOutput: requireNewOutput,
  );

  static bool isFileLockError(FileSystemException error) =>
      EpubOutputRecovery.isFileLockError(error);

  @visibleForTesting
  static Future<void> reclaimStaleBackupsForTest(
    File finalFile, {
    Future<void> Function(File file)? deleteForTest,
  }) => EpubOutputRecovery.reclaimStaleBackups(
    finalFile,
    deleteForTest: deleteForTest,
  );

  @visibleForTesting
  static Future<void> reclaimStaleTempFilesForTest(
    File finalFile,
    File tempFile, {
    Future<void> Function(File file)? deleteForTest,
  }) => EpubOutputRecovery.reclaimStaleTempFiles(
    finalFile,
    tempFile,
    deleteForTest: deleteForTest,
  );

  @visibleForTesting
  static bool sameFilesystemPath(
    String first,
    String second, {
    bool? windows,
  }) => EpubOutputRecovery.sameFilesystemPath(first, second, windows: windows);

  @visibleForTesting
  static Future<File> preserveRecoveryTempForTest(
    File tempFile,
    File finalFile,
  ) => EpubOutputRecovery.preserveRecoveryTemp(tempFile, finalFile);

  @visibleForTesting
  static Future<void> enforceRecoveryBudgetForTest(
    File finalFile, {
    Future<void> Function(File file)? deleteForTest,
  }) => EpubOutputRecovery.enforceRecoveryBudget(
    finalFile,
    deleteForTest: deleteForTest,
  );

  @visibleForTesting
  static Future<void> reclaimRecoveryFilesForTest(
    File finalFile, {
    Future<void> Function(File file)? deleteForTest,
    File? committedTempFile,
  }) => EpubOutputRecovery.reclaimRecoveryFiles(
    finalFile,
    deleteForTest: deleteForTest,
    committedTempFile: committedTempFile,
  );

  @visibleForTesting
  static void commitTempFileSyncForTest(File tempFile, File finalFile) =>
      EpubOutputRecovery.commitTempFileSyncForTest(tempFile, finalFile);

  @visibleForTesting
  static Future<void> deleteBestEffortForTest(File file) =>
      EpubOutputRecovery.deleteBestEffort(file);

  /// Collects a synthetic byte source for the chunk-limit regression fixtures.
  /// Production ZIP reads hash and validate the file without collecting it.
  @visibleForTesting
  static Uint8List readChunksGuardedForTest({
    required String inputPath,
    required List<int> Function() nextChunk,
    required int limitBytes,
  }) {
    final bytes = BytesBuilder();
    for (List<int> chunk = nextChunk(); chunk.isNotEmpty; chunk = nextChunk()) {
      checkEpubCompressedSize(
        inputPath: inputPath,
        compressedBytes: bytes.length + chunk.length,
        limitBytes: limitBytes,
        uncompressedBytes: -1,
      );
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  @visibleForTesting
  static void checkZipEntryCountForTest(String inputPath, List<int> bytes) {
    checkZipEntryCountReader(
      inputPath: inputPath,
      reader: MemoryRandomAccessReader(bytes),
    );
  }

  @visibleForTesting
  static void checkSymlinkEntrySizesForTest(String inputPath, List<int> bytes) {
    checkSymlinkEntrySizesReader(
      inputPath: inputPath,
      reader: MemoryRandomAccessReader(bytes),
    );
  }

  @visibleForTesting
  static void checkArchiveLimitsForTest({
    required String inputPath,
    required Archive archive,
    required int compressedBytes,
  }) {
    checkArchiveLimits(
      inputPath: inputPath,
      archive: archive,
      compressedBytes: compressedBytes,
    );
  }

  /// Visible for testing: inflate [file] with a caller-owned byte cache
  /// (P-#44), proving the CRC-verification and repair paths share one
  /// inflation instead of decoding the entry twice.
  @visibleForTesting
  static List<int> fileBytesForTest(
    ArchiveFile file, {
    String inputPath = '',
    Map<ArchiveFile, List<int>>? bytesCache,
    void Function(ArchiveFile file, List<int> inserted)? onCacheInsert,
  }) => _fileBytes(
    file,
    inputPath: inputPath,
    bytesCache: bytesCache,
    onCacheInsert: onCacheInsert,
  );

  /// Checks the cumulative inflated payload retained by the duplicate cache.
  @visibleForTesting
  static int checkDuplicateCacheBudgetForTest({
    required int currentTotalBytes,
    required List<int> insertedBytes,
    required String inputPath,
    required int compressedBytes,
    int? budgetBytesOverride,
  }) {
    final int next = currentTotalBytes + insertedBytes.length;
    final int budget = budgetBytesOverride ?? _kMaxEpubUncompressedBytes;
    if (next > budget) {
      throw EpubDecompressionLimitException(
        inputPath: inputPath,
        compressedBytes: compressedBytes,
        uncompressedBytes: next,
        limitBytes: budget,
      );
    }
    return next;
  }

  /// Visible for testing: inflate [file] with a custom byte cap, proving the
  /// guard counts actual decompressed bytes rather than header-declared
  /// sizes (a lying entry declares small but inflates large).
  @visibleForTesting
  static List<int> inflateZipFileGuardedForTest({
    required ArchiveFile file,
    required String inputPath,
    required int limitBytes,
  }) {
    final FileContent? raw = file.rawContent;
    if (raw is ZipFile) {
      return _inflateZipFileGuarded(
        inputPath: inputPath,
        file: file,
        zipFile: raw,
        limitBytes: limitBytes,
      );
    }
    return _fileBytes(file, inputPath: inputPath);
  }

  @visibleForTesting
  static bool storedCrcMatchesPayloadForTest(ArchiveFile file) =>
      _storedCrcMatchesPayload(file);
}
