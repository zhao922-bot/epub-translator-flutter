import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:xml/xml.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/logging/app_logger.dart';
import '../../domain/models/inspection_result.dart';
import '../../domain/models/inspected_chapter.dart';
import '../../domain/models/translation_job.dart';
import '../../domain/models/translation_run_estimate.dart';
import '../../domain/models/translation_config.dart';
import '../../domain/repositories/translation_repository.dart';
import '../epub_isolate_worker.dart';
import 'epub_html_extractor.dart';
import 'epub_text_decoder.dart';

/// Loads an EPUB (via isolate) and extracts chapter/block inventory.
class EpubInspector {
  EpubInspector({EpubHtmlExtractor? extractor, AppStrings? strings})
    : _extractor = extractor ?? const EpubHtmlExtractor(),
      _strings = strings ?? const AppStrings(UiLanguage.english);

  final EpubHtmlExtractor _extractor;

  /// Localizes the progress headers and log lines the dashboard shows while
  /// inspecting. Defaults to English when the caller does not pass one.
  final AppStrings _strings;

  /// Process-local monotonic suffix for inspection job ids, so two
  /// inspections started within the same millisecond cannot collide.
  static int _jobIdSequence = 0;

  /// Unique-enough inspection job id (`<ms>-<seq>`): wall-clock millis plus
  /// the process-local suffix. Mirrors the dashboard controller's
  /// `_newJobId`, whose `<ms>-<seq>` prefix parsing downstream relies on.
  ///
  /// Visible for testing.
  @visibleForTesting
  static String newJobIdForTest() {
    _jobIdSequence += 1;
    return '${DateTime.now().millisecondsSinceEpoch}-$_jobIdSequence';
  }

