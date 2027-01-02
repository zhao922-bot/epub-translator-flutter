import 'dart:math';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'package:dio/dio.dart';
import 'package:meta/meta.dart';
import 'package:html/dom.dart' as dom;
import 'package:path/path.dart' as path;
import 'package:xml/xml.dart' as xml;

import '../../domain/models/inspected_chapter.dart';
import '../../domain/models/translation_config.dart';
import '../../domain/repositories/translation_repository.dart';
import '../../../../shared/localization/app_messages.dart';
import '../epub_isolate_worker.dart';
import 'epub_html_extractor.dart';
import 'epub_dom.dart';
import 'epub_xml_characters.dart';
import 'epub_xml_names.dart';
import 'epub_navigation.dart';
import '../../domain/planning/epub_semantics.dart';
import 'epub_source_guard.dart';
import 'proper_name_normalizer.dart';
import 'protected_anchor_text_slots.dart';
import 'xhtml_html_compatibility.dart';

/// Renders translated chapters and writes a new EPUB via isolate ZIP work.
class EpubRepacker {
  EpubRepacker({EpubHtmlExtractor? extractor, this.requireNewOutput = true})
    : _extractor = extractor ?? const EpubHtmlExtractor();

  final EpubHtmlExtractor _extractor;

  /// Protect editions created between path selection and the final commit.
  final bool requireNewOutput;

  static const String _xhtmlNamespace = 'http://www.w3.org/1999/xhtml';
  static final RegExp _possibleHeading = RegExp(
    '<(?:$epubXmlNcName:)?h[1-6](?=[\\s/>])',
    caseSensitive: false,
    unicode: true,
  );

  /// Chapter-scoped key for a degraded block. Block ids restart per chapter
  /// (`p-1` exists in nearly every chapter), so a bare block id would collide
  /// across chapters and mis-mark innocent blocks as untranslated.
  /// [EpubChapterTranslator] records degradation with this key and passes the
  /// accumulated set back here for the final render.
  static String degradedKeyForBlock({
    required String chapterPath,
    required String blockId,
  }) {
    return '$chapterPath\u0000$blockId';
  }

  static const String _cjkCompatibilityStyleTitle =
      'EPUB Translator CJK compatibility';
  static const String _cjkCompatibilityCss = '''
body.epub-translator-cjk {
  line-height: 1.65;
  color: inherit;
  background-color: transparent;
  font-family: inherit;
}
body.epub-translator-cjk p,
body.epub-translator-cjk li,
body.epub-translator-cjk blockquote,
body.epub-translator-cjk dt,
body.epub-translator-cjk dd,
body.epub-translator-cjk h1,
body.epub-translator-cjk h2,
body.epub-translator-cjk h3,
body.epub-translator-cjk h4,
body.epub-translator-cjk h5,
body.epub-translator-cjk h6,
body.epub-translator-cjk div,
body.epub-translator-cjk span,
body.epub-translator-cjk td,
body.epub-translator-cjk th {
  color: inherit;
  font-family: inherit;
}
body.epub-translator-cjk p,
body.epub-translator-cjk li,
body.epub-translator-cjk blockquote,
body.epub-translator-cjk dt,
body.epub-translator-cjk dd { line-height: 1.65; }
body.epub-translator-cjk h1,
body.epub-translator-cjk h2,
body.epub-translator-cjk h3,
body.epub-translator-cjk h4,
body.epub-translator-cjk h5,
body.epub-translator-cjk h6 { border-color: currentColor !important; }
body.epub-translator-cjk .epub-translator-anchor-marker {
  color: inherit !important;
  text-decoration: none !important;
  border-bottom: 0 !important;
}
/* Bilingual mode: translated paragraphs are appended right after the
 * source text. Give them a subtle visual cue (a thin leading rule) so
 * readers can tell translation apart from source without overriding the
 * book's own typography. 双语模式：译文段落跟在原文后，用细竖线做低调区分，
 * 不覆盖书籍原有排版。 */
body.epub-translator-cjk [data-translation="true"],
body.epub-translator-cjk .epub-translator-translation {
  border-left: 0.18em solid #8a8a8a;
  padding-left: 0.6em;
  margin-top: 0.5em;
}
''';

  Map<String, String> renderNavigationMetadataForTest({
    required Map<String, List<int>> archiveFiles,
    required List<InspectedChapter> chapters,
    required String targetLanguage,
  }) {
    final labelsByPath = _navigationLabels(chapters);
    return EpubIsolateWorker.renderNavigationMetadata(
      archiveFiles: archiveFiles,
      labelsByPath: labelsByPath,
      languageTag: _languageTagForTarget(targetLanguage),
    );
  }

  String synchronizeHtmlTocForTest({
    required String tocPath,
    required String tocHtml,
    required List<InspectedChapter> chapters,
    String targetLanguage = 'Chinese',
  }) {
    final Map<String, String> rendered = <String, String>{tocPath: tocHtml};
    _synchronizeHtmlTocLabels(
      rendered,
      chapters,
      labelsByPath: _navigationLabels(chapters),
      targetLanguage: targetLanguage,
    );
    return rendered[tocPath]!;
  }

  Future<void> writeTranslatedEpub({
    required String inputPath,
    required String outputFilePath,
    required TranslationConfig config,
    required List<InspectedChapter> chapters,
    CancelToken? cancelToken,
    bool Function()? isCancelled,
    Set<String> degradedBlockIds = const <String>{},
    String? translatedTitle,
    void Function(int completedChapters, int totalChapters)? onProgress,
    Set<String> reviewChapterPaths = const {},
    Map<String, Object?>? reviewSnapshots,
  }) async {
    void throwIfCancelled() {
      if (cancelToken?.isCancelled == true || (isCancelled?.call() ?? false)) {
        throw const TranslationCancelledException();
      }
    }

    throwIfCancelled();
    final prepared = await EpubIsolateWorker.prepareWithProgress(
      operation: _preparationOperation(
        chapters,
        config,
        degradedBlockIds,
        reviewChapterPaths,
      ),
      isCancelled: () =>
          cancelToken?.isCancelled == true || (isCancelled?.call() ?? false),
      onProgress: onProgress,
    );
    throwIfCancelled();
    reviewSnapshots?.addAll(prepared.review);
    final outputHashes = reviewSnapshots == null ? null : <String, String>{};
    final bool committed;
    try {
      committed = await EpubIsolateWorker.writeTranslatedEpub(
        inputPath: inputPath,
        outputFilePath: outputFilePath,
        translatedHtmlByPath: prepared.html,
        navigationLabelsByPath: prepared.labels,
        navigationLanguageTag: _languageTagForTarget(config.targetLanguage),
        bilingual: config.bilingual,
        expectedSourceFingerprint: sourceIdentityForChapters(chapters)?.sha256,
        translatedTitle: translatedTitle,
        outputHtmlHashes: outputHashes,
        requireNewOutput: requireNewOutput,
        shouldCommit: () =>
            !(cancelToken?.isCancelled == true ||
                (isCancelled?.call() ?? false)),
        lockedMessage: (String outputPath, String tempPath) => AppStrings(
          config.uiLanguage,
        ).outputFileLockedAtCommit(outputPath, tempPath),
      );
    } on InputFileLockedException catch (error) {
      throw StateError(
        AppStrings(config.uiLanguage).inputFileLocked(error.inputPath),
      );
    } on EpubDecompressionLimitException {
      throw StateError(
        AppStrings(config.uiLanguage).epubDecompressionLimit(inputPath),
      );
    }
    if (!committed) {
      throw const TranslationCancelledException();
    }
    // Packaging may normalize EPUB2 bilingual markers or navigation. Bind
    // review snapshots to those final bytes, without rereading the archive.
    for (final entry
        in outputHashes?.entries ?? const <MapEntry<String, String>>[]) {
      final snapshot = reviewSnapshots?[entry.key];
      if (snapshot is Map<String, Object?>) {
        snapshot['baseHtmlSha256'] = entry.value;
      }
    }
    // Cancellation after commit must not report visible output as aborted.
  }

