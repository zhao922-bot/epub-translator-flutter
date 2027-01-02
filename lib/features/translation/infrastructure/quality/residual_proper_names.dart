part of 'quality_document_residual.dart';

void _clearMatchingInvertedIndexPersonNames(
  Document sourceDocument,
  Document translatedDocument,
) {
  final List<Element> sourceTerms = sourceDocument
      .querySelectorAll('span')
      .where(_isLeafIndexTerm)
      .toList(growable: false);
  final List<Element> translatedTerms = translatedDocument
      .querySelectorAll('span')
      .where(_isLeafIndexTerm)
      .toList(growable: false);
  if (sourceTerms.length != translatedTerms.length) {
    return;
  }

  for (int index = 0; index < sourceTerms.length; index += 1) {
    final Element sourceElement = sourceTerms[index];
    final Element translatedElement = translatedTerms[index];
    final String? sourceName = _canonicalInvertedIndexPersonName(
      sourceElement.text,
    );
    final String? translatedName =
        _canonicalInvertedIndexPersonName(translatedElement.text) ??
        _canonicalRetainedPersonName(
          QualityScriptUtils.normalizeText(translatedElement.text),
        );
    if (sourceName == null ||
        translatedName == null ||
        sourceName != translatedName ||
        !_sameElementAttributes(sourceElement, translatedElement) ||
        _taggedElementStructurePath(sourceElement) !=
            _taggedElementStructurePath(translatedElement)) {
      continue;
    }
    sourceElement.text = '';
    translatedElement.text = '';
  }
}

bool _sameElementAttributes(Element source, Element translated) {
  if (source.attributes.length != translated.attributes.length) {
    return false;
  }
  for (final MapEntry<Object, String> attribute in source.attributes.entries) {
    if (translated.attributes[attribute.key] != attribute.value) {
      return false;
    }
  }
  return true;
}

bool _isLeafIndexTerm(Element element) {
  if (element.children.isNotEmpty || element.parent?.localName != 'li') {
    return false;
  }
  return (element.attributes['epub:type'] ?? '')
      .split(RegExp(r'\s+'))
      .map((String token) => token.toLowerCase())
      .contains('index-term');
}

String? _canonicalInvertedIndexPersonName(String text) {
  final String normalized = QualityScriptUtils.normalizeText(text);
  final List<String> commaParts = normalized
      .split(',')
      .map((String part) => part.trim())
      .toList(growable: true);
  if (commaParts.length == 3 && commaParts.last.isEmpty) {
    commaParts.removeLast();
  }
  if (commaParts.length != 2 ||
      commaParts.first.isEmpty ||
      commaParts.last.isEmpty) {
    return null;
  }

  final String surname = commaParts.first;
  final String givenNames = commaParts.last;
  final List<String> surnameWords = QualityScriptUtils.englishWorkTitleWords(
    surname,
  );
  const Set<String> lowercaseSurnameParticles = <String>{
    'da',
    'de',
    'del',
    'der',
    'di',
    'dos',
    'du',
    'la',
    'le',
    'van',
    'von',
  };
  if (surnameWords.length < 2 ||
      !lowercaseSurnameParticles.contains(surnameWords.first.toLowerCase())) {
    return null;
  }

  final List<String> normalizedSurnameWords = surnameWords
      .map(
        (String word) => lowercaseSurnameParticles.contains(word.toLowerCase())
            ? word.toLowerCase()
            : word,
      )
      .toList(growable: false);

  final String naturalOrder = '$givenNames ${normalizedSurnameWords.join(' ')}';
  final List<String> naturalWords = QualityScriptUtils.englishWorkTitleWords(
    naturalOrder,
  );
  if (naturalWords.length < 3 || naturalWords.length > 6) {
    return null;
  }
  return _canonicalRetainedPersonName(naturalOrder);
}

