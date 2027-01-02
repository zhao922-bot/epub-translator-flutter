part of 'quality_document_residual.dart';

/// Work titles appearing inside source-language `<i>/<em>/<cite>` nodes.
/// Computed before any clearing logic, so retained titles can be verified
/// even after the source copies are scrubbed from the parsed document.
Set<String> _sourceInlineWorkTitles(Document document) {
  return document
      .querySelectorAll('i, em, cite')
      .map(
        (Element element) => _normalizedWorkTitleText(
          QualityScriptUtils.normalizeText(element.text),
        ),
      )
      .where(
        (String title) => title.isNotEmpty && _looksLikeEnglishWorkTitle(title),
      )
      .toSet();
}

bool _hasRemainingTranslatedInlineResidual(
  Document translatedDocument, {
  required Set<String> sourceInlineWorkTitles,
}) {
  return translatedDocument
      .querySelectorAll('i, em, cite')
      .any(
        (Element element) =>
            _looksLikeEnglishWorkTitle(
              QualityScriptUtils.normalizeText(element.text),
            ) &&
            !sourceInlineWorkTitles.contains(
              _normalizedWorkTitleText(
                QualityScriptUtils.normalizeText(element.text),
              ),
            ),
      );
}

/// Clears matching retained work-title nodes from `<i>/<em>/<cite>` in both
/// the source and translated documents, so a title kept verbatim in its own
/// emphasis node is not later misread as untranslated source prose. A
/// title-like node in the translation is only cleared when an equivalent
/// source node exists, keeping genuinely untranslated emphasis prose intact.
void _clearInlineEmphasisTitleNodes(
  Document sourceDocument,
  Document translatedDocument,
) {
  // Only clear retained title nodes when the surrounding block was actually
  // translated (has target-script context). A block that is still entirely
  // English — for example an untranslated emphasized instruction like
  // `Important Safety Information For All New Device Owners Today` — must
  // not be exempted just because its emphasis text is title-cased.
  final String translatedBody =
      translatedDocument.body?.text ?? translatedDocument.text ?? '';
  final bool hasTargetScriptContext = RegExp(
    r'[\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]',
  ).hasMatch(translatedBody);
  if (!hasTargetScriptContext) {
    return;
  }
  final List<Element> sourceTitles = sourceDocument
      .querySelectorAll('i, em, cite')
      .where(
        (Element element) =>
            _looksLikeEnglishWorkTitle(
              QualityScriptUtils.normalizeText(element.text),
            ) &&
            !_looksLikeSentenceOrInstruction(
              QualityScriptUtils.normalizeText(element.text),
            ),
      )
      .toList(growable: false);
  // Imperative / instruction-like emphasis (for example
  // `Please Read All Instructions Before Continuing`) is never a work title
  // even when it is title-cased, so leave it in place to be caught by the
  // residual checks.
  final List<Element> translatedTitles = translatedDocument
      .querySelectorAll('i, em, cite')
      .where(
        (Element element) =>
            _looksLikeEnglishWorkTitle(
              QualityScriptUtils.normalizeText(element.text),
            ) &&
            !_looksLikeSentenceOrInstruction(
              QualityScriptUtils.normalizeText(element.text),
            ),
      )
      .toList(growable: false);
  for (final Element translatedTitle in translatedTitles) {
    final String normalized = _normalizedWorkTitleText(
      QualityScriptUtils.normalizeText(translatedTitle.text),
    );
    if (normalized.isEmpty) {
      continue;
    }
    for (final Element sourceTitle in sourceTitles) {
      if (_normalizedWorkTitleText(
            QualityScriptUtils.normalizeText(sourceTitle.text),
          ) ==
          normalized) {
        translatedTitle.text = '';
        sourceTitle.text = '';
        break;
      }
    }
  }
}

bool _hasSourceOwnedShortEnglishProse(
  Document sourceDocument,
  Document translatedDocument, {
  bool isBibliographicEntry = false,
}) {
  if (isBibliographicEntry) {
    // A bibliography / endnote entry conventionally keeps several fields in
    // the original language: author names, journal names, volume/issue/year
    // and page numbers, publisher and city. These retained fields appear as
    // `allSourceEnglishRetained` text nodes that are exactly the same in the
    // source and the translation, so the per-node prose check below would
    // mistake them for untranslated sentences. When the surrounding entry was
    // actually translated (it contains target-script text), skip the per-node
    // check; a completely untranslated entry is still rejected because no
    // target-script context exists to gate this exemption.
    final String translatedBody =
        translatedDocument.body?.text ?? translatedDocument.text ?? '';
    final bool hasTargetScriptContext = RegExp(
      r'[\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]',
    ).hasMatch(translatedBody);
    if (hasTargetScriptContext) {
      return false;
    }
  }
  // Retained work titles inside their own `<i>/<em>/<cite>` nodes are
  // deliberate (for example the newsletter title <i>Strategic Investment</i>
  // kept verbatim inside otherwise-translated prose). Clear the matching
  // source/translation title nodes before the pairwise text-node comparison
  // so they are not mistaken for untranslated source prose.
  _clearInlineEmphasisTitleNodes(sourceDocument, translatedDocument);
  final List<Text> sourceTextNodes = _textNodes(sourceDocument);
  final List<Text> translatedTextNodes = _textNodes(translatedDocument);
  if (sourceTextNodes.length == translatedTextNodes.length) {
    for (int index = 0; index < sourceTextNodes.length; index += 1) {
      if (_hasSuspiciousSourceOwnedEnglishText(
        sourceTextNodes[index].data,
        translatedTextNodes[index].data,
      )) {
        return true;
      }
    }
    return false;
  }
  return _hasSuspiciousSourceOwnedEnglishText(
    sourceDocument.body?.text ?? sourceDocument.text ?? '',
    translatedDocument.body?.text ?? translatedDocument.text ?? '',
  );
}