  Future<InspectionResult> inspect({
    required String inputPath,
    required String outputDirectory,
    required CancelToken cancelToken,
    TranslationProgressCallback? onProgress,
    TranslationCancellationCheck? isCancelled,
    AppStrings? strings,
    int? estimateChunkSize,
  }) async {
    // Per-call strings win over the constructor default so the repository
    // can localize with the run's UI language.
    final AppStrings s = strings ?? _strings;
    final Stopwatch inspectionStopwatch = Stopwatch()..start();
    final String jobId = newJobIdForTest();
    TranslationJob currentJob = TranslationJob(
      id: jobId,
      inputPath: inputPath,
      outputPath: outputDirectory,
      status: TranslationJobStatus.running,
      phase: TranslationJobPhase.inspection,
      progress: 0,
      currentChapter: s.inspectProgressOpeningArchive,
      completedFiles: 0,
      totalFiles: 0,
      completedBlocks: 0,
      totalBlocks: 0,
      cachedBlocks: 0,
      resumedBlocks: 0,
    );

    double lastProgress = 0;
    void emit(TranslationJob job, String logLine) {
      // Defense in depth: future phase emissions must not rewind the UI even
      // if their local progress scale differs from the chapter scale.
      lastProgress = math.max(lastProgress, job.progress);
      job = job.copyWith(progress: lastProgress);
      currentJob = job;
      try {
        onProgress?.call(job, logLine);
      } catch (error) {
        // A UI-side progress listener must never abort an inspection (e.g.
        // the dashboard was disposed mid-inspection and its callback throws
        // StateError on `state = …`). Log and keep going, like the
        // translator's emit does.
        AppLogger.warn(
          'Progress callback failed (${error.runtimeType}); continuing.',
          tag: 'inspect',
        );
      }
      AppLogger.debug(logLine, tag: 'inspect');
    }

    void throwIfCancelled() {
      if (cancelToken.isCancelled || (isCancelled?.call() ?? false)) {
        throw const TranslationCancelledException();
      }
    }

    emit(currentJob, s.inspectLogOpeningEpub(path.basename(inputPath)));
    throwIfCancelled();

    final snapshot = await EpubIsolateWorker.loadInspectionSnapshot(
      inputPath,
      selectEntries: inspectionEntryPaths,
      isCancelled: () =>
          cancelToken.isCancelled || (isCancelled?.call() ?? false),
    );
    final Map<String, List<int>> files = snapshot.files;
    throwIfCancelled();

    final List<int>? containerBytes = files['META-INF/container.xml'];
    if (containerBytes == null) {
      throw const FormatException(
        'Invalid EPUB: META-INF/container.xml is missing.',
      );
    }

    final XmlDocument containerDocument = XmlDocument.parse(
      decodeEpubText(
        bytes: containerBytes,
        filePath: 'META-INF/container.xml',
        strict: true,
      ),
    );
    final XmlElement? rootFile = containerDocument.descendants
        .whereType<XmlElement>()
        .cast<XmlElement?>()
        .firstWhere(
          (XmlElement? element) => element?.name.local == 'rootfile',
          orElse: () => null,
        );
    if (rootFile == null) {
      throw const FormatException(
        'Invalid EPUB: META-INF/container.xml is missing a rootfile entry.',
      );
    }
    final String? opfPath = rootFile.getAttribute('full-path');
    if (opfPath == null || opfPath.isEmpty) {
      throw const FormatException(
        'Invalid EPUB: package document path is empty.',
      );
    }

    emit(
      currentJob.copyWith(
        progress: 0.1,
        currentChapter: path.basename(opfPath),
      ),
      s.inspectLogLocatedPackage(opfPath),
    );

    // P2-#24: re-check cancellation after the progress callback above: a
    // cancel that landed while the snapshot was decoded must surface as a
    // cancellation, not as a "no chapters" failure below.
    throwIfCancelled();

    // P-#47: parse the OPF once and share the document between spine
    // resolution and navigation validation below — each of them used to
    // re-parse it, and the ZIP worker parses it three more times via
    // inspectionEntryPaths.
    final XmlDocument opfDocument = _parseOpfDocument(files, opfPath);
    final ({List<String> chapterPaths, List<String> unresolvedIdRefs}) spine =
        _chapterPathsFromOpfDocument(opfDocument, opfPath);
    final List<String> chapterPaths = spine.chapterPaths;

    // The repack isolate strict-decodes the NCX while rendering navigation
    // metadata. Validate its encoding and XML here so a malformed NCX
    // fails loudly during inspection — before any API spend — instead of
    // killing the run after the whole translation was billed.
    _validateNavigationEncodings(files, opfPath, opfDocument);

    if (chapterPaths.isEmpty) {
      // P2-#24: a cancelled inspection must surface as a cancellation even
      // when the spine is empty — the user asked to stop, and the empty
      // spine may simply be where the cancel landed.
      throwIfCancelled();
      emit(
        currentJob.copyWith(
          status: TranslationJobStatus.failed,
          progress: 1,
          currentChapter: s.inspectProgressNoChapters,
        ),
        s.inspectLogNoChapters,
      );
      return InspectionResult(
        job: currentJob,
        chapters: const <InspectedChapter>[],
        warnings: <String>[
          for (final String idRef in spine.unresolvedIdRefs)
            'Spine itemref "$idRef" has no matching manifest item; skipped.',
        ],
      );
    }

    emit(
      currentJob.copyWith(
        progress: 0.2,
        currentChapter: s.inspectProgressSpineReady,
        totalFiles: chapterPaths.length,
      ),
      s.inspectLogFoundChapters(chapterPaths.length),
    );

    final publicationIdentifier = _publicationIdentifier(opfDocument);
    final sourceDigests = <String, String>{};
    final List<InspectedChapter> chapters = <InspectedChapter>[];
    final chapterEstimates = <ChapterEstimate>[];
    final List<String> missingChapterFiles = <String>[];
    int totalBlocks = 0;
    // Publish the first progress quickly, then amortize worker startup over
    // short files. Bound transfers by uncompressed bytes as well as file
    // count. A chapter larger than the limit gets a worker to itself.
    const maxBatchBytes = 128 * 1024;
    for (int start = 0; start < chapterPaths.length;) {
      throwIfCancelled();
      final int maxFiles = start == 0 ? 4 : 32;
      final batch = <String, List<int>>{};
      int totalBytes = 0;
      int end = start;
      while (end < chapterPaths.length && end - start < maxFiles) {
        final chapterPath = chapterPaths[end];
        final chapterBytes = files[chapterPath];
        final size = chapterBytes?.length ?? 0;
        if (end > start && totalBytes + size > maxBatchBytes) break;
        end++;
        totalBytes += size;
        if (chapterBytes == null) {
          missingChapterFiles.add(chapterPath);
        } else {
          batch[chapterPath] = chapterBytes;
        }
      }
      final indexed = batch.isEmpty
          ? (
              chapters: const <InspectedChapter>[],
              sourceDigests: const <String, String>{},
              estimates: const <ChapterEstimate>[],
            )
          : await EpubIsolateWorker.inspectChapterBatchCancellable(
              chapters: batch,
              extractor: _extractor,
              fingerprintChapters: publicationIdentifier == null,
              estimateChunkSize: estimateChunkSize,
              isCancelled: () =>
                  cancelToken.isCancelled || (isCancelled?.call() ?? false),
            );
      throwIfCancelled();
      sourceDigests.addAll(indexed.sourceDigests);
      chapterEstimates.addAll(indexed.estimates);
      int resultIndex = 0;
      for (int index = start; index < end; index += 1) {
        throwIfCancelled();
        final String chapterPath = chapterPaths[index];
        if (!batch.containsKey(chapterPath)) continue;
        final InspectedChapter chapter = indexed.chapters[resultIndex++];
        chapters.add(chapter);
        totalBlocks += chapter.blocks.length;
        emit(
          currentJob.copyWith(
            // Opening/package discovery already consumed the first 20%.
            progress: 0.2 + 0.8 * (index + 1) / chapterPaths.length,
            currentChapter: path.basename(chapterPath),
            completedFiles: index + 1,
            totalFiles: chapterPaths.length,
            totalBlocks: totalBlocks,
            status: TranslationJobStatus.running,
          ),
          s.inspectLogIndexedChapter(
            index + 1,
            chapterPaths.length,
            chapterPath,
          ),
        );
      }
      // P-#49: drop the processed chapter bytes from the snapshot as the
      // batches complete — retaining every selected chapter at once peaks
      // memory at the whole book. Navigation files (container/OPF/NCX) are
      // not chapter paths, so they are untouched.
      for (final String chapterPath in batch.keys) {
        files.remove(chapterPath);
      }
      start = end;
      throwIfCancelled();
    }

    final List<String> warnings = <String>[
      for (final String idRef in spine.unresolvedIdRefs)
        'Spine itemref "$idRef" has no matching manifest item; skipped.',
      for (final String missing in missingChapterFiles)
        'Chapter file missing from archive, skipped: $missing.',
    ];
    // A damaged spine with no surviving files is not a usable inspection;
    // partial loss still permits translating the surviving chapters below.
    if (chapterPaths.isNotEmpty && chapters.isEmpty) {
      const message =
          'All chapter files referenced by the spine are missing. / '
          '所有 spine 引用的章节文件均缺失。';
      warnings.add(message);
      inspectionStopwatch.stop();
      AppLogger.warn(message, tag: 'inspect');
      emit(
        currentJob.copyWith(
          status: TranslationJobStatus.failed,
          progress: 1,
          currentChapter: s.inspectProgressNoChapters,
        ),
        message,
      );
      return InspectionResult(
        job: currentJob,
        chapters: chapters,
        warnings: warnings,
      );
    }
    final sourceIdentity = EpubSourceIdentity(
      inputPath: path.absolute(inputPath),
      sha256: snapshot.fingerprint,
      reuseFingerprint: sha256
          .convert(
            utf8.encode(
              jsonEncode([
                opfPath,
                chapterPaths,
                if (publicationIdentifier != null)
                  ['package-identifier-v1', publicationIdentifier]
                else
                  [
                    'exact-spine-content-v1',
                    for (final name in chapterPaths) sourceDigests[name],
                  ],
              ]),
            ),
          )
          .toString(),
    );
    for (var index = 0; index < chapters.length; index++) {
      chapters[index] = chapters[index].copyWith(
        sourceIdentity: sourceIdentity,
      );
    }
    final TranslationJob inspectedJob = currentJob.copyWith(
      status: TranslationJobStatus.inspected,
      progress: 1,
      currentChapter: s.inspectProgressReady,
      completedFiles: chapterPaths.length,
      totalFiles: chapterPaths.length,
      totalBlocks: totalBlocks,
    );
    inspectionStopwatch.stop();
    emit(inspectedJob, s.inspectLogComplete(chapters.length));
    if (warnings.isNotEmpty) {
      const int maxShown = 8;
      final String shown = warnings.take(maxShown).join(' ');
      final String overflow = warnings.length > maxShown
          ? ' (+${warnings.length - maxShown} more)'
          : '';
      AppLogger.warn(
        'Inspection skipped ${warnings.length} spine entr${warnings.length == 1 ? 'y' : 'ies'} '
        'with missing files: $shown$overflow',
        tag: 'inspect',
      );
      emit(
        inspectedJob,
        'Warning: skipped ${warnings.length} chapter(s) referenced by the spine '
        'but missing from the archive: $shown$overflow. '
        'The remaining chapters can still be translated. / '
        '警告：spine 引用的 ${warnings.length} 个章节文件在 EPUB 中缺失，已跳过：$shown$overflow。'
        '其余章节仍可正常翻译。',
      );
    }
    emit(
      inspectedJob,
      s.inspectLogPerformance(
        _formatDuration(inspectionStopwatch.elapsed),
        chapters.length,
        totalBlocks,
      ),
    );
    return InspectionResult(
      job: inspectedJob,
      chapters: chapters,
      chapterEstimates: chapterEstimates,
      warnings: warnings,
    );
  }