/// Recognize bounded, source-owned company/brand enumerations. A lowercase
/// brand between named companies is not a prose sentence. Require explicit
/// source context, at least three single-token names and two capitalized or
/// mixed-case anchors; exempt only the same ordered list in translated text.
void _clearSourceOwnedCompanyLists(
  Document source,
  Document translated, {
  required String targetLanguage,
}) {
  final targets = _textNodes(translated);
  if (!QualityScriptUtils.hasTargetScript(
    translated.body?.text ?? '',
    targetLanguage: targetLanguage,
  )) {
    return;
  }
  const name = r"[A-Za-z][A-Za-z0-9'’\-]{1,39}";
  final lists = RegExp(
    r'\b(?:invested\s+in|(?:companies|brands|platforms|firms)'
    r'(?:\s+(?:include|including|such\s+as|like|called|named))?)\s+'
    '($name(?:\\s*,\\s*(?:and\\s+)?$name){2,7})'
    r'(?=\s*(?:[,;.)]|$))',
    caseSensitive: false,
  );
  for (final original in _textNodes(source)) {
    for (final match in lists.allMatches(original.data).toList()) {
      final list = match
          .group(1)!
          .replaceFirst(
            RegExp(
              r',\s*(?:and\s+)?(?:others|more|etc)$',
              caseSensitive: false,
            ),
            '',
          );
      final names = list
          .split(',')
          .map(
            (item) => item.trim().replaceFirst(
              RegExp(r'^and\s+', caseSensitive: false),
              '',
            ),
          )
          .toList();
      if (names.length < 3 ||
          names.where((item) => RegExp(r'[A-Z]').hasMatch(item)).length < 2 ||
          _looksLikeSentenceOrInstruction(names.join(' '))) {
        continue;
      }
      final retained = RegExp(
        r"(?<![A-Za-z0-9'’\-])" +
            names.map(RegExp.escape).join(r'\s*[,，、]\s*(?:and\s+)?') +
            r"(?![A-Za-z0-9'’\-]|\s+[A-Za-z])",
      );
      for (final target in targets) {
        if (!retained.hasMatch(target.data)) continue;
        target.data = target.data.replaceFirst(retained, ' ');
        original.data = original.data.replaceFirst(list, ' ');
        break;
      }
    }
  }
}

void _clearRetainedProperNames(
  Document sourceDocument,
  Document translatedDocument,
) {
  final List<Element> sourceInline = sourceDocument.querySelectorAll(
    'i, em, cite',
  );
  final List<Element> translatedInline = translatedDocument.querySelectorAll(
    'i, em, cite',
  );
  if (sourceInline.length != translatedInline.length) {
    return;
  }
  final List<int> retainedNameIndexes = <int>[];
  final Map<Node, List<String>> retainedNamesByBlock = <Node, List<String>>{};
  for (int index = 0; index < sourceInline.length; index += 1) {
    final Element sourceElement = sourceInline[index];
    final Element translatedElement = translatedInline[index];
    final String sourceText = QualityScriptUtils.normalizeText(
      sourceElement.text,
    );
    final Node contextRoot =
        _nearestSemanticBlock(sourceElement) ??
        sourceDocument.body ??
        sourceDocument;
    final List<String> precedingRetainedNames = retainedNamesByBlock
        .putIfAbsent(contextRoot, () => <String>[]);
    final bool matchingCreditName =
        sourceText ==
            QualityScriptUtils.normalizeText(translatedElement.text) &&
        _hasRetainedProperNameContext(
          sourceDocument,
          sourceElement,
          precedingRetainedNames,
        );
    final bool matchingEpigraphAttribution = _isMatchingEpigraphAttribution(
      sourceElement,
      translatedElement,
    );
    if (sourceElement.localName == translatedElement.localName &&
        _elementStructurePath(sourceElement) ==
            _elementStructurePath(translatedElement) &&
        sourceElement.children.isEmpty &&
        translatedElement.children.isEmpty &&
        _looksLikeRetainedProperName(sourceText) &&
        (matchingCreditName || matchingEpigraphAttribution)) {
      retainedNameIndexes.add(index);
      precedingRetainedNames.add(sourceText);
    }
  }
  for (final int index in retainedNameIndexes) {
    sourceInline[index].text = '';
    translatedInline[index].text = '';
  }
}