  // Construct the sendable closure in a scope without UI callbacks/tokens.
  ({
    Map<String, String> html,
    Map<String, String> labels,
    Map<String, Object?> review,
  })
  Function(void Function(int, int))
  _preparationOperation(
    List<InspectedChapter> chapters,
    TranslationConfig config,
    Set<String> degradedBlockIds,
    Set<String> reviewChapterPaths,
  ) => (reportProgress) {
    final ProperNameBookState properNameState =
        ProperNameNormalizer.bookState();
    final Map<String, String> translatedHtmlByPath = <String, String>{};
    final navigationLabelsByPath = <String, String>{};
    final review = <String, Object?>{};
    int completedChapters = 0;
    reportProgress(0, chapters.length);
    for (final InspectedChapter chapter in chapters) {
      if (reviewChapterPaths.contains(chapter.path) ||
          (reviewChapterPaths.isNotEmpty && _isTocLikeChapter(chapter))) {
        review[chapter.path] = {
          'originalHtml': chapter.originalHtml,
          'includeInTranslation': chapter.includeInTranslation,
          'translations': {
            for (final block in chapter.blocks)
              if (block.translatedHtml != null) block.id: block.translatedHtml,
          },
          'countedNames': properNameState.countedNames.toList(),
          'degraded': degradedBlockIds
              .where((k) => k.startsWith('${chapter.path}\u0000'))
              .toList(),
        };
      }
      if (!chapter.includeInTranslation) {
        reportProgress(++completedChapters, chapters.length);
        continue;
      }
      translatedHtmlByPath[chapter.path] = renderTranslatedChapter(
        chapter: chapter,
        bilingual: config.bilingual,
        targetLanguage: config.targetLanguage,
        lockedGlossary: config.lockedGlossary,
        properNameState: properNameState,
        degradedBlockIds: degradedBlockIds,
        navigationLabels: navigationLabelsByPath,
      );
      reportProgress(++completedChapters, chapters.length);
    }
    _synchronizeHtmlTocLabels(
      translatedHtmlByPath,
      chapters,
      labelsByPath: navigationLabelsByPath,
      targetLanguage: config.targetLanguage,
      bilingual: config.bilingual,
    );
    // Navigation metadata (OPF language + translated NCX labels) is rendered
    // inside the isolate from the same decoded archive, so the whole book is
    // never loaded into the main isolate just to read three small XML files.
    _validateXmlReplacements(translatedHtmlByPath);
    // Compare the actual rendered nodes after navigation synchronization,
    // keeping the earlier fallback event separate from the exported content.
    for (final chapter in chapters) {
      final snapshot = review[chapter.path];
      final rendered = translatedHtmlByPath[chapter.path];
      if (snapshot is! Map<String, Object?> || rendered == null) continue;
      final degraded = chapter.blocks
          .where(
            (b) => degradedBlockIds.contains(
              degradedKeyForBlock(chapterPath: chapter.path, blockId: b.id),
            ),
          )
          .toList();
      if (degraded.isEmpty) continue;
      final originals = _extractor.extractTranslatableTextElements(
        XhtmlHtmlCompatibility.parseDocument(chapter.originalHtml),
      );
      final document = XhtmlHtmlCompatibility.parseDocument(rendered);
      final preceding = <dom.Element?>[];
      void walk(dom.Node node) {
        final siblings = node.nodes;
        for (var i = 0; i < siblings.length; i++) {
          final child = siblings[i];
          if (child is dom.Comment && child.data?.trim() == 'UNTRANSLATED') {
            var j = i - 1;
            while (j >= 0 &&
                siblings[j] is dom.Text &&
                (siblings[j] as dom.Text).data.trim().isEmpty) {
              j--;
            }
            preceding.add(
              j >= 0 && siblings[j] is dom.Element
                  ? siblings[j] as dom.Element
                  : null,
            );
          } else {
            walk(child);
          }
        }
      }

      walk(document);
      String normalized(String text) =>
          text.replaceAll(RegExp(r'\s+'), ' ').trim();
      snapshot['finalDegradedBlocks'] = {
        for (var i = 0; i < degraded.length; i++)
          degraded[i].id:
              preceding.length != degraded.length ||
                  preceding[i] == null ||
                  chapter.blocks.indexOf(degraded[i]) >= originals.length
              ? 'unknown'
              : normalized(preceding[i]!.text) ==
                    normalized(
                      originals[chapter.blocks.indexOf(degraded[i])].text,
                    )
              ? 'sourceRetained'
              : 'modifiedNeedsReview',
      };
    }
    for (final e in review.entries) {
      (e.value as Map<String, Object?>)['baseHtmlSha256'] = sha256
          .convert(
            utf8.encode(
              translatedHtmlByPath[e.key] ??
                  (e.value as Map)['originalHtml'] as String,
            ),
          )
          .toString();
    }
    return (
      html: translatedHtmlByPath,
      labels: navigationLabelsByPath,
      review: review,
    );
  };

  void synchronizeReviewNavigation(
    Map<String, String> rendered,
    List<InspectedChapter> chapters,
    Map<String, String> labels,
    TranslationConfig config,
  ) => _synchronizeHtmlTocLabels(
    rendered,
    chapters,
    labelsByPath: labels,
    targetLanguage: config.targetLanguage,
    bilingual: config.bilingual,
  );

