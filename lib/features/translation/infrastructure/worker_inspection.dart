part of 'epub_isolate_worker.dart';

const String _opfNamespaceUri = 'http://www.idpf.org/2007/opf';

/// Mirrors `EpubInspector._isOpfManifestChild`: only matches OPF-manifest
/// `<item>` elements, so a foreign-namespace `<item>` cannot hijack the
/// nav/NCX lookup during repack (B-1).
bool _isOpfManifestChild(xml.XmlElement element, String localName) {
  if (element.name.local != localName) return false;
  final String? ns = element.name.namespaceUri;
  if (ns != null && ns != _opfNamespaceUri) return false;
  final xml.XmlNode? parent = element.parent;
  if (parent is! xml.XmlElement || parent.name.local != 'manifest') {
    return false;
  }
  final String? parentNs = parent.name.namespaceUri;
  return parentNs == null || parentNs == _opfNamespaceUri;
}

// Keep the potentially expensive selector interruptible without killing the
// isolate that owns the open archive. Only the inspected metadata crosses
// into the selector worker.
Set<String> Function(void Function(int, int)) _inspectionSelection(
  Set<String> Function(Map<String, List<int>>, String) selectEntries,
  Map<String, List<int>> files,
  String opfPath,
) =>
    (_) => selectEntries(files, opfPath);

InspectedChapterBatch Function(void Function(int, int)) _chapterOperation(
  Map<String, List<int>> chapters,
  EpubHtmlExtractor extractor,
  bool fingerprintChapters,
  int? estimateChunkSize,
) => (_) {
  final inspected = [
    for (final entry in chapters.entries)
      extractor.inspectChapterBytes(chapterPath: entry.key, bytes: entry.value),
  ];
  return (
    chapters: inspected,
    sourceDigests: {
      if (fingerprintChapters)
        for (final entry in chapters.entries)
          entry.key: sha256.convert(entry.value).toString(),
    },
    // Plan here while the sources are already on the cancellable worker.
    // A restored draft may include chapters not selected by default.
    estimates: [
      if (estimateChunkSize != null)
        for (final chapter in inspected)
          ChapterEstimate.measure(chapter, estimateChunkSize),
    ],
  );
};

String? _readBookTitleSync(
  String inputPath, {
  String? expectedSourceFingerprint,
  int? limitBytesOverride,
}) {
  final OpenedEpubArchive opened = _openEpubArchive(
    inputPath,
    expectedSourceFingerprint,
  );
  try {
    final archive = opened.archive;
    final containerFile = archive.find('META-INF/container.xml');
    if (containerFile == null || !containerFile.isFile) return null;
    final container = xml.XmlDocument.parse(
      decodeEpubText(
        bytes: _fileBytes(
          containerFile,
          inputPath: inputPath,
          limitBytesOverride: limitBytesOverride,
        ),
        filePath: 'META-INF/container.xml',
        strict: true,
      ),
    );
    final opfPath = container.descendants
        .whereType<xml.XmlElement>()
        .where((e) => e.name.local == 'rootfile')
        .firstOrNull
        ?.getAttribute('full-path');
    if (opfPath == null || opfPath.isEmpty) return null;
    final opfFile = archive.find(opfPath);
    if (opfFile == null || !opfFile.isFile) return null;
    final opf = xml.XmlDocument.parse(
      decodeEpubText(
        bytes: _fileBytes(
          opfFile,
          inputPath: inputPath,
          limitBytesOverride: limitBytesOverride,
        ),
        filePath: opfPath,
        strict: true,
      ),
    );
    final title = opf.descendants
        .whereType<xml.XmlElement>()
        .where(
          (e) =>
              e.name.local == 'title' &&
              e.name.namespaceUri == 'http://purl.org/dc/elements/1.1/',
        )
        .firstOrNull
        ?.innerText
        .trim();
    return title == null || title.isEmpty ? null : title;
  } on EpubDecompressionLimitException {
    // P2-#14: a zip-bomb guard tripping while reading the title must
    // fail loudly, not degrade into "the book has no title" — swallowing
    // it here would let a malicious archive continue into translation.
    rethrow;
  } catch (_) {
    return null;
  } finally {
    opened.closeSync();
  }
}