bool _isMatchingEpigraphAttribution(
  Element sourceElement,
  Element translatedElement,
) {
  if (!_isEpigraphAttributionLocation(sourceElement) ||
      !_isEpigraphAttributionLocation(translatedElement)) {
    return false;
  }
  final String? sourceName = _epigraphAttributionName(sourceElement.text);
  final String? translatedName = _epigraphAttributionName(
    translatedElement.text,
  );
  return sourceName != null &&
      translatedName != null &&
      sourceName == translatedName;
}

bool _isEpigraphAttributionLocation(Element element) {
  final Node? paragraphNode = element.parentNode;
  if (paragraphNode is! Element || paragraphNode.localName != 'p') {
    return false;
  }
  if (!_hasEpigraphAttributionSemantics(paragraphNode)) {
    return false;
  }
  final Node? blockquoteNode = paragraphNode.parentNode;
  if (blockquoteNode is! Element || blockquoteNode.localName != 'blockquote') {
    return false;
  }
  final List<Element> inlineCandidates = paragraphNode.querySelectorAll(
    'i, em, cite',
  );
  if (inlineCandidates.length != 1 ||
      !identical(inlineCandidates.single, element) ||
      _hasVisibleTextBeforeChild(paragraphNode, element) ||
      !_hasVisibleTextAfterChild(paragraphNode, element)) {
    return false;
  }
  final List<Element> visibleParagraphs = blockquoteNode.children
      .where(
        (Element child) =>
            child.localName == 'p' &&
            QualityScriptUtils.normalizeText(child.text).isNotEmpty,
      )
      .toList(growable: false);
  return visibleParagraphs.length >= 2 &&
      identical(visibleParagraphs.last, paragraphNode);
}

bool _hasEpigraphAttributionSemantics(Element paragraph) {
  final Set<String> classTokens = paragraph.classes
      .map((String token) => token.toLowerCase())
      .toSet();
  const Set<String> recognizedClasses = <String>{
    'attribution',
    'epi-att',
    'epigraph-attribution',
    'epigraph-author',
    'quote-attribution',
    'quote-author',
  };
  return classTokens.any(recognizedClasses.contains);
}

bool _hasVisibleTextBeforeChild(Element parent, Node target) {
  for (final Node child in parent.nodes) {
    if (identical(child, target)) {
      return false;
    }
    if (QualityScriptUtils.normalizeText(child.text ?? '').isNotEmpty) {
      return true;
    }
  }
  return true;
}

bool _hasVisibleTextAfterChild(Element parent, Node target) {
  bool foundTarget = false;
  for (final Node child in parent.nodes) {
    if (identical(child, target)) {
      foundTarget = true;
      continue;
    }
    if (foundTarget &&
        QualityScriptUtils.normalizeText(child.text ?? '').isNotEmpty) {
      return true;
    }
  }
  return false;
}

String? _epigraphAttributionName(String text) {
  final String normalized = QualityScriptUtils.normalizeText(text);
  final RegExpMatch? match = RegExp(
    r'^(?:[-\u2012\u2013\u2014\u2015]\s*)+(.+?)[,，;；:：]\s*$',
  ).firstMatch(normalized);
  if (match == null) {
    return null;
  }
  final String name = QualityScriptUtils.normalizeText(match.group(1) ?? '');
  return _canonicalRetainedPersonName(name);
}