  String renderTranslatedChapter({
    required InspectedChapter chapter,
    required bool bilingual,
    String targetLanguage = 'Chinese',
    String lockedGlossary = '',
    ProperNameBookState? properNameState,
    Set<String> degradedBlockIds = const <String>{},
    Map<String, String>? navigationLabels,
  }) {
    validateEpubMarkupDepth(chapter.originalHtml);
    final nameMappings = ProperNameNormalizer.compileGlossary(lockedGlossary);
    final dom.Document document = XhtmlHtmlCompatibility.parseDocument(
      chapter.originalHtml,
    );
    final prefixedRoot = _prefixedXhtmlRoot(document, chapter.originalHtml);
    final chapterRoot = prefixedRoot ?? document.documentElement;
    final List<dom.Element> targets = _extractor
        .extractTranslatableTextElements(document);
    navigationLabels?.addAll(
      _navigationLabels(
        [chapter],
        sourceElementsByChapter: {chapter.path: targets},
      ),
    );
    final int count = min(targets.length, chapter.blocks.length);
    final languageTag = _languageTagForTarget(targetLanguage);
    bool containsCjkTranslation = false;
    bool hasTranslation = false;
    final replacementsByParent =
        Map<dom.Node, Map<dom.Node, List<dom.Node>>>.identity();
    for (int index = 0; index < count; index += 1) {
      final dom.Element target = targets[index];
      final ExtractedBlock block = chapter.blocks[index];
      final String translatedHtml = block.translatedHtml?.trim() ?? '';
      if (translatedHtml.isEmpty) {
        continue;
      }
      validateEpubMarkupDepth(translatedHtml);
      hasTranslation = true;
      final isDegraded = degradedBlockIds.contains(
        degradedKeyForBlock(chapterPath: chapter.path, blockId: block.id),
      );
      final parent = target.parentNode;
      final container = _replacementContainerFor(target);
      final fragment = XhtmlHtmlCompatibility.parseFragment(
        translatedHtml,
        container: container,
      );
      // Whitespace can be significant through inherited/external CSS.
      // Keep the original text nodes throughout typography and labeling.
      final hasCjk = _containsCjk(fragment.text ?? '');
      containsCjkTranslation =
          containsCjkTranslation || hasCjk || _containsCjk(translatedHtml);
      if (parent != null &&
          !isDegraded &&
          nameMappings.isEmpty &&
          prefixedRoot == null &&
          languageTag != null &&
          target.localName == 'p' &&
          fragment.nodes.length == 1 &&
          _isInlineParagraph(fragment.nodes.first) &&
          _isInlineParagraph(target)) {
        final paragraph = fragment.nodes.first as dom.Element;
        if (paragraph.nodes.every((node) => node is dom.Text) &&
            paragraph.attributes.keys.every((key) => key == 'id')) {
          if (bilingual) {
            paragraph.attributes.remove('id');
            paragraph.attributes['data-translation'] = 'true';
          }
          paragraph.attributes['lang'] = languageTag;
          paragraph.attributes['xml:lang'] = languageTag;
        } else {
          if (hasCjk) _normalizeCjkInitialTypography(fragment);
          if (bilingual) _markBilingual(fragment, languageTag);
          _applyTranslationLanguage(fragment, target, languageTag);
        }
        fragment.nodes.clear();
        (replacementsByParent[parent] ??= Map.identity())[target] = [
          if (bilingual) ...[
            EpubSemantics.cloneWithBindings(target),
            dom.Text('\n'),
          ],
          paragraph,
        ];
        continue;
      }
      if (hasCjk) _normalizeCjkInitialTypography(fragment);
      final normalizedTranslation = hasCjk
          ? fragment.outerHtml
          : translatedHtml;
      String translationPart = bilingual
          ? _sanitizeForBilingual(
              _safelyUnwrapReplacementForStructuralTag(
                target,
                normalizedTranslation,
              ),
              container: container,
              languageTag: isDegraded ? null : languageTag,
            )
          : _safelyUnwrapReplacementForStructuralTag(
              target,
              normalizedTranslation,
            );
      if (!nameMappings.isEmpty) {
        // The normalizer only ever sees the translation: in bilingual mode
        // the source paragraphs must stay byte-identical, and the
        // first-occurrence book state advances on translation hits alone.
        translationPart = nameMappings.normalizeHtml(
          translationPart,
          targetLanguage: targetLanguage,
          state: properNameState,
        );
      }
      if (languageTag != null && !isDegraded) {
        translationPart = _labelTranslationLanguage(
          translationPart,
          target,
          languageTag,
        );
      }
      var replacement = bilingual
          ? (const {
                  'li',
                  'td',
                  'th',
                  'caption',
                  'summary',
                  'figcaption',
                }.contains(EpubHtmlExtractor.tagLocalName(target))
                ? _bilingualStructuralItem(target, translationPart)
                : '${EpubSemantics.sourceHtmlWithBindings(target)}\n$translationPart')
          : translationPart;
      if (isDegraded) {
        // This block fell back to source/partial content. Leave an HTML
        // comment so the untranslated paragraph can be located in the EPUB
        // source. It trails all replacement nodes, including structural
        // wrappers, so the marker stays next to its degraded block.
        replacement = '$replacement<!-- UNTRANSLATED -->';
      }
      if (parent != null) {
        final nodes = _replacementNodes(target, replacement);
        if (nodes.isNotEmpty) {
          (replacementsByParent[parent] ??= Map.identity())[target] = nodes;
        }
      }
    }
    // Rebuild each sibling list once, keeping whitespace, comments and
    // untranslated nodes in their original positions. Detach before addAll
    // so the DOM library does not search/remove every retained sibling.
    for (final entry in replacementsByParent.entries) {
      final nodes = <dom.Node>[
        for (final node in entry.key.nodes)
          ...entry.value[node] ?? <dom.Node>[node],
      ];
      entry.key.nodes
        ..clear()
        ..addAll(nodes);
    }
    if (hasTranslation && !bilingual && languageTag != null) {
      // Keep the original inherited language for unselected / degraded text.
      // Each translated block carries its own target-language override.
      final body = prefixedRoot == null
          ? document.body
          : prefixedRoot.children
                .where(
                  (element) =>
                      EpubHtmlExtractor.tagLocalName(element) == 'body',
                )
                .firstOrNull;
      final originalLanguage =
          chapterRoot?.attributes['xml:lang'] ??
          chapterRoot?.attributes['lang'];
      if (body != null &&
          originalLanguage != null &&
          !body.attributes.containsKey('lang') &&
          !body.attributes.containsKey('xml:lang')) {
        body.attributes['lang'] = originalLanguage;
        body.attributes['xml:lang'] = originalLanguage;
      }
      chapterRoot?.attributes['lang'] = languageTag;
      chapterRoot?.attributes['xml:lang'] = languageTag;
    }
    if (containsCjkTranslation) {
      _applyCjkReadingCompatibility(document, prefixedRoot: prefixedRoot);
    }
    return _serializeChapter(
      document,
      chapterPath: chapter.path,
      prefixedRoot: prefixedRoot,
    );
  }

  /// HTML parsing nests a qualified XHTML root inside a synthesized html/body.
  /// Only a valid XML source with the XHTML namespace opts into root recovery.
  dom.Element? _prefixedXhtmlRoot(dom.Document document, String originalHtml) =>
      epubPrefixedXhtmlRoot(document, originalHtml);

  String _serializeChapter(
    dom.Document document, {
    required String chapterPath,
    dom.Element? prefixedRoot,
  }) {
    final output = XhtmlHtmlCompatibility.normalizeForXhtmlOutput(
      prefixedRoot?.outerHtml ?? document.outerHtml,
    );
    if (prefixedRoot != null) {
      _validateXmlReplacements({
        chapterPath: output,
      }, requireXhtmlNamespace: true);
    }
    return output;
  }

  /// Preserve list numbering and the table grid (including row/col spans).
  /// Translations are content inside the original structural element.
  String _bilingualStructuralItem(dom.Element source, String translationHtml) {
    final dom.Element item = EpubSemantics.cloneWithBindings(source);
    final String sourceTag = EpubHtmlExtractor.tagLocalName(source);
    final dom.DocumentFragment fragment = XhtmlHtmlCompatibility.parseFragment(
      translationHtml,
      container: _replacementContainerFor(source),
    );
    for (final dom.Node node in fragment.nodes.toList()) {
      if (node is dom.Element &&
          EpubHtmlExtractor.tagLocalName(node) == sourceTag) {
        final dom.Element translation = dom.Element.tag(
          // EPUB 2 captions accept inline content only. A span is also valid
          // in EPUB 3 and retains the same translation language/style marks.
          _qualifiedTagName(
            source,
            sourceTag == 'summary' || sourceTag == 'caption' ? 'span' : 'div',
          ),
        );
        translation.attributes.addAll(node.attributes);
        translation.attributes.remove('value');
        translation.attributes.remove('rowspan');
        translation.attributes.remove('colspan');
        translation.attributes.remove('headers');
        translation.attributes.remove('scope');
        translation.nodes.addAll(node.nodes.toList());
        item.append(translation);
      } else {
        item.nodes.add(node);
      }
    }
    return item.outerHtml;
  }

  String _labelTranslationLanguage(
    String markup,
    dom.Element target,
    String languageTag,
  ) {
    final fragment = XhtmlHtmlCompatibility.parseFragment(
      markup,
      container: _replacementContainerFor(target),
    );
    _applyTranslationLanguage(fragment, target, languageTag);
    return fragment.outerHtml;
  }