  /// Selects inspection payloads in the ZIP worker using the same manifest
  /// resolution rules as the chapter and navigation validators below.
  ///
  /// Parses the OPF once and shares the document (P-#47): the spine
  /// resolver, the NCX resolver and the nav scan below each used to parse
  /// it separately.
  static Set<String> inspectionEntryPaths(
    Map<String, List<int>> files,
    String opfPath,
  ) {
    final XmlDocument opf = _parseOpfDocument(files, opfPath);
    final spine = _chapterPathsFromOpfDocument(opf, opfPath);
    final ncx = _ncxPathFromOpfDocument(opf, opfPath);
    final paths = <String>{...spine.chapterPaths, ?ncx};
    for (final item in opf.descendants.whereType<XmlElement>().where(
      (e) =>
          _isOpfManifestChild(e, 'item') &&
          (e.getAttribute('properties') ?? '')
              .split(RegExp(r'\s+'))
              .contains('nav'),
    )) {
      final href = item.getAttribute('href');
      if (href != null) {
        paths.add(_resolveManifestHref(path.posix.dirname(opfPath), href));
      }
    }
    return paths;
  }

  /// Public for stress tests and reuse by translator fingerprinting paths.
  static Future<Map<String, List<int>>> openArchiveFiles(
    String inputPath,
  ) async {
    final loaded = await EpubIsolateWorker.loadArchiveFiles(inputPath);
    return <String, List<int>>{
      for (final entry in loaded.entries)
        entry.key: List<int>.from(entry.value),
    };
  }