String? _canonicalRetainedPersonName(String name) {
  if (name.isEmpty || _looksLikeSentenceOrInstruction(name)) {
    return null;
  }
  for (final int rune in name.runes) {
    final bool allowedSeparator =
        rune == 0x20 ||
        rune == 0x27 ||
        rune == 0x2D ||
        rune == 0x2E ||
        rune == 0x2018 ||
        rune == 0x2019;
    if (!QualityScriptUtils.isLatinLetterRune(rune) &&
        !QualityScriptUtils.isCombiningDiacriticalMark(rune) &&
        !allowedSeparator) {
      return null;
    }
  }
  final List<String> words = QualityScriptUtils.englishWorkTitleWords(name);
  if (words.length < 2 || words.length > 6) {
    return null;
  }
  if (const <String>{
    'a',
    'an',
    'the',
    'this',
    'these',
    'those',
  }.contains(words.first.toLowerCase())) {
    return null;
  }
  const Set<String> nameParticles = <String>{
    'da',
    'de',
    'del',
    'der',
    'di',
    'dos',
    'du',
    'la',
    'le',
    'van',
    'von',
  };
  for (final String word in words) {
    if (nameParticles.contains(word.toLowerCase())) {
      continue;
    }
    final String first = String.fromCharCode(word.runes.first);
    if (first != first.toUpperCase() || first == first.toLowerCase()) {
      return null;
    }
  }
  return words.join(' ');
}

bool _looksLikeRetainedProperName(String text) {
  final List<String> words = QualityScriptUtils.englishWorkTitleWords(text);
  if (words.length < 2 || words.length > 6) {
    return false;
  }
  const Set<String> nameParticles = <String>{
    'and',
    'da',
    'de',
    'del',
    'der',
    'di',
    'dos',
    'du',
    'la',
    'le',
    'of',
    'the',
    'van',
    'von',
  };
  final List<String> significantWords = words
      .where((String word) => !nameParticles.contains(word.toLowerCase()))
      .toList();
  if (significantWords.isEmpty) {
    return false;
  }
  final int titleCaseOrInitialWords = significantWords.where((String word) {
    final String first = String.fromCharCode(word.runes.first);
    return first == first.toUpperCase() && first != first.toLowerCase();
  }).length;
  return titleCaseOrInitialWords / significantWords.length > 0.5;
}

bool _hasRetainedProperNameContext(
  Document sourceDocument,
  Element sourceElement,
  List<String> precedingRetainedNames,
) {
  final String precedingText = _sourceTextBeforeNode(
    sourceDocument,
    sourceElement,
    maxLength: null,
  ).toLowerCase();
  final List<RegExpMatch> creditCues = RegExp(
    r'\b(?:(?:written|edited|designed|illustrated|translated|photographed|compiled|created)\s+by|(?:book|cover|jacket)\s+design\s+by|(?:graphics|illustrations|art)\s+by)\s*(?:[:\-–—]\s*)?',
  ).allMatches(precedingText).toList();
  if (creditCues.isEmpty) {
    return false;
  }
  String remaining = precedingText.substring(creditCues.last.end).trim();
  if (remaining.isEmpty) {
    return true;
  }
  bool consumedRetainedName = false;
  for (final String retainedName in precedingRetainedNames) {
    final String normalizedName = retainedName.toLowerCase();
    if (!_startsWithWholeCreditName(remaining, normalizedName)) {
      continue;
    }
    remaining = remaining.substring(normalizedName.length).trimLeft();
    remaining = remaining.replaceFirst(
      RegExp(r'^(?:(?:and\b|&|[,;])\s*)+'),
      '',
    );
    consumedRetainedName = true;
  }
  return consumedRetainedName && remaining.trim().isEmpty;
}

bool _startsWithWholeCreditName(String text, String name) {
  if (!text.startsWith(name)) {
    return false;
  }
  if (text.length == name.length) {
    return true;
  }
  final String next = text.substring(name.length, name.length + 1);
  return RegExp(r'[\s,&;]').hasMatch(next);
}