  void _applyTranslationLanguage(
    dom.DocumentFragment fragment,
    dom.Element target,
    String languageTag,
  ) {
    // A bare-text API response also needs a local language boundary.
    for (final node in fragment.nodes.toList()) {
      if (node is dom.Text && node.data.trim().isNotEmpty) {
        final wrapper = dom.Element.tag(epubQualifiedName(target, 'span'));
        final index = fragment.nodes.indexOf(node);
        node.remove();
        wrapper.nodes.add(node);
        fragment.nodes.insert(index, wrapper);
      }
    }
    final sources = <dom.Element, dom.Element>{};
    void align(dom.Element source, dom.Element translated) {
      if (source.localName != translated.localName) return;
      sources[translated] = source;
      final translatedChildren = translated.children;
      bool sameTags(List<dom.Element> children) =>
          children.length == translatedChildren.length &&
          List.generate(children.length, (i) => i).every(
            (i) => children[i].localName == translatedChildren[i].localName,
          );
      var sourceChildren = source.children.toList();
      if (!sameTags(sourceChildren)) {
        // CJK preparation unwraps decorative spans. Align promoted children
        // with their original nodes, retaining the original text and lang.
        Iterable<dom.Element> promoted(dom.Element child) sync* {
          final letters = child.text.replaceAll(RegExp('[^A-Za-z]'), '');
          final decorative =
              child.localName == 'span' &&
              !child.attributes.containsKey('id') &&
              !child.attributes.containsKey('name') &&
              !_isNonProseElement(child) &&
              !_isInsideFootnoteMarkerAnchor(child) &&
              child.classes.any(
                (token) =>
                    token.toLowerCase().startsWith('dropcap') ||
                    (_isInitialSmallCapsClass(token) &&
                        letters.isNotEmpty &&
                        letters == letters.toUpperCase()),
              );
          if (decorative) {
            for (final nested in child.children) {
              yield* promoted(nested);
            }
          } else {
            yield child;
          }
        }

        final flattened = sourceChildren.expand(promoted).toList();
        if (sameTags(flattened)) sourceChildren = flattened;
      }
      if (sourceChildren.length == translatedChildren.length &&
          List.generate(sourceChildren.length, (i) => i).every(
            (i) =>
                sourceChildren[i].localName == translatedChildren[i].localName,
          )) {
        for (var i = 0; i < sourceChildren.length; i++) {
          align(sourceChildren[i], translatedChildren[i]);
        }
      } else {
        // A removed decorative span must not shift the remaining em/a/etc.
        // Match unchanged sibling groups in order, never by displayed text.
        for (final tag
            in translatedChildren.map((child) => child.localName).toSet()) {
          final original = sourceChildren
              .where((child) => child.localName == tag)
              .toList();
          final output = translatedChildren
              .where((child) => child.localName == tag)
              .toList();
          if (original.length == output.length) {
            for (var i = 0; i < original.length; i++) {
              align(original[i], output[i]);
            }
          }
        }
        // Stable ids also identify nodes moved out of removed wrappers.
        for (final child in translatedChildren) {
          final id = child.attributes['id'];
          if (id == null || id.isEmpty) continue;
          final matches = source
              .querySelectorAll('[id]')
              .where((element) => element.attributes['id'] == id)
              .toList();
          if (matches.length == 1 && !sources.containsKey(child)) {
            align(matches.single, child);
          }
        }
      }
    }

    if (fragment.children.length == 1) {
      align(target, fragment.children.single);
    }
    for (final element in fragment.querySelectorAll('*')) {
      final String? markedLanguage =
          element.attributes['lang'] ?? element.attributes['xml:lang'];
      final bool isStaleEcho =
          markedLanguage != null &&
          _isStaleLanguageEcho(sources[element], element, markedLanguage);
      if (markedLanguage != null && !isStaleEcho) {
        // The model deliberately marked a foreign-language passage the
        // source did not mark (m6: a kept English quote inside Chinese
        // text): respect it, never overwrite with the target language.
        continue;
      }
      if (element.parentNode == fragment || isStaleEcho) {
        element.attributes['lang'] = languageTag;
        element.attributes['xml:lang'] = languageTag;
      }
    }
  }

  /// True when the model's language marking on [fragmentElement] merely
  /// echoes a marking the corresponding [sourceElement] already carried, while the
  /// text itself was translated (round2: `<em lang="en">Hello.</em>` →
  /// `<em xml:lang="en">Bonjour.</em>`): the marking is stale and the
  /// translated text takes the target language.
  ///
  /// A marking the source never had — or one whose text the model preserved
  /// verbatim (a genuine foreign-language quote) — is deliberate and must
  /// survive untouched.
  bool _isStaleLanguageEcho(
    dom.Element? sourceElement,
    dom.Element fragmentElement,
    String markedLanguage,
  ) {
    if (sourceElement == null) return false;
    final sourceLanguage =
        sourceElement.attributes['lang'] ??
        sourceElement.attributes['xml:lang'];
    // P2-#12: BCP 47 language tags are case-insensitive (RFC 5646 §2.1.1).
    // A case-sensitive comparison here mistook the model's case-normalized
    // echo (source `lang="en"` → translation `lang="EN"`) for a deliberate
    // foreign-language mark, leaving translated text tagged as the source
    // language (e.g. `<p lang="EN">你好</p>` staying "English").
    return sourceLanguage != null &&
        sourceLanguage.toLowerCase() == markedLanguage.toLowerCase() &&
        _collapsedText(sourceElement.text) !=
            _collapsedText(fragmentElement.text);
  }

  String _collapsedText(String text) =>
      text.replaceAll(RegExp(r'\s+'), ' ').trim();

  /// The `parseFragment` container hint for a replacement: table cells need
  /// the `tr` context to keep their `<td>`/`<th>` wrapper, but every other
  /// caption needs `table`; other targets fall back to `body`. A non-cell target with a `tr` parent can
  /// only come from invalid source nesting; parsing its replacement in row
  /// context would trigger HTML5 foster parenting and displace the node,
  /// so the honest `body` context keeps it in place.
  String _replacementContainerFor(dom.Element target) {
    final String tag = target.localName ?? '';
    if (tag == 'caption') return 'table';
    if (tag == 'td' || tag == 'th') {
      return target.parent?.localName ?? 'body';
    }
    return 'body';
  }

  /// Table cells and captions must keep their wrapper element or the table
  /// layout collapses. The model is allowed to return the inner content
  /// without the cell wrapper (`<p>…</p>` instead of `<td>…</td>`), so if the
  /// first node of the replacement is not the same structural tag, we wrap it
  /// back with the original tag and its attributes.
  String _safelyUnwrapReplacementForStructuralTag(
    dom.Element target,
    String replacementHtml,
  ) {
    final String tag = target.localName ?? '';
    if (tag != 'td' &&
        tag != 'th' &&
        tag != 'caption' &&
        tag != 'summary' &&
        tag != 'figcaption') {
      return replacementHtml;
    }
    final dom.DocumentFragment fragment = XhtmlHtmlCompatibility.parseFragment(
      replacementHtml,
      container: _replacementContainerFor(target),
    );
    final dom.Node? first = fragment.nodes.isEmpty
        ? null
        : fragment.nodes.first;
    if (first is dom.Element && first.localName == tag) {
      // The model supplies text, not table layout or anchor identities.
      // Restore source attributes even when it returned a full cell wrapper.
      first.attributes
        ..clear()
        ..addAll(target.attributes);
      return fragment.outerHtml;
    }
    final StringBuffer attrs = StringBuffer();
    for (final MapEntry<Object, String> entry in target.attributes.entries) {
      attrs.write(' ${entry.key}="${_escapeAttr(entry.value)}"');
    }
    return '<$tag$attrs>$replacementHtml</$tag>';
  }