  /// Resolves the NCX path from OPF bytes the same way
  /// `EpubIsolateWorker.renderNavigationMetadata` does (spine `toc`
  /// attribute, falling back to the `application/x-dtbncx+xml` manifest
  /// item). Returns null when the OPF declares no NCX.
  ///
  /// The lookup intentionally mirrors the worker exactly, including the
  /// defensive URI decoding of the href: the inspect-phase sniff must see
  /// precisely the entry the repack isolate will decode, otherwise a book
  /// the worker handles fine could fail inspection spuriously.
  ///
  /// Public for reuse by the inspect-phase encoding sniff and by tests.
  static String? ncxPathFromOpfBytes({
    required Map<String, List<int>> files,
    required String opfPath,
  }) {
    final List<int>? opfBytes = files[opfPath];
    if (opfBytes == null) {
      return null;
    }
    return _ncxPathFromOpfDocument(
      XmlDocument.parse(
        decodeEpubText(bytes: opfBytes, filePath: opfPath, strict: true),
      ),
      opfPath,
    );
  }

  static String? _ncxPathFromOpfDocument(
    XmlDocument opfDocument,
    String opfPath,
  ) {
    final XmlElement? spine = opfDocument.descendants
        .whereType<XmlElement>()
        .cast<XmlElement?>()
        .firstWhere(
          (XmlElement? element) => element?.name.local == 'spine',
          orElse: () => null,
        );
    final String ncxId = spine?.getAttribute('toc') ?? '';
    // P2-#21: namespace-gated like _chapterPathsFromOpfDocument — a foreign-
    // namespace <item> with a colliding id must not hijack the NCX path.
    final items = opfDocument.descendants.whereType<XmlElement>().where(
      (item) => _isOpfManifestChild(item, 'item'),
    );
    final explicit = items
        .where(
          (item) =>
              ncxId.isNotEmpty &&
              item.getAttribute('id') == ncxId &&
              (item.getAttribute('href') ?? '').isNotEmpty,
        )
        .firstOrNull;
    final fallback = items
        .where(
          (item) =>
              item.getAttribute('media-type') == 'application/x-dtbncx+xml' &&
              (item.getAttribute('href') ?? '').isNotEmpty,
        )
        .firstOrNull;
    final String ncxHref = (explicit ?? fallback)?.getAttribute('href') ?? '';
    if (ncxHref.isEmpty) {
      return null;
    }
    // OPF manifest hrefs are URI-encoded while the archive entry names are
    // decoded; decode defensively so an encoded NCX file name
    // (`toc%E4%B8%AD.ncx`) resolves to the real entry. Mirrors
    // `EpubIsolateWorker.renderNavigationMetadata`.
    return path.posix.normalize(
      path.posix.join(path.posix.dirname(opfPath), _decodeNcxHref(ncxHref)),
    );
  }

