part of 'epub_isolate_worker.dart';

Map<String, String> Function(void Function(int, int)) _exportOperation(
  String inputPath,
  String outputFilePath,
  String tempPath,
  Map<String, String> html,
  Map<String, String> labels,
  String? language,
  bool bilingual,
  String? fingerprint,
  String? title,
  List<String>? sourceLanguages,
  bool collectHashes,
) => (_) {
  final hashes = <String, String>{};
  _writeTranslatedEpubToTempSync(
    inputPath: inputPath,
    outputFilePath: outputFilePath,
    translatedHtmlByPath: html,
    navigationLabelsByPath: labels,
    navigationLanguageTag: language,
    bilingual: bilingual,
    expectedSourceFingerprint: fingerprint,
    translatedTitle: title,
    sourceLanguageTags: sourceLanguages,
    ownedTempPath: tempPath,
    outputHtmlHashes: collectHashes ? hashes : null,
  );
  return hashes;
};

String _writeTranslatedEpubToTempSync({
  required String inputPath,
  required String outputFilePath,
  required Map<String, String> translatedHtmlByPath,
  Map<String, String> navigationLabelsByPath = const <String, String>{},
  String? navigationLanguageTag,
  List<String>? sourceLanguageTags,
  bool bilingual = false,
  String? expectedSourceFingerprint,
  String? translatedTitle,
  String? ownedTempPath,
  Map<String, String>? outputHtmlHashes,
}) {
  // Keep source payloads compressed and share their ArchiveFile objects.
  // Only navigation metadata is inflated; output goes straight to disk.
  final OpenedEpubArchive opened = _openEpubArchive(
    inputPath,
    expectedSourceFingerprint,
  );
  try {
    final Archive sourceArchive = opened.archive;
    // Names occurring more than once in the raw central directory. The
    // decoder merges duplicates in place, so they cannot be counted from the
    // decoded archive (a per-archive name count is always 1).
    final Set<String> duplicateNames = opened.duplicateNames;
    final Archive repacked = Archive();

    // Navigation metadata (OPF language + translated NCX labels) is rendered
    // here from the same decoded archive: one decode pass, and the whole
    // book never has to cross into the main isolate. Navigation entries win
    // on collision, matching the old main-isolate addAll order.
    // Note: unlike chapter HTML, the rendered navigation XML is not passed
    // through _validateXmlReplacements — it is produced by the xml package
    // itself (well-formed by construction), not by model output.
    final Map<String, String> replacements = Map<String, String>.of(
      translatedHtmlByPath,
    );
    // Title/label translations remain useful even for unknown language tags;
    // the renderer independently guards language-only changes.
    final Map<String, List<int>> archiveView = _LazyArchiveView(
      sourceArchive,
      inputPath: inputPath,
    );
    replacements.addAll(
      EpubIsolateWorker.renderNavigationMetadata(
        archiveFiles: archiveView,
        labelsByPath: navigationLabelsByPath,
        languageTag: navigationLanguageTag,
        sourceLanguageTags: sourceLanguageTags,
        bilingual: bilingual,
        renderedHtmlByPath: translatedHtmlByPath,
        translatedTitle: translatedTitle,
      ),
    );

    // The EPUB spec requires the mimetype entry to exist, be first,
    // uncompressed, and contain exactly "application/epub+zip". A missing
    // entry is synthesized; an empty or whitespace-padded entry (some tools
    // write "application/epub+zip\n") is normalized to the standard value
    // instead of propagating the defect into the output.
    const String standardMimetype = 'application/epub+zip';
    final ArchiveFile? mimetypeFile = sourceArchive.find('mimetype');
    String declaredMimetype = '';
    if (mimetypeFile != null) {
      declaredMimetype = utf8
          .decode(
            _fileBytes(mimetypeFile, inputPath: inputPath),
            allowMalformed: true,
          )
          .trim();
    }
    final List<int> mimetypeBytes = utf8.encode(
      declaredMimetype == standardMimetype
          ? declaredMimetype
          : standardMimetype,
    );
    final ArchiveFile repackedMimetype = ArchiveFile.noCompress(
      'mimetype',
      mimetypeBytes.length,
      mimetypeBytes,
    );
    final int? sourceModTime = mimetypeFile?.lastModTime;
    if (sourceModTime != null) {
      repackedMimetype.lastModTime = sourceModTime;
    }
    final int? sourceMode = mimetypeFile?.mode;
    if (sourceMode != null) {
      repackedMimetype.mode = sourceMode;
    }
    repacked.add(repackedMimetype);

    // The read path (_loadArchiveSnapshotSync) keys entries by name in a Map,
    // so duplicate entry names resolve last-wins there. The copy loop used
    // to emit every copy — including an untranslated first copy of a
    // replaced chapter, which some readers prefer. Dedupe to last-wins so
    // both sides agree on which copy survives. Insertion order (first-seen
    // position) is preserved, so entry ordering is unchanged.
    final Map<String, ArchiveFile> dedupedSource = <String, ArchiveFile>{};
    for (final ArchiveFile sourceFile in sourceArchive) {
      dedupedSource[sourceFile.name] = sourceFile;
    }

    // P-#44: the duplicate CRC check and its repair path inflate the same
    // entry; share one per-repack cache so the payload is inflated once
    // and reused instead of inflating twice.
    final Map<ArchiveFile, List<int>> duplicateBytesCache =
        <ArchiveFile, List<int>>{};
    int duplicateCacheBytes = 0;
    void onDuplicateCacheInsert(ArchiveFile file, List<int> inserted) {
      final int compressedBytes = file.rawContent is ZipFile
          ? (file.rawContent as ZipFile).compressedSize
          : inserted.length;
      duplicateCacheBytes = EpubIsolateWorker.checkDuplicateCacheBudgetForTest(
        currentTotalBytes: duplicateCacheBytes,
        insertedBytes: inserted,
        inputPath: inputPath,
        compressedBytes: compressedBytes,
      );
    }

    for (final ArchiveFile sourceFile in dedupedSource.values) {
      if (sourceFile.name == 'mimetype') {
        continue;
      }
      if (!sourceFile.isFile) {
        repacked.add(
          ArchiveFile.directory(sourceFile.name)
            ..lastModTime = sourceFile.lastModTime
            ..mode = sourceFile.mode,
        );
        continue;
      }

      final String? replacement = replacements[sourceFile.name];
      if (replacement != null) {
        final List<int> utf8Bytes = utf8.encode(replacement);
        if (outputHtmlHashes != null) {
          outputHtmlHashes[sourceFile.name] = sha256
              .convert(utf8Bytes)
              .toString();
        }
        repacked.add(
          ArchiveFile.bytes(sourceFile.name, utf8Bytes)
            ..compression = sourceFile.compression
            ..lastModTime = sourceFile.lastModTime
            ..mode = sourceFile.mode,
        );
        continue;
      }

      // Compressed pass-through reuses the source payload verbatim, but for
      // duplicate entry names the decoded ArchiveFile is corrupt by
      // construction: ZipDecoder keeps the FIRST duplicate's payload while
      // overwriting crc32 with the LAST duplicate's value. ZipEncoder would
      // then write a CRC that does not match the content. Verify the stored
      // CRC against the payload for duplicates and recompress on mismatch
      // so the encoder writes a correct CRC.
      //
      // The trigger is deliberately NOT a per-archive name count: the
      // decoder merges duplicates in place, so counting names over the
      // decoded archive is always 1 and that branch could never fire.
      // Duplicates are detected from the raw central-directory headers
      // ([DecodedEpubArchive.duplicateNames]) instead. Deleting the branch
      // instead would regress the corrupt-CRC protection (see
      // b_round7_regression_test.dart #28, which asserts valid CRCs in the
      // repacked output for duplicate entries).
      if (duplicateNames.contains(sourceFile.name) &&
          !_storedCrcMatchesPayload(
            sourceFile,
            inputPath: inputPath,
            bytesCache: duplicateBytesCache,
            onCacheInsert: onDuplicateCacheInsert,
          )) {
        final List<int> payload = _fileBytes(
          sourceFile,
          inputPath: inputPath,
          bytesCache: duplicateBytesCache,
          onCacheInsert: onDuplicateCacheInsert,
        );
        AppLogger.warn(
          'Duplicate entry "${sourceFile.name}" has a CRC mismatch; '
          'recompressing instead of reusing the stored payload.',
          tag: 'repack',
        );
        repacked.add(
          ArchiveFile.bytes(sourceFile.name, payload)
            ..compression = sourceFile.compression
            ..lastModTime = sourceFile.lastModTime
            ..mode = sourceFile.mode,
        );
        continue;
      }

      repacked.add(sourceFile);
    }

    final File outputFile = File(outputFilePath);
    outputFile.parent.createSync(recursive: true);

    final String tempPath =
        ownedTempPath ??
        path.join(
          outputFile.parent.path,
          '${path.basename(outputFilePath)}.tmp.${DateTime.now().microsecondsSinceEpoch}',
        );
    final File tempFile = File(tempPath);
    try {
      final output = OutputFileStream(tempPath);
      try {
        ZipEncoder().encodeStream(repacked, output);
      } finally {
        output.closeSync();
      }
      // OutputFileStream.flush drains its buffer but does not fsync. Preserve
      // the previous flush:true durability before exposing a committable temp.
      final handle = tempFile.openSync(mode: FileMode.append);
      try {
        handle.flushSync();
      } finally {
        handle.closeSync();
      }
      return tempFile.path;
    } catch (error) {
      if (tempFile.existsSync()) {
        tempFile.deleteSync();
      }
      rethrow;
    }
  } finally {
    opened.closeSync();
  }
}