  static String _escapeAttr(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('"', '&quot;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
  }

  /// A single, ordinary paragraph can stay in the parsed DOM. Foreign
  /// namespaces, structural wrappers, comments and other special content
  /// still go through the full XHTML serialization and restoration path.
  bool _isInlineParagraph(dom.Node root) {
    if (root is! dom.Element || root.localName != 'p') return false;
    const inline = {
      'a',
      'span',
      'em',
      'strong',
      'i',
      'b',
      'u',
      'small',
      'sub',
      'sup',
    };
    const attributes = {
      'id',
      'class',
      'lang',
      'xml:lang',
      'title',
      'href',
      'name',
    };
    bool supported(dom.Element element) {
      for (final entry in element.attributes.entries) {
        if (!attributes.contains(entry.key) || entry.value.contains('\r')) {
          return false;
        }
      }
      for (final child in element.nodes) {
        if (child is dom.Text) {
          // Re-parsing a decoded carriage return would normalize it to LF.
          if (child.data.contains('\r')) return false;
        } else if (child is! dom.Element ||
            !inline.contains(child.localName) ||
            !supported(child)) {
          return false;
        }
      }
      return true;
    }

    return supported(root);
  }

  List<dom.Node> _replacementNodes(dom.Element target, String replacementHtml) {
    final dom.DocumentFragment fragment = XhtmlHtmlCompatibility.parseFragment(
      replacementHtml,
      container: _replacementContainerFor(target),
    );
    final List<dom.Node> replacementNodes = fragment.nodes.toList();
    fragment.nodes.clear();
    return replacementNodes;
  }

  /// Sanitizes a translation fragment for bilingual rendering: duplicate
  /// `id`s are removed (the source block keeps its own) and every top-level
  /// translation element is marked with `data-translation="true"` so styles
  /// and reading systems can tell translation paragraphs apart from source
  /// paragraphs. When [languageTag] is given, the mark also carries the
  /// target language. [container] gives the HTML parser the table context
  /// (`tr`) it needs to keep `<td>`/`<th>` wrappers instead of dropping
  /// them as stray table cells.
  String _sanitizeForBilingual(
    String translatedHtml, {
    String? container,
    String? languageTag,
  }) {
    final dom.DocumentFragment fragment = XhtmlHtmlCompatibility.parseFragment(
      translatedHtml,
      container: container ?? 'body',
    );
    _markBilingual(fragment, languageTag);
    return fragment.outerHtml;
  }

  void _markBilingual(dom.DocumentFragment fragment, String? languageTag) {
    for (final dom.Element element in fragment.querySelectorAll('[id]')) {
      element.attributes.remove('id');
    }
    for (final anchor in epubTags(fragment, const {
      'a',
    }).where((a) => a.attributes.containsKey('name'))) {
      anchor.attributes.remove('name');
    }
    for (final dom.Node node in fragment.nodes) {
      if (node is dom.Element) {
        node.attributes['data-translation'] = 'true';
        final markedLanguage =
            node.attributes['lang'] ?? node.attributes['xml:lang'];
        // Source-aware labeling below decides whether a foreign mark is a
        // stale echo. Sanitizing must preserve it until that comparison.
        if (languageTag != null &&
            (markedLanguage == null ||
                markedLanguage.toLowerCase() == languageTag.toLowerCase())) {
          node.attributes['lang'] = languageTag;
          node.attributes['xml:lang'] = languageTag;
        }
      }
    }
  }

  void _normalizeCjkInitialTypography(dom.DocumentFragment fragment) {
    final List<dom.Element> dropCaps = fragment
        .querySelectorAll('[class]')
        .where(
          (dom.Element element) =>
              !_isInsideFootnoteMarkerAnchor(element) &&
              !_isNonProseElement(element) &&
              element.classes.any(
                (String className) =>
                    className.toLowerCase().startsWith('dropcap'),
              ),
        )
        .toList();
    for (final dom.Element dropCap in dropCaps) {
      final dom.Element? followingElement = _nextNonWhitespaceElement(dropCap);
      final String dropCapText = dropCap.text.trim();
      if (RegExp(r'^[A-Za-z]$').hasMatch(dropCapText)) {
        // A single Latin letter is only a stray decorative initial when the
        // translated sentence already opens with its CJK word. If the letter
        // heads a preserved English word (e.g. a proper name the model kept
        // in Latin: `<span class="dropcap">A</span>dam Smith 说`), deleting
        // it corrupts the word — keep the letter and only drop the class.
        // When nothing follows, stay conservative and keep the letter too.
        final String? nextChar = _firstContentCharAfter(dropCap);
        if (nextChar != null && _containsCjk(nextChar)) {
          if (dropCap.attributes.containsKey('id') ||
              dropCap.attributes.containsKey('name')) {
            dropCap.nodes.clear();
            _removeClassesWhere(
              dropCap,
              (className) => className.toLowerCase().startsWith('dropcap'),
            );
          } else {
            dropCap.remove();
          }
        } else {
          _removeClassesWhere(
            dropCap,
            (String className) => className.toLowerCase().startsWith('dropcap'),
          );
        }
      } else {
        _removeClassesWhere(
          dropCap,
          (String className) => className.toLowerCase().startsWith('dropcap'),
        );
      }

      if (followingElement != null &&
          _containsCjk(followingElement.text) &&
          !_isInsideFootnoteMarkerAnchor(followingElement) &&
          !_isNonProseElement(followingElement) &&
          followingElement.classes.any(_isInitialSmallCapsClass)) {
        _removeClassesWhere(followingElement, _isInitialSmallCapsClass);
      }
    }
    for (final dom.Element element in fragment.querySelectorAll('[class]')) {
      if (!_isInsideFootnoteMarkerAnchor(element) &&
          !_isNonProseElement(element) &&
          _containsCjk(element.text) &&
          element.classes.any(_isInitialSmallCapsClass)) {
        _removeClassesWhere(element, _isInitialSmallCapsClass);
      }
    }
  }

  bool _isInsideFootnoteMarkerAnchor(dom.Element element) {
    dom.Node? current = element;
    while (current is dom.Element) {
      if (epubLocalName(current) == 'a' &&
          _containsFootnoteMarkerClass(current)) {
        return true;
      }
      current = current.parentNode;
    }
    return false;
  }

  static const Set<String> _literalContentTags = <String>{
    'pre',
    'code',
    'script',
    'style',
    'textarea',
  };

  bool _isNonProseElement(dom.Element element) {
    // CJK dropcap/small-caps cleanup already protects skipped ancestors; use
    // the literal-content set too so textarea and all its descendants retain
    // their classes/content rather than being mistaken for prose decoration.
    dom.Node? current = element;
    while (current is dom.Element) {
      if (_literalContentTags.contains(epubLocalName(current)) ||
          EpubHtmlExtractor.nonTextAncestors.contains(epubLocalName(current))) {
        return true;
      }
      current = current.parentNode;
    }
    return false;
  }

  bool _containsFootnoteMarkerClass(dom.Element element) {
    return ProtectedAnchorTextSlots.hasFootnoteMarkerClass(element);
  }

  dom.Element? _nextNonWhitespaceElement(dom.Element element) {
    final dom.Node? parent = element.parentNode;
    if (parent == null) {
      return null;
    }
    final int elementIndex = parent.nodes.indexOf(element);
    if (elementIndex < 0) {
      return null;
    }
    for (
      int index = elementIndex + 1;
      index < parent.nodes.length;
      index += 1
    ) {
      final dom.Node sibling = parent.nodes[index];
      if (sibling is dom.Element) {
        return sibling;
      }
      if (sibling is dom.Text && sibling.data.trim().isNotEmpty) {
        return null;
      }
    }
    return null;
  }

  /// The first non-whitespace character immediately following [element]
  /// among its next siblings: whitespace-only text nodes are skipped, then
  /// the first character of the first non-empty text node (or of the first
  /// element's text) is returned. Null when nothing follows — callers must
  /// treat that as "cannot judge" and keep content rather than delete it.
  String? _firstContentCharAfter(dom.Element element) {
    final dom.Node? parent = element.parentNode;
    if (parent == null) {
      return null;
    }
    final int elementIndex = parent.nodes.indexOf(element);
    if (elementIndex < 0) {
      return null;
    }
    for (
      int index = elementIndex + 1;
      index < parent.nodes.length;
      index += 1
    ) {
      final dom.Node sibling = parent.nodes[index];
      if (sibling is dom.Text) {
        final Match? hit = RegExp(r'\S').firstMatch(sibling.data);
        if (hit != null) {
          return hit.group(0);
        }
      } else if (sibling is dom.Element) {
        final Match? hit = RegExp(r'\S').firstMatch(sibling.text);
        if (hit != null) {
          return hit.group(0);
        }
      }
    }
    return null;
  }

  bool _isInitialSmallCapsClass(String className) {
    final String normalized = className.toLowerCase();
    return normalized == 'small' ||
        normalized == 'small-caps' ||
        normalized == 'smallcaps';
  }

  void _removeClassesWhere(
    dom.Element element,
    bool Function(String className) shouldRemove,
  ) {
    element.classes.removeWhere(shouldRemove);
    if (element.classes.isEmpty) {
      element.attributes.remove('class');
    }
  }

  void _applyCjkReadingCompatibility(
    dom.Document document, {
    dom.Element? prefixedRoot,
  }) {
    dom.Element? chapterElement(String tag, dom.Element? fallback) =>
        prefixedRoot == null
        ? fallback
        : prefixedRoot
              .querySelectorAll('*')
              .where(
                (element) => EpubHtmlExtractor.tagLocalName(element) == tag,
              )
              .firstOrNull;
    final dom.Element? body = chapterElement('body', document.body);
    if (body == null) {
      return;
    }
    body.classes.add('epub-translator-cjk');
    for (final dom.Element anchor
        in body
            .querySelectorAll('*')
            .where(
              (element) =>
                  EpubHtmlExtractor.tagLocalName(element) == 'a' &&
                  !element.attributes.containsKey('href'),
            )) {
      anchor.classes.add('epub-translator-anchor-marker');
    }

    final dom.Element? head = chapterElement('head', document.head);
    if (head == null) {
      return;
    }
    final dom.Element style =
        head
            .querySelectorAll('[title]')
            .where(
              (element) =>
                  EpubHtmlExtractor.tagLocalName(element) == 'style' &&
                  element.attributes['title'] == _cjkCompatibilityStyleTitle,
            )
            .firstOrNull ??
        head.querySelector('#epub-translator-cjk-compat') ??
        dom.Element.tag(_qualifiedTagName(prefixedRoot ?? head, 'style'));
    style.attributes.remove('id');
    style.attributes['type'] = 'text/css';
    style.attributes['title'] = _cjkCompatibilityStyleTitle;
    style.text = _cjkCompatibilityCss;
    if (style.parentNode == null) {
      head.append(style);
    }
  }

  String _qualifiedTagName(dom.Element source, String tag) {
    final String name = source.localName ?? '';
    final int colon = name.indexOf(':');
    return colon < 0 ? tag : '${name.substring(0, colon)}:$tag';
  }

  bool _containsCjk(String value) {
    return RegExp(
      r'[\u3400-\u4DBF\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7AF]',
    ).hasMatch(value);
  }

  /// Filenames / title words that identify a table-of-contents document.
  /// Matching is on whole stems and whole words on purpose: substring
  /// matching (e.g. `contains('toc')`) misfires on ordinary words like
  /// "Protocols" or "Stockholm" and would silently rewrite body-text
  /// cross-references into chapter titles.
  static const Set<String> _tocDocumentNames = <String>{
    'toc',
    'nav',
    'contents',
    'table-of-contents',
    'tableofcontents',
    'inhalt',
    'sommaire',
  };

  static final RegExp _wordTokenPattern = RegExp(r'[a-z0-9]+');
  // One `name="value"` / `name='value'` / `name=value` attribute inside a
  // tag; group 1 is the attribute name, group 2 the raw value (quotes
  // included when present). Older EPUBs use single quotes; unquoted values
  // are legal HTML too.
  static final RegExp _tagAttributePattern = RegExp(
    r'''([a-zA-Z_:][\w:.-]*)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)''',
  );
  static final RegExp _nonMarkupTocContentPattern = RegExp(
    r'<!--[\s\S]*?(?:-->|$)|<(script|style)\b[^>]*>[\s\S]*?(?:</\1\s*>|$)',
    caseSensitive: false,
  );
  static final RegExp _whitespaceRunPattern = RegExp(r'\s+');

  /// True when the HTML carries `toc` as a whole whitespace-separated class
  /// token. A bare prefix test (`class="toc…`) misfires on ordinary
  /// body-text hooks like `class="toc-entry"` / `class="toclevel1"`,
  /// misclassifying a body chapter as a TOC document — its cross-reference
  /// anchor texts would then be rewritten into chapter titles. Tags are
  /// scanned quote-aware so `class=` inside another attribute's quoted
  /// value (e.g. `<p title="class='toc'">`) is not mistaken for a class
  /// attribute.
  bool _hasTocClassToken(String html) {
    // Comments and raw-text script/style strings are not class attributes.
    final String markup = html.replaceAll(_nonMarkupTocContentPattern, '');
    int index = 0;
    while (index < markup.length) {
      final int tagStart = markup.indexOf('<', index);
      if (tagStart < 0) {
        break;
      }
      final int tagEnd = _scanTagEnd(markup, tagStart);
      if (tagEnd < 0) {
        break;
      }
      if (_tagHasTocClassToken(markup.substring(tagStart, tagEnd + 1))) {
        return true;
      }
      index = tagEnd + 1;
    }
    return false;
  }

  /// Index of the `>` closing the tag opened at [tagStart], skipping `>`
  /// inside quoted attribute values (e.g. `<p title="a>b">`); -1 when the
  /// tag never closes.
  static int _scanTagEnd(String markup, int tagStart) {
    String? quote;
    for (int i = tagStart + 1; i < markup.length; i++) {
      final String char = markup[i];
      if (quote != null) {
        if (char == quote) {
          quote = null;
        }
      } else if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '>') {
        return i;
      }
    }
    return -1;
  }