  /// Percent-decodes an OPF manifest href, falling back to the raw value
  /// when it is not validly encoded.
  static String _decodeNcxHref(String raw) {
    try {
      return Uri.decodeFull(raw);
    } catch (_) {
      return raw;
    }
  }

  /// Validates NCX and EPUB 3 navigation encoding and XML before translation.
  ///
  /// The repack isolate strict-decodes the NCX while rendering navigation
  /// metadata; a non-UTF-8 NCX would otherwise fail the whole run AFTER
  /// every API call was billed, with no EPUB produced. Sniffing here fails
  /// loudly during inspection instead — before any paid work — and the
  /// `Unsupported text encoding` message routes to the non-retryable
  /// "convert to UTF-8 first" banner.
  ///
  /// Public for reuse and testing.
  static void validateNavigationEncodings({
    required Map<String, List<int>> files,
    required String opfPath,
  }) {
    final List<int>? opfBytes = files[opfPath];
    if (opfBytes == null) return;
    _validateNavigationEncodings(
      files,
      opfPath,
      XmlDocument.parse(
        decodeEpubText(bytes: opfBytes, filePath: opfPath, strict: true),
      ),
    );
  }

  static void _validateNavigationEncodings(
    Map<String, List<int>> files,
    String opfPath,
    XmlDocument opf,
  ) {
    final String? ncxPath = _ncxPathFromOpfDocument(opf, opfPath);
    final List<int>? ncxBytes = ncxPath == null ? null : files[ncxPath];
    if (ncxBytes != null) {
      XmlDocument.parse(
        decodeEpubText(bytes: ncxBytes, filePath: ncxPath!, strict: true),
      );
    }
    // EPUB 3 navigation is now rewritten at export too. Validate it before
    // any paid requests, including when it is absent from the spine.
    // P2-#21: namespace-gated like _chapterPathsFromOpfDocument.
    for (final item in opf.descendants.whereType<XmlElement>().where(
      (element) =>
          _isOpfManifestChild(element, 'item') &&
          (element.getAttribute('properties') ?? '')
              .split(RegExp(r'\s+'))
              .contains('nav'),
    )) {
      final href = item.getAttribute('href');
      if (href == null) continue;
      final navPath = _resolveManifestHref(path.posix.dirname(opfPath), href);
      final bytes = files[navPath];
      if (bytes != null) {
        XmlDocument.parse(
          decodeEpubText(bytes: bytes, filePath: navPath, strict: true),
        );
      }
    }
  }