List<Text> _textNodes(Document document) {
  final List<Text> result = <Text>[];

  void collect(Node node) {
    if (node is Text) {
      result.add(node);
      return;
    }
    if (node is Element &&
        const <String>{'script', 'style'}.contains(node.localName)) {
      return;
    }
    for (final Node child in node.nodes) {
      collect(child);
    }
  }

  collect(document.body ?? document);
  return result;
}

bool _hasSuspiciousSourceOwnedEnglishText(
  String sourceText,
  String translatedText,
) {
  final String strippedSource = QualityScriptUtils.stripNonLinguisticTokens(
    sourceText,
  );
  final String strippedTranslated = QualityScriptUtils.stripNonLinguisticTokens(
    translatedText,
  );
  final List<String> sourceWords = QualityScriptUtils.englishWorkTitleWords(
    strippedSource,
  );
  final List<String> translatedWords = QualityScriptUtils.englishWorkTitleWords(
    strippedTranslated,
  );
  if (sourceWords.length < 2 || translatedWords.length < 2) {
    return false;
  }

  final bool hasTargetLanguageContext = RegExp(
    r'[\u0400-\u04FF\u0600-\u06FF\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]',
  ).hasMatch(strippedTranslated);
  final bool allSourceEnglishRetained =
      sourceWords.length == translatedWords.length &&
      _sameWordsIgnoreCase(sourceWords, translatedWords);
  if (allSourceEnglishRetained) {
    if (!hasTargetLanguageContext) {
      // A lone retained epigraph attribution (`—CHARLES TILLY`) is a
      // deliberate retention, not an untranslated sentence. Requiring the
      // leading dash keeps ordinary unmodified `sig` text (for example
      // `Peter Thiel` or `Los Angeles`) out of this exemption.
      if (RegExp(r'^[-–—]').hasMatch(strippedSource.trim())) {
        final String name = QualityScriptUtils.normalizeText(
          strippedSource,
        ).replaceFirst(RegExp(r'^[-–—]\s*'), '');
        if (_canonicalRetainedPersonName(name) != null) {
          return false;
        }
      }
      // A short all-lowercase transliteration/term retained verbatim in
      // both source and translated inline node (for example the pinyin
      // gloss `chum yum`) is a deliberate term retention, not an
      // untranslated sentence. Only very short lowercase runs qualify so
      // title-case proper names such as `Peter Thiel` or `Los Angeles`
      // and full English sentences still fail.
      if (_looksLikeSentenceOrInstruction(strippedTranslated) ||
          QualityDocumentResidual.isCommonInstructionPhrase(
            strippedTranslated,
          ) ||
          RegExp(r'[.!?。！？]').hasMatch(strippedTranslated)) {
        return true;
      }
      final bool isShortLowercaseTransliteration =
          translatedWords.isNotEmpty &&
          translatedWords.length <= 4 &&
          translatedWords.every((String word) => word == word.toLowerCase()) &&
          !RegExp(r'[.!?]').hasMatch(strippedTranslated) &&
          // P2-#20: common instruction/signal phrases ("do not enter")
          // are ordinary untranslated prose, not transliterated terms.
          !QualityDocumentResidual.isCommonInstructionPhrase(
            strippedTranslated,
          );
      if (isShortLowercaseTransliteration) {
        return false;
      }
      return true;
    }
    // A retained English work title inside an otherwise-translated inline
    // node (for example 《道德与立法原理导论》（An Introduction to the
    // Principles of Morals and Legislation）) is a deliberate original-title
    // gloss marked with CJK book-title brackets. Exempt it before the
    // sentence-ending heuristic so a book title whose source ends with a
    // period is not mistaken for a lone untranslated sentence.
    final bool isCjkMarkedTitle =
        QualityResidualDetector.looksLikeEnglishTitleOrName(translatedWords) &&
        RegExp(r'[《「『〈》」』〉]').hasMatch(strippedTranslated);
    if (isCjkMarkedTitle) {
      return false;
    }
    final bool hasSentenceEnding = RegExp(
      r'''[.!?]["'\u2019\u201D)\]]*\s*$''',
    ).hasMatch(strippedSource.trim());
    if (translatedWords.length >= 3 && hasSentenceEnding) {
      return true;
    }
    if (_looksLikeSentenceOrInstruction(strippedSource)) {
      return true;
    }
    if (QualityResidualDetector.looksLikeEnglishTitleOrName(translatedWords)) {
      return false;
    }
    final bool isStandaloneLowercaseTerm =
        translatedWords.every((String word) => word == word.toLowerCase()) &&
        !RegExp(r'[.!?]').hasMatch(strippedSource);
    return !isStandaloneLowercaseTerm;
  }

  late final glosses = ParenthesizedTermGlossIndex(strippedTranslated);
  for (final List<String> run in _englishRunsSeparatedByTargetScript(
    strippedTranslated,
  )) {
    if (run.length < 2 || !_containsWordSequenceIgnoreCase(sourceWords, run)) {
      continue;
    }
    if (_canonicalRetainedPersonName(run.join(' ')) != null) {
      continue;
    }
    if (QualityResidualDetector.looksLikeEnglishTitleOrName(run) &&
        !_looksLikeSentenceOrInstruction(run.join(' ')) &&
        !QualityDocumentResidual.isCommonInstructionPhrase(run.join(' '))) {
      continue;
    }
    // Legal case names such as `Roe v. Wade` (or the embedded form
    // `Roe v. Wade案`) are conventionally retained verbatim in translated
    // legal/commentary prose. Recognize the `X v. Y` shape so these
    // retentions are not treated as untranslated sentences.
    if (QualityResidualDetector.looksLikeLegalCaseName(run)) {
      continue;
    }
    // An original-term gloss in parentheses after a Chinese translation
    // (for example 南方黑手党（Dixie mafia）) is a deliberate first-use
    // retention. The run may contain a lowercase ordinary word (`mafia`),
    // so it is not title-like, but it still sits inside the parenthesized
    // gloss and must not be treated as untranslated prose.
    final String runText = run.join(' ');
    if (glosses.contains(runText)) {
      continue;
    }
    final bool allLowercase = run.every(
      (String word) => word == word.toLowerCase(),
    );
    final double sourceCoverage = run.length / sourceWords.length;
    if (hasTargetLanguageContext &&
        allLowercase &&
        run.length <= 4 &&
        sourceCoverage < 0.75) {
      continue;
    }
    return true;
  }
  return false;
}

