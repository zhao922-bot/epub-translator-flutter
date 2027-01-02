import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../epub/epub_dom.dart';
import '../epub/epub_html_extractor.dart';
import 'quality_residual_detector.dart';
import 'quality_residual_models.dart';

part 'residual_attributions.dart';
part 'residual_work_titles.dart';
part 'residual_foreign_terms.dart';
part 'residual_proper_names.dart';
part 'residual_english_prose.dart';

/// HTML DOM, work-title, attribution, and named-entity residual checks.
class QualityDocumentResidual {
  const QualityDocumentResidual._();

  static TranslationResidualFinding? findSuspiciousHtmlResidual({
    required String sourceHtml,
    required String translatedHtml,
    required String targetLanguage,
    bool allowRetainedAuthorSignature = false,
    bool allowBibliographicRetention = false,
    String lockedGlossary = '',
  }) {
    validateEpubMarkupDepth(sourceHtml);
    validateEpubMarkupDepth(translatedHtml);
    final Document sourceDocument = html_parser.parse(sourceHtml);
    final Document translatedDocument = html_parser.parse(translatedHtml);
    return _findSuspiciousDocumentResidual(
      sourceDocument: sourceDocument,
      translatedDocument: translatedDocument,
      targetLanguage: targetLanguage,
      allowRetainedAuthorSignature: allowRetainedAuthorSignature,
      allowBibliographicRetention: allowBibliographicRetention,
      lockedGlossary: lockedGlossary,
    );
  }

  /// DOM entry point for the response pipeline. Quality rules clear exempted
  /// content, so operate on clones rather than changing the source/output DOM.
  static TranslationResidualFinding? findSuspiciousFragmentResidual({
    required DocumentFragment sourceFragment,
    required DocumentFragment translatedFragment,
    required String targetLanguage,
    bool allowRetainedAuthorSignature = false,
    bool allowBibliographicRetention = false,
    String lockedGlossary = '',
  }) {
    Document qualityDocument(DocumentFragment fragment) {
      validateEpubDomDepth(fragment);
      final document = Document();
      final html = Element.tag('html');
      final body = Element.tag('body');
      document.append(html);
      html.append(body);
      for (final node in fragment.nodes) {
        body.append(node.clone(true));
      }
      return document;
    }

    return _findSuspiciousDocumentResidual(
      sourceDocument: qualityDocument(sourceFragment),
      translatedDocument: qualityDocument(translatedFragment),
      targetLanguage: targetLanguage,
      allowRetainedAuthorSignature: allowRetainedAuthorSignature,
      allowBibliographicRetention: allowBibliographicRetention,
      lockedGlossary: lockedGlossary,
    );
  }

  /// Only the diagnostic copies are canonicalized; EPUB output keeps its
  /// qualified names. An explicit foreign namespace must never gain an XHTML
  /// work-title exemption just because its local name happens to be i/cite.
  static void _normalizeDiagnosticXhtmlNames(Document document) {
    final replacements = <Element>[];
    for (final element in epubElements(document)) {
      final name = element.localName ?? '';
      final colon = name.indexOf(':');
      if (colon < 0) continue;
      if (element.namespaceUri != null &&
          element.namespaceUri != 'http://www.w3.org/1999/xhtml') {
        continue;
      }
      final prefix = name.substring(0, colon);
      String? binding;
      for (
        Element? current = element;
        current != null;
        current = current.parent
      ) {
        binding = current.attributes['xmlns:$prefix'];
        if (binding != null) break;
      }
      // Detached XHTML fragments can omit their inherited declaration.
      if (binding == null || binding == 'http://www.w3.org/1999/xhtml') {
        replacements.add(element);
      }
    }
    for (final element in replacements.reversed) {
      final replacement = Element.tag(epubLocalName(element))
        ..attributes.addAll(element.attributes);
      replacement.nodes.addAll(element.nodes.toList());
      element.replaceWith(replacement);
    }
  }