  /// Resolves spine itemrefs to archive paths. Returns both the resolved
  /// chapter paths and the idrefs that had no matching manifest item, so
  /// callers can warn about damaged books instead of silently dropping
  /// chapters.
  static ({List<String> chapterPaths, List<String> unresolvedIdRefs})
  chapterPathsFromOpfBytes({
    required Map<String, List<int>> files,
    required String opfPath,
  }) {
    return _chapterPathsFromOpfDocument(
      _parseOpfDocument(files, opfPath),
      opfPath,
    );
  }

  /// Prefer an unambiguous Dublin Core identifier referenced by the package.
  static String? _publicationIdentifier(XmlDocument opf) {
    final package = opf.rootElement;
    final identifierRef = package.getAttribute('unique-identifier')?.trim();
    final identifiers = <String>[];
    if (identifierRef != null && identifierRef.isNotEmpty) {
      for (final metadata in package.childElements.where(
        (element) => element.name.local == 'metadata',
      )) {
        for (final element in metadata.childElements) {
          if (element.name.local == 'identifier' &&
              element.name.namespaceUri == 'http://purl.org/dc/elements/1.1/' &&
              element.getAttribute('id') == identifierRef) {
            identifiers.add(element.innerText.trim());
          }
        }
      }
    }
    return identifiers.length == 1 && identifiers.single.isNotEmpty
        ? identifiers.single
        : null;
  }

  /// Parses the OPF once for the document-based helpers below (P-#47).
  /// Throws the same [FormatException] as [chapterPathsFromOpfBytes] when
  /// the entry is missing from the snapshot.
  static XmlDocument _parseOpfDocument(
    Map<String, List<int>> files,
    String opfPath,
  ) {
    final List<int>? opfBytes = files[opfPath];
    if (opfBytes == null) {
      throw FormatException(
        'Invalid EPUB: package document not found at $opfPath.',
      );
    }
    return XmlDocument.parse(
      decodeEpubText(bytes: opfBytes, filePath: opfPath, strict: true),
    );
  }

  /// The OPF package namespace. Manifest entries are honored in this
  /// namespace, or when the document declares no namespace at all (some
  /// tools emit bare `<package>` documents, which existing tests cover).
  static const String _opfNamespaceUri = 'http://www.idpf.org/2007/opf';

  /// True for a [localName] element in the OPF namespace (or a
  /// namespace-less document) whose parent is the `<manifest>` element
  /// (P2-#21): matching every descendant by bare local name let a
  /// foreign-namespace element with a colliding id overwrite the real
  /// chapter in the manifest map.
  static bool _isOpfManifestChild(XmlElement element, String localName) {
    if (element.name.local != localName) return false;
    final String? ns = element.name.namespaceUri;
    if (ns != null && ns != _opfNamespaceUri) return false;
    final XmlNode? parent = element.parent;
    if (parent is! XmlElement || parent.name.local != 'manifest') {
      return false;
    }
    final String? parentNs = parent.name.namespaceUri;
    return parentNs == null || parentNs == _opfNamespaceUri;
  }

  /// Only direct OPF (or legacy namespace-less) spine children are entries.
  static bool _isOpfSpineChild(XmlElement element, String localName) {
    if (element.name.local != localName) return false;
    final String? ns = element.name.namespaceUri;
    if (ns != null && ns != _opfNamespaceUri) return false;
    final XmlNode? parent = element.parent;
    if (parent is! XmlElement || parent.name.local != 'spine') {
      return false;
    }
    final String? parentNs = parent.name.namespaceUri;
    return parentNs == null || parentNs == _opfNamespaceUri;
  }