  /// True when [tag] (including its angle brackets) declares a class
  /// attribute whose whitespace-separated tokens contain `toc`. Attribute
  /// names compare case-insensitively; `data-class` and other
  /// word-prefixed names are different attributes and never match.
  static bool _tagHasTocClassToken(String tag) {
    for (final RegExpMatch match in _tagAttributePattern.allMatches(tag)) {
      if (match.group(1)!.toLowerCase() != 'class') {
        continue;
      }
      String value = match.group(2)!;
      if (value.length >= 2 &&
          ((value.startsWith('"') && value.endsWith('"')) ||
              (value.startsWith("'") && value.endsWith("'")))) {
        value = value.substring(1, value.length - 1);
      }
      if (value.split(_whitespaceRunPattern).contains('toc')) {
        return true;
      }
    }
    return false;
  }

  /// Test-only: the quote-aware class-token check behind [_isTocLikeChapter].
  @visibleForTesting
  bool debugHasTocClassToken(String html) => _hasTocClassToken(html);

  /// Review export only retains source documents used to synchronize the TOC.
  bool needsReviewNavigation(InspectedChapter chapter) =>
      _isTocLikeChapter(chapter);

  bool _isTocLikeChapter(InspectedChapter chapter) {
    // A real TOC stylesheet hook is a whole `toc` class token; keep the
    // check token-precise so body-text hooks like `toc-entry` do not hit.
    if (_hasTocClassToken(chapter.originalHtml)) {
      return true;
    }
    // Whole filename-stem match: "toc.xhtml" hits, "protocols.xhtml" does
    // not. ZIP entry names always use '/' separators.
    final String fileName = chapter.path.toLowerCase().split('/').last;
    final String stem = fileName.contains('.')
        ? fileName.substring(0, fileName.lastIndexOf('.'))
        : fileName;
    if (_tocDocumentNames.contains(stem)) {
      return true;
    }
    // Whole-word title match: "Table of Contents" hits, "Protocols" does not.
    for (final RegExpMatch match in _wordTokenPattern.allMatches(
      chapter.title.toLowerCase(),
    )) {
      if (_tocDocumentNames.contains(match.group(0))) {
        return true;
      }
    }
    return false;
  }