  static TranslationResidualFinding? _findSuspiciousDocumentResidual({
    required Document sourceDocument,
    required Document translatedDocument,
    required String targetLanguage,
    required bool allowRetainedAuthorSignature,
    required bool allowBibliographicRetention,
    required String lockedGlossary,
  }) {
    _normalizeDiagnosticXhtmlNames(sourceDocument);
    _normalizeDiagnosticXhtmlNames(translatedDocument);
    _unwrapReaderTextSpans(sourceDocument);
    _unwrapReaderTextSpans(translatedDocument);
    _clearMatchingPublicationMetadata(sourceDocument, translatedDocument);
    if (!_clearMatchingExplainedInlinePhrases(
      sourceDocument,
      translatedDocument,
      targetLanguage: targetLanguage,
    )) {
      return const TranslationResidualFinding(
        kind: TranslationResidualKind.longSourceText,
      );
    }
    // Capture before any exemption clears source nodes. Previously these
    // heuristics reparsed the original source HTML each time they ran.
    final sourceAuditedCores = _sourceAuditedForeignTermCores(sourceDocument);
    // Source-owned code/formula text is intentionally retained. Exempt only
    // identical subtrees, so newly introduced code wrappers cannot hide prose.
    final sourceNonProse = epubTags(
      sourceDocument,
      EpubHtmlExtractor.nonTextAncestors,
    ).toList();
    final translatedNonProse = epubTags(
      translatedDocument,
      EpubHtmlExtractor.nonTextAncestors,
    ).toList();
    if (sourceNonProse.length == translatedNonProse.length) {
      for (var index = sourceNonProse.length - 1; index >= 0; index--) {
        if (sourceNonProse[index].outerHtml ==
            translatedNonProse[index].outerHtml) {
          sourceNonProse[index].nodes.clear();
          translatedNonProse[index].nodes.clear();
        }
      }
    }
    if (lockedGlossary.trim().isNotEmpty) {
      for (final document in [sourceDocument, translatedDocument]) {
        for (final node in _textNodes(document)) {
          node.data = QualityResidualDetector.stripLockedTerms(
            node.data,
            lockedGlossary,
          );
        }
      }
    }
    if (QualityResidualDetector.hasNonLatinSourceResidual(
      sourceDocument.body?.text ?? '',
      translatedDocument.body?.text ?? '',
      targetLanguage,
    )) {
      return const TranslationResidualFinding(
        kind: TranslationResidualKind.longSourceText,
      );
    }
    if (!QualityResidualDetector.shouldCheckResidual(targetLanguage)) {
      return null;
    }
    // Capture source inline work titles BEFORE any clearing below empties the
    // `<i>/<em>/<cite>` nodes, so retained work titles can be recognised later
    // even when the source copy was scrubbed by term/name handling.
    final Set<String> sourceInlineWorkTitles = _sourceInlineWorkTitles(
      sourceDocument,
    );
    if (allowRetainedAuthorSignature &&
        !_prepareAuthorSignatureForResidualCheck(
          sourceDocument,
          translatedDocument,
          targetLanguage: targetLanguage,
        )) {
      return const TranslationResidualFinding(
        kind: TranslationResidualKind.longSourceText,
      );
    }
    _clearMatchingPlainAttributions(sourceDocument, translatedDocument);
    final List<Element> sourceCandidates = _outermostWorkTitleCandidates(
      sourceDocument,
    );
    final List<Element> translatedCandidates = _outermostWorkTitleCandidates(
      translatedDocument,
    );
    final Set<String> sourceWorkTitles = sourceCandidates
        .map((Element candidate) => _normalizedWorkTitleText(candidate.text))
        .where(_looksLikeEnglishWorkTitle)
        .toSet();
    final List<int> exemptedCandidateIndexes = <int>[];
    final List<String> unexemptedSourceTexts = <String>[];
    final Map<Node, WorkTitleBlockContext> workTitleContexts = Map.identity();

    if (sourceCandidates.length == translatedCandidates.length) {
      // 性能-#39: the whole translated body text is scanned once here, not
      // once per candidate. Clearing a retained title below only removes the
      // title text inside the brackets, so the bracket presence observed
      // here stays valid for every candidate.
      final bool hasChineseTitleMarker = RegExp(
        r'[《「『〈》」』〉]',
      ).hasMatch(translatedDocument.body?.text ?? '');
      for (int index = 0; index < sourceCandidates.length; index += 1) {
        final Element sourceCandidate = sourceCandidates[index];
        final Element translatedCandidate = translatedCandidates[index];
        final String sourceText = QualityScriptUtils.normalizeText(
          sourceCandidate.text,
        );
        final String translatedText = QualityScriptUtils.normalizeText(
          translatedCandidate.text,
        );
        final bool canExempt =
            sourceCandidate.localName == translatedCandidate.localName &&
            _elementStructurePath(sourceCandidate) ==
                _elementStructurePath(translatedCandidate) &&
            _normalizedWorkTitleText(sourceText) ==
                _normalizedWorkTitleText(translatedText) &&
            _looksLikeEnglishWorkTitle(sourceText) &&
            (_hasWorkTitleSemantics(
                  sourceDocument,
                  sourceCandidate,
                  sourceText,
                  contexts: workTitleContexts,
                ) ||
                hasChineseTitleMarker);
        final bool canExemptCjkGloss =
            !canExempt &&
            _clearCjkMarkedWorkTitleGloss(
              translatedDocument,
              sourceText,
              targetLanguage: targetLanguage,
            );
        if (canExempt || canExemptCjkGloss) {
          if (canExemptCjkGloss) {
            // The HTML lock may leave an empty emphasis wrapper at the end of
            // the block while the model moves the original title into plain
            // CJK book-title marks. Clear only the quality-check copy; the
            // rendered translation remains untouched.
            sourceCandidate.text = '';
            // Later candidates must see this mutation, just as they did
            // with uncached context walks.
            workTitleContexts.clear();
          }
          exemptedCandidateIndexes.add(index);
          continue;
        }
        if (_looksLikeEnglishWorkTitle(sourceText)) {
          unexemptedSourceTexts.add(sourceText);
        }
      }
    } else {
      for (final Element sourceCandidate in sourceCandidates) {
        final String sourceText = QualityScriptUtils.normalizeText(
          sourceCandidate.text,
        );
        if (!_looksLikeEnglishWorkTitle(sourceText) ||
            isAuditedForeignTermNodeText(sourceText)) {
          continue;
        }
        final Element? matchingTranslated = translatedCandidates
            .where(
              (Element candidate) =>
                  _normalizedWorkTitleText(candidate.text) ==
                      _normalizedWorkTitleText(sourceText) &&
                  _looksLikeEnglishWorkTitle(
                    _normalizedWorkTitleText(candidate.text),
                  ),
            )
            .firstOrNull;
        if (matchingTranslated != null) {
          // The model kept the original English work title and supplied a
          // translated gloss elsewhere in the block; this is the same
          // retention accepted when wrapper counts match.
          sourceCandidate.text = '';
          matchingTranslated.text = '';
          continue;
        }
        // The model may instead render the book title as a bilingual gloss in
        // a single node: 《中文书名》（English original title）. The English
        // original is retained only as a parenthetical gloss, exactly like
        // the separate-node form handled above, so treat it as matched too.
        final bool translatedGlossRetained = translatedCandidates.any(
          (Element candidate) =>
              _isWorkTitleGlossRetention(candidate.text, sourceText),
        );
        if (translatedGlossRetained) {
          sourceCandidate.text = '';
          continue;
        }
        unexemptedSourceTexts.add(_normalizedWorkTitleText(sourceText));
      }
      final String translatedVisibleText = QualityScriptUtils.normalizeText(
        _stripSourceAuditedForeignTermsFromText(
          sourceAuditedCores,
          translatedDocument.body?.text ?? translatedDocument.text ?? '',
        ),
      );
      final bool hasChineseTitleMarker =
          RegExp(r'[《「『〈]').hasMatch(translatedVisibleText) ||
          RegExp(r'[》」』〉]').hasMatch(translatedVisibleText) ||
          translatedCandidates.any(
            (Element candidate) => RegExp(
              r'[\u3400-\u9FFF\u{20000}-\u{2FA1F}]',
              unicode: true,
            ).hasMatch(candidate.text),
          );
      for (final String unexempted in unexemptedSourceTexts) {
        // An unretained source work title that is neither kept verbatim nor
        // translated into a Chinese title (marked with 《》 etc.) means the
        // model dropped it entirely instead of translating the block.
        if (!translatedVisibleText.contains(unexempted) &&
            !hasChineseTitleMarker) {
          return const TranslationResidualFinding(
            kind: TranslationResidualKind.longSourceText,
          );
        }
      }
    }

    for (final int index in exemptedCandidateIndexes) {
      sourceCandidates[index].text = '';
      translatedCandidates[index].text = '';
    }

    if (!_clearMatchingAuditedForeignTerms(
      sourceDocument,
      translatedDocument,
      targetLanguage: targetLanguage,
    )) {
      return const TranslationResidualFinding(
        kind: TranslationResidualKind.longSourceText,
      );
    }
    _clearMatchingInvertedIndexPersonNames(sourceDocument, translatedDocument);
    _clearRetainedProperNames(sourceDocument, translatedDocument);
    _clearSourceOwnedCompanyLists(
      sourceDocument,
      translatedDocument,
      targetLanguage: targetLanguage,
    );

    final String? adjacentLowercaseWord =
        QualityResidualDetector.findCjkAdjacentLowercaseWord(
          _stripSourceAuditedForeignTermsFromText(
            sourceAuditedCores,
            translatedDocument.body?.text ?? translatedDocument.text ?? '',
          ),
          targetLanguage: targetLanguage,
          sourceText: sourceDocument.body?.text ?? sourceDocument.text ?? '',
        );
    if (adjacentLowercaseWord != null) {
      return TranslationResidualFinding(
        kind: TranslationResidualKind.cjkAdjacentLowercaseWord,
        token: adjacentLowercaseWord,
      );
    }

    if (_hasRemainingTranslatedInlineResidual(
      translatedDocument,
      sourceInlineWorkTitles: sourceInlineWorkTitles,
    )) {
      return const TranslationResidualFinding(
        kind: TranslationResidualKind.longSourceText,
      );
    }

    if (allowBibliographicRetention &&
        isPureCitationMetadata(
          sourceDocument.body?.text ?? sourceDocument.text ?? '',
        )) {
      // Pure citation / index metadata (author names, page numbers, locators,
      // `Ibid.` / `op. cit.` cross-references) is conventionally retained
      // verbatim. The per-node short-English-prose check below would mistake
      // these retained fields for untranslated sentences even when the entry
      // is a pure metadata line with nothing to translate, so exempt it here
      // the same way the translation-time validation does.
    } else if (_hasSourceOwnedShortEnglishProse(
      sourceDocument,
      translatedDocument,
      isBibliographicEntry: allowBibliographicRetention,
    )) {
      return const TranslationResidualFinding(
        kind: TranslationResidualKind.longSourceText,
      );
    }

    final String translatedVisibleText = QualityScriptUtils.normalizeText(
      translatedDocument.body?.text ?? translatedDocument.text ?? '',
    );
    if (!allowBibliographicRetention &&
        unexemptedSourceTexts.any(translatedVisibleText.contains)) {
      return const TranslationResidualFinding(
        kind: TranslationResidualKind.longSourceText,
      );
    }

    final bool hasLongSourceText =
        QualityResidualDetector.hasSuspiciousSourceResidual(
          sourceText: sourceDocument.body?.text ?? sourceDocument.text ?? '',
          translatedText:
              translatedDocument.body?.text ?? translatedDocument.text ?? '',
          targetLanguage: targetLanguage,
          sourceWorkTitles: sourceWorkTitles,
        );
    if (hasLongSourceText) {
      return const TranslationResidualFinding(
        kind: TranslationResidualKind.longSourceText,
      );
    }
    return null;
  }