const Set<String> _commonInstructionPhrases = <String>{
  'do not enter',
  'no entry',
  'no admittance',
  'keep out',
  'do not disturb',
  'no smoking',
  'no trespassing',
  'do not touch',
  'no parking',
  'no photographs',
  'no photos',
  'do not feed',
  'mind the gap',
  'no littering',
  'do not litter',
  'keep off the grass',
  'staff only',
  'no exit',
  'do not cross',
  'do not lean',
  'no loitering',
  'do not block',
  'keep clear',
  'do not use',
  'beware of dog',
  'do not spit',
  'no spitting',
  'keep right',
  'keep left',
  'slow down',
  'give way',
};

bool _sameWordsIgnoreCase(List<String> left, List<String> right) {
  if (left.length != right.length) {
    return false;
  }
  for (int index = 0; index < left.length; index += 1) {
    if (left[index].toLowerCase() != right[index].toLowerCase()) {
      return false;
    }
  }
  return true;
}

List<List<String>> _englishRunsSeparatedByTargetScript(String text) {
  final List<List<String>> runs = <List<String>>[];
  List<String> current = <String>[];

  void finishRun() {
    if (current.isNotEmpty) {
      runs.add(current);
      current = <String>[];
    }
  }

  for (final RegExpMatch match in RegExp(
    r"[A-Za-z][A-Za-z'’\-]*|[\u0400-\u04FF\u0600-\u06FF\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]",
  ).allMatches(text)) {
    final String token = match.group(0) ?? '';
    if (RegExp(r'^[A-Za-z]').hasMatch(token)) {
      current.add(token.replaceAll('’', "'"));
    } else {
      finishRun();
    }
  }
  finishRun();
  return runs;
}

bool _containsWordSequenceIgnoreCase(
  List<String> words,
  List<String> candidate,
) {
  if (candidate.length > words.length) {
    return false;
  }
  for (int start = 0; start <= words.length - candidate.length; start += 1) {
    bool matches = true;
    for (int index = 0; index < candidate.length; index += 1) {
      if (words[start + index].toLowerCase() !=
          candidate[index].toLowerCase()) {
        matches = false;
        break;
      }
    }
    if (matches) {
      return true;
    }
  }
  return false;
}