  void _synchronizeHtmlTocLabels(
    Map<String, String> renderedByPath,
    List<InspectedChapter> chapters, {
    required Map<String, String> labelsByPath,
    required String targetLanguage,
    bool bilingual = false,
  }) {
    final languageTag = _languageTagForTarget(targetLanguage);
    if (labelsByPath.isEmpty) {
      return;
    }
    for (final InspectedChapter chapter in chapters) {
      if (!_isTocLikeChapter(chapter)) {
        continue;
      }
      // TOCs are normally excluded from paid translation. Their labels can
      // still be synchronized from the already translated heading targets.
      final rendered = renderedByPath[chapter.path] ?? chapter.originalHtml;
      final dom.Document document = XhtmlHtmlCompatibility.parseDocument(
        rendered,
      );
      // EPUB 3 nav documents are handled from the manifest in the isolate.
      // Applying this legacy heuristic would also overwrite page-list labels.
      if (epubTags(document, const {'nav'}).any(isEpubTocElement)) {
        continue;
      }
      bool changed = false;
      for (final dom.Element anchor in epubTags(document, const {
        'a',
      }).where((a) => a.attributes.containsKey('href'))) {
        if (bilingual &&
            chapter.includeInTranslation &&
            !isTranslatedNavigationAnchor(anchor)) {
          continue;
        }
        final String href = anchor.attributes['href'] ?? '';
        if (href.isEmpty || Uri.tryParse(href)?.hasScheme == true) {
          continue;
        }
        final targetPath = navigationTargetKey(chapter.path, href);
        final String? label = labelsByPath[targetPath];
        if (label == null || anchor.text.trim().isEmpty) {
          continue;
        }
        changed =
            replaceNavigationAnchorLabel(
              anchor,
              label,
              languageTag: languageTag,
            ) ||
            changed;
      }
      if (changed) {
        renderedByPath[chapter.path] = _serializeChapter(
          document,
          chapterPath: chapter.path,
          prefixedRoot: _prefixedXhtmlRoot(document, chapter.originalHtml),
        );
      }
    }
  }

  /// Test-only: exposes the translated navigation labels
  /// (`chapterPath` / `chapterPath#fragment` → label) so the fragment-id
  /// registration (heading ids, ancestor ids, EPUB2 empty anchors) is
  /// directly covered by regression tests.
  @visibleForTesting
  Map<String, String> debugNavigationLabels(List<InspectedChapter> chapters) =>
      _navigationLabels(chapters);

  Map<String, String> _navigationLabels(
    List<InspectedChapter> chapters, {
    Map<String, List<dom.Element>>? sourceElementsByChapter,
  }) {
    final labels = <String, String>{};
    for (final chapter in chapters) {
      if (!chapter.includeInTranslation) continue;
      final chapterPath = path.posix.normalize(chapter.path);
      // Translation releases sourceHtml after caching. Recreate the same
      // extraction boundaries from the retained chapter document for export.
      // Block fragments lose document context: keep actual source elements
      // until heading labels are indexed, so ancestor ids
      // (`<section id="…"><h1>`) and preceding empty anchors
      // (`<a id="…"></a><h1>`) never appear in the fragment. Keep the
      // source elements from the same extraction (identical order and id
      // scheme) to resolve those against the full chapter document.
      final sourceElements =
          sourceElementsByChapter?[chapter.path] ??
          _extractor.extractTranslatableTextElements(
            XhtmlHtmlCompatibility.parseDocument(chapter.originalHtml),
          );
      final elementsById = <String, dom.Element>{};
      for (var k = 0; k < sourceElements.length; k++) {
        elementsById['${epubLocalName(sourceElements[k])}-${k + 1}'] =
            sourceElements[k];
      }
      final opening = _openingHeadingGroup(chapter, elementsById);
      final openingId = opening.isEmpty ? null : opening.first.id;
      final chapterLabel = _navigationLabelForHeadingGroup(opening);
      if (chapterLabel != null) labels[chapterPath] = chapterLabel;
      // Adjacent h1/h2 headings can also name independent sections. A
      // fragment gets the combined title only with an actual subtitle signal.
      final firstHeading = elementsById[openingId];
      final hasSubtitle = opening
          .skip(1)
          .any((b) => _isSubtitleHeading(b, elementsById[b.id], firstHeading));
      for (final block in chapter.blocks) {
        if (block.translatedHtml?.trim().isNotEmpty != true) continue;
        final sourceElement = elementsById[block.id];
        // Only legacy unmatched block ids need a source-fragment parse.
        if (sourceElement == null &&
            !_possibleHeading.hasMatch(block.sourceHtml)) {
          continue;
        }
        final headings = sourceElement == null
            ? epubElements(
                XhtmlHtmlCompatibility.parseFragment(block.sourceHtml),
              ).where(_isHeadingElement).toList()
            : [
                if (_isHeadingElement(sourceElement)) sourceElement,
                ...epubElements(sourceElement).where(_isHeadingElement),
              ];
        if (headings.isEmpty) continue;
        final translated = XhtmlHtmlCompatibility.parseFragment(
          block.translatedHtml!,
        );
        final translatedHeadings = epubElements(
          translated,
        ).where(_isHeadingElement).toList();
        // Only pair structurally matching headings; preserve unknown labels.
        if (headings.length != translatedHeadings.length) continue;
        for (var i = 0; i < headings.length; i++) {
          var label = navigationLabelText(translatedHeadings[i]);
          if (label.isEmpty) continue;
          // The first heading's IDs, preceding anchors and ancestor IDs all
          // address the opening title group. Later/subtitle anchors still
          // address their own heading rather than the whole chapter title.
          if (block.id == openingId &&
              i == 0 &&
              hasSubtitle &&
              chapterLabel != null) {
            label = chapterLabel;
          }
          final dom.Element heading = headings[i];
          for (final element in [
            heading,
            ...epubElements(heading).where(
              (e) =>
                  e.attributes.containsKey('id') ||
                  (epubLocalName(e) == 'a' && e.attributes.containsKey('name')),
            ),
          ]) {
            final id = element.attributes['id'] ?? element.attributes['name'];
            if (id != null && id.isNotEmpty) labels['$chapterPath#$id'] = label;
          }
          // Ancestor ids address the same location as the heading: EPUB3
          // `<section id="chapter1"><h1>…` with a nav link to
          // `ch1.xhtml#chapter1` must resolve to this heading's label,
          // otherwise the TOC entry stays in the source language. The
          // first heading claims a shared ancestor (putIfAbsent).
          //
          // Resolved against the full chapter document: the block fragment
          // above contains only the heading element itself, so ancestors
          // and preceding siblings are invisible there.
          final dom.Element contextHeading =
              _documentHeadingFor(elementsById[block.id], i) ?? heading;
          dom.Node? ancestor = contextHeading.parent;
          while (ancestor is dom.Element &&
              epubLocalName(ancestor) != 'body' &&
              epubLocalName(ancestor) != 'html') {
            final String? ancestorId = ancestor.attributes['id'];
            if (ancestorId != null && ancestorId.isNotEmpty) {
              labels.putIfAbsent('$chapterPath#$ancestorId', () => label);
            }
            ancestor = ancestor.parent;
          }
          // EPUB2-style empty anchors placed immediately before the heading
          // (`<a id="…"></a><h1>…`) mark the same location. Whitespace text
          // and comments between them don't break the run; anything else
          // does (e.g. a footnote anchor belongs to previous content).
          final dom.Node? headingParent = contextHeading.parent;
          if (headingParent is dom.Element) {
            final List<dom.Node> siblings = headingParent.nodes;
            int index = siblings.indexOf(contextHeading);
            while (index > 0) {
              final dom.Node candidate = siblings[index - 1];
              if (candidate is dom.Text || candidate is dom.Comment) {
                if (candidate is dom.Text && candidate.text.trim().isNotEmpty) {
                  break;
                }
                index -= 1;
                continue;
              }
              if (candidate is! dom.Element ||
                  epubLocalName(candidate) != 'a' ||
                  candidate.text.trim().isNotEmpty) {
                break;
              }
              final String? anchorId =
                  candidate.attributes['id'] ?? candidate.attributes['name'];
              if (anchorId != null && anchorId.isNotEmpty) {
                labels['$chapterPath#$anchorId'] = label;
              }
              index -= 1;
            }
          }
        }
      }
    }
    return labels;
  }