  /// Whether [text] is a pure citation-metadata endnote with no translatable
  /// natural-language sentence, e.g. `Ibid.` or `Yardeni, op. cit., p. 62.`
  ///
  /// Such entries conventionally stay verbatim in translated works, since
  /// `op. cit.` / `ibid.` / `loc. cit.` are standard scholarly abbreviations
  /// and any surrounding words are author/journal names or page numbers.
  static bool isPureCitationMetadata(String text) {
    final String normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    // Remove the leading footnote number (`14.`) and the entry's number anchor
    // text if the extractor included it (`14`) at the start.
    var body = normalized.replaceFirst(RegExp(r'^\d+\s*\.?\s*'), '');
    // Strip any quoted/curly-quoted article or book titles — a quoted title is
    // translatable natural-language content, so its presence disqualifies the
    // entry from being treated as pure metadata.
    if (RegExp(r'[“”"«»]').hasMatch(body)) {
      return false;
    }
    // Strip trailing sentence-final punctuation then split into words.
    body = body.replaceFirst(RegExp(r'[.!?]+\s*$'), '');
    final wordPattern = RegExp(r"[A-Za-z][A-Za-z'’\-]*|\d+");
    // Numbers and citation cues cannot exempt letters the tokenizer did not
    // consume. Check before every affirmative metadata branch.
    if (RegExp(
      r'\p{L}',
      unicode: true,
    ).hasMatch(body.replaceAll(wordPattern, ''))) {
      return false;
    }
    final List<String> words = wordPattern
        .allMatches(body)
        .map((RegExpMatch match) => match.group(0)!)
        .toList();
    if (words.isEmpty) {
      return true;
    }
    const Set<String> citationTokens = <String>{
      'a',
      'al',
      'ben',
      'bin',
      'and',
      'by',
      'cit',
      'da',
      'de',
      'del',
      'der',
      'des',
      'di',
      'du',
      'ed',
      'eds',
      'el',
      'et',
      'for',
      'ibid',
      'in',
      'la',
      'le',
      'loc',
      'n',
      'no',
      'of',
      'op',
      'p',
      'pp',
      'rev',
      'sd',
      'st',
      'ten',
      'ter',
      'the',
      'trans',
      'van',
      'vol',
      'von',
      'see',
      'quoted',
    };
    for (final String word in words) {
      if (RegExp(r'^\d+$').hasMatch(word)) {
        continue;
      }
      final String lower = word.toLowerCase();
      if (citationTokens.contains(lower)) {
        continue;
      }
      final String first = word.substring(0, 1);
      // Allow title-cased author/journal words (Fiorentini, Peltzman,
      // Washington, New) but reject ordinary lowercase sentence words.
      if (first == first.toUpperCase() && first != first.toLowerCase()) {
        continue;
      }
      return false;
    }
    // P2-#19: an all-caps run of sentence length is body prose, not
    // metadata. A lone all-caps surname (YARDENI) or acronym stays allowed,
    // but several all-caps words in a row are a sentence that must not be
    // exempted as "pure citation metadata".
    int allCapsWords = 0;
    for (final String word in words) {
      // P2-#11: single-letter words count too — "THIS IS A TEST" is a
      // four-word all-caps sentence, not citation metadata.
      if (word.isNotEmpty &&
          word == word.toUpperCase() &&
          RegExp(r'[A-Z]').hasMatch(word)) {
        allCapsWords++;
      }
    }
    if (allCapsWords >= 4) {
      return false;
    }
    // Capitalization alone does not distinguish a heading from metadata.
    // Preserve the established lone-surname case and require citation shape
    // for multiword entries (cross-reference, locator, or author/year).
    return words.length == 1 ||
        RegExp(
          r'\b(?:ibid|(?:op|loc)\.\s*cit)\b',
          caseSensitive: false,
        ).hasMatch(body) ||
        RegExp(
          r'(?:[,:(]\s*\d+|\b(?:p|pp|vol|no)\.\s*\d+)',
          caseSensitive: false,
        ).hasMatch(body);
  }