  static ({List<String> chapterPaths, List<String> unresolvedIdRefs})
  _chapterPathsFromOpfDocument(XmlDocument opfDocument, String opfPath) {
    final String opfDirectory = path.posix.dirname(opfPath);

    final Map<String, String> manifest = <String, String>{};
    final Map<String, String> mediaTypes = <String, String>{};
    for (final XmlElement item
        in opfDocument.descendants.whereType<XmlElement>()) {
      if (!_isOpfManifestChild(item, 'item')) {
        continue;
      }
      final String? id = item.getAttribute('id');
      final String? href = item.getAttribute('href');
      if (id == null || href == null) {
        continue;
      }
      manifest[id] = _resolveManifestHref(opfDirectory, href);
      mediaTypes[id] =
          item.getAttribute('media-type')?.trim().toLowerCase() ?? '';
    }

    final List<String> chapterPaths = <String>[];
    final Set<String> seenChapterPaths = <String>{};
    final List<String> unresolvedIdRefs = <String>[];
    for (final XmlElement itemRef
        in opfDocument.descendants.whereType<XmlElement>()) {
      if (!_isOpfSpineChild(itemRef, 'itemref')) {
        continue;
      }
      final String? idRef = itemRef.getAttribute('idref');
      final String? chapterPath = idRef == null ? null : manifest[idRef];
      if (chapterPath == null) {
        if (idRef != null) {
          unresolvedIdRefs.add(idRef);
        }
        continue;
      }
      final String mediaType = mediaTypes[idRef] ?? '';
      if (_isXhtmlMediaType(mediaType) ||
          (mediaType.isEmpty && _isHtmlDocument(chapterPath))) {
        // A damaged or converter-generated spine may reference the same file
        // twice (duplicate idref, or two idrefs normalizing to one href).
        // Without dedup the chapter would be inspected and translated twice,
        // doubling API cost and inflating progress.
        if (seenChapterPaths.add(chapterPath)) {
          chapterPaths.add(chapterPath);
        } else {
          AppLogger.debug(
            'Skipping duplicate spine entry for $chapterPath.',
            tag: 'inspect',
          );
        }
      }
    }
    return (chapterPaths: chapterPaths, unresolvedIdRefs: unresolvedIdRefs);
  }

  static bool _isHtmlDocument(String filePath) {
    final String lower = filePath.toLowerCase();
    return lower.endsWith('.html') ||
        lower.endsWith('.xhtml') ||
        lower.endsWith('.htm');
  }

  /// Matches `application/xhtml+xml`, ignoring any `;`-suffixed parameters
  /// (e.g. `application/xhtml+xml; charset=utf-8`) and surrounding
  /// whitespace, case-insensitively. A bare `text/html` is intentionally
  /// NOT accepted: the EPUB spec requires XHTML content documents in the
  /// spine, and accepting `text/html` could pull non-chapter resources
  /// (ad/analytics pages) into translation.
  static bool _isXhtmlMediaType(String mediaType) {
    final String base = mediaType.split(';').first.trim().toLowerCase();
    return base == 'application/xhtml+xml';
  }

  static String _resolveManifestHref(String opfDirectory, String href) {
    final String hrefPath = href.split('#').first.split('?').first;
    String decodedHref;
    try {
      decodedHref = Uri.decodeFull(hrefPath);
    } catch (_) {
      // A literal '%' (e.g. "100%.xhtml") is not a valid escape sequence;
      // keep the original href instead of failing the whole inspection.
      decodedHref = hrefPath;
    }
    return path.posix.normalize(path.posix.join(opfDirectory, decodedHref));
  }

  static String _formatDuration(Duration duration) {
    final int milliseconds = duration.inMilliseconds;
    if (milliseconds < 1000) {
      return '${milliseconds}ms';
    }
    if (milliseconds < 60000) {
      return '${(milliseconds / 1000).toStringAsFixed(2)}s';
    }
    final int minutes = duration.inMinutes;
    final int seconds = duration.inSeconds.remainder(60);
    return '${minutes}m ${seconds}s';
  }
}