  /// The i-th heading inside a block's source element in the full chapter
  /// document, mirroring the fragment pairing above (same subtree order).
  /// The block element itself can be the heading (block splitting isolates
  /// `<h1>` into its own block), so it is included in the candidates.
  dom.Element? _documentHeadingFor(dom.Element? sourceElement, int index) {
    if (sourceElement == null) return null;
    final List<dom.Element> headings = <dom.Element>[
      if (_isHeadingElement(sourceElement)) sourceElement,
      ...epubElements(sourceElement).where(_isHeadingElement),
    ];
    return index < headings.length ? headings[index] : null;
  }

  bool _isHeadingElement(dom.Element element) =>
      _isHeadingTag(epubLocalName(element));

  bool _isHeadingTag(String tag) {
    return tag.length == 2 &&
        tag.codeUnitAt(0) == 0x68 && // 'h'
        tag.codeUnitAt(1) >= 0x31 && // '1'
        tag.codeUnitAt(1) <= 0x36; // '6'
  }

  bool _isSubtitleHeading(
    ExtractedBlock block,
    dom.Element? element,
    dom.Element? firstHeading,
  ) {
    final text = element == null
        ? navigationLabelText(
            XhtmlHtmlCompatibility.parseFragment(block.sourceHtml),
          )
        : navigationLabelText(element);
    final roles = (element?.attributes['role'] ?? '').split(RegExp(r'\s+'));
    final classes = element?.classes ?? <String>{};
    final parent = element?.parent;
    return RegExp(r'^[（(].*[）)]$', dotAll: true).hasMatch(text) ||
        (element != null &&
            EpubSemantics.typesOf(element).contains('subtitle')) ||
        roles.contains('doc-subtitle') ||
        classes.any(
          (c) => RegExp(
            r'(^|[-_])sub[-_]?title($|[-_])',
            caseSensitive: false,
          ).hasMatch(c),
        ) ||
        (parent != null &&
            identical(parent, firstHeading?.parent) &&
            epubLocalName(parent) == 'hgroup');
  }

  List<ExtractedBlock> _openingHeadingGroup(
    InspectedChapter chapter,
    Map<String, dom.Element> elementsById,
  ) {
    // Only the opening contiguous heading group describes this chapter.
    // A subtitle may be a third heading; a later subsection does not belong
    // in the chapter label merely because it is the next heading.
    final opening = <ExtractedBlock>[];
    var foundSubtitle = false;
    dom.Element? containerOf(dom.Element? element) {
      var parent = element?.parent;
      while (parent != null) {
        if (const {
          'section',
          'article',
          'hgroup',
        }.contains(epubLocalName(parent))) {
          return parent;
        }
        parent = parent.parent;
      }
      return null;
    }

    for (final block in chapter.blocks) {
      if (!_isHeadingTag(block.tagName)) {
        if (opening.isNotEmpty) break;
        continue;
      }
      if (opening.isNotEmpty) {
        final firstElement = elementsById[opening.first.id];
        final element = elementsById[block.id];
        if (firstElement != null &&
            element != null &&
            !identical(containerOf(firstElement), containerOf(element))) {
          break;
        }
        final subtitle = _isSubtitleHeading(block, element, firstElement);
        // A subtitle does not make every following heading part of the title.
        // This boundary also applies when no body paragraph separates sections.
        if (foundSubtitle && !subtitle) break;
        foundSubtitle = foundSubtitle || subtitle;
      }
      opening.add(block);
    }
    return opening;
  }

  String? _navigationLabelForHeadingGroup(List<ExtractedBlock> opening) {
    final List<String> headings = opening
        .where(
          (ExtractedBlock block) =>
              block.translatedHtml?.trim().isNotEmpty == true &&
              _isHeadingTag(block.tagName),
        )
        .map(
          (ExtractedBlock block) => navigationLabelText(
            XhtmlHtmlCompatibility.parseFragment(block.translatedHtml!),
          ),
        )
        .where((String value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (headings.isEmpty) {
      return null;
    }
    if (headings.length == 1) {
      return headings.first;
    }
    var label = headings.first;
    for (var i = 1; i < headings.length; i++) {
      final subtitle = headings[i];
      if (RegExp(r'^[（(].*[）)]$').hasMatch(subtitle)) {
        label += subtitle;
      } else {
        final separator =
            i == 1 && RegExp(r'^\d{1,3}$').hasMatch(headings.first)
            ? '. '
            : ': ';
        label += '$separator$subtitle';
      }
    }
    return label;
  }

  void _validateXmlReplacements(
    Map<String, String> replacements, {
    bool requireXhtmlNamespace = false,
  }) {
    for (final MapEntry<String, String> replacement in replacements.entries) {
      // Every replacement here is an XHTML chapter, regardless of its suffix.
      try {
        validateEpubXmlMarkup(replacement.value);
        final document = xml.XmlDocument.parse(replacement.value);
        if (requireXhtmlNamespace &&
            (document.rootElement.name.local != 'html' ||
                document.rootElement.namespaceUri != _xhtmlNamespace)) {
          throw FormatException(
            'Generated EPUB markup lost its XHTML root or namespace at '
            '${replacement.key}.',
          );
        }
      } on xml.XmlParserException catch (error) {
        throw FormatException(
          'Generated EPUB markup is invalid at ${replacement.key}: $error',
        );
      }
    }
  }

  String? _languageTagForTarget(String targetLanguage) =>
      languageTagForTarget(targetLanguage);

  /// Shared by direct and review exports so language declarations agree.
  static String? languageTagForTarget(String targetLanguage) {
    final String normalized = targetLanguage.trim().toLowerCase();
    if (normalized.isEmpty) {
      return null;
    }
    if (normalized.contains('traditional') ||
        normalized.contains('繁體') ||
        normalized.contains('繁体')) {
      return 'zh-TW';
    }
    if (normalized.contains('chinese') ||
        normalized.contains('中文') ||
        normalized.contains('汉语') ||
        normalized.contains('漢語')) {
      return 'zh-CN';
    }
    if (normalized.contains('japanese') || normalized.contains('日语')) {
      return 'ja';
    }
    if (normalized.contains('korean') || normalized.contains('韩语')) {
      return 'ko';
    }
    const Map<String, String> common = <String, String>{
      'english': 'en',
      'french': 'fr',
      'german': 'de',
      'spanish': 'es',
      'italian': 'it',
      'portuguese': 'pt',
      'russian': 'ru',
    };
    return common[normalized] ??
        (RegExp(r'^[a-z]{2,3}(-[a-z0-9]{2,8})*$').hasMatch(normalized)
            ? normalized
            : null);
  }
}