  /// Audited source-language foreign terms that may legitimately stay in the
  /// translated text (typically historical Latin/Italian expressions).
  static const Map<String, Set<String>> auditedForeignTermNodes =
      <String, Set<String>>{
        'Homo economicus': <String>{'Homo economicus'},
        'agri deserti,': <String>{
          'agri deserti,',
          'agri deserti',
          'agri deserti，',
        },
        'civitas,': <String>{'civitas,', 'civitas', 'civitas，'},
        'cullagium,"': <String>{
          'cullagium,"',
          'cullagium',
          'cullagium,',
          'cullagium，',
          'cullagium,”',
          'cullagium，”',
        },
        'militum perpetuum,': <String>{
          'militum perpetuum,',
          'militum perpetuum',
          'militum perpetuum，',
        },
        'op. cit.,': <String>{
          'op. cit.,',
          'op. cit.',
          'op. cit.，',
          'op. cit',
          '同上引文',
          '前引书',
        },
        'pagus': <String>{'pagus'},
        'patria,': <String>{'patria,', 'patria', 'patria，'},
        'patria': <String>{'patria'},
        'patricius': <String>{'patricius'},
        'politique,': <String>{'politique,', 'politique', 'politique，'},
        'plentitude potestatis': <String>{'plentitude potestatis'},
        '“sistema del potere,”': <String>{
          '“sistema del potere,”',
          'sistema del potere',
          'sistema del potere,',
          '“sistema del potere”',
          'sistema del potere，',
          '“sistema del potere，”',
        },
        'prophetae': <String>{'prophetae'},
        'ultimum refugium,': <String>{
          'ultimum refugium,',
          'ultimum refugium',
          'ultimum refugium，',
        },
        '—de facto': <String>{
          '—de facto',
          '——de facto',
          '–de facto',
          '-de facto',
          '--de facto',
          'de facto',
        },
      };

  /// Whether [nodeText] is an exact audited foreign term source node.
  static bool isAuditedForeignTermNodeText(String nodeText) {
    return auditedForeignTermNodes.containsKey(nodeText);
  }

  /// P2-#20: short lowercase signage/instruction phrases that must never be
  /// mistaken for transliterated terms (e.g. `<p>do not enter</p>` left
  /// untranslated). Compared against the stripped text node.
  /// Test hook for P2-#12: boundary-punctuation stripping before the
  /// common-instruction-phrase denylist lookup.
  static bool isCommonInstructionPhraseForTest(String text) =>
      isCommonInstructionPhrase(text);

  static bool isCommonInstructionPhrase(String text) {
    // P2-#12: strip boundary punctuation before matching, so "no smoking:"
    // and "keep out;" are still recognized instead of being exempted.
    final String normalized = text
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'^[\p{P}]+|[\p{P}]+$', unicode: true), '');
    return _commonInstructionPhrases.contains(normalized);
  }
}
