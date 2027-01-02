part of 'quality_document_residual.dart';

List<Element> _outermostWorkTitleCandidates(Document document) {
  return document.querySelectorAll('i, em, cite').where((Element candidate) {
    if (candidate.localName == 'cite') {
      return !_hasAncestorWithTag(candidate, const <String>{'cite'});
    }
    return !_hasAncestorWithTag(candidate, const <String>{'i', 'em', 'cite'}) &&
        candidate.querySelector('cite') == null;
  }).toList();
}

bool _hasAncestorWithTag(Element element, Set<String> tags) {
  Node? ancestor = element.parentNode;
  while (ancestor != null) {
    if (ancestor is Element && tags.contains(ancestor.localName)) {
      return true;
    }
    ancestor = ancestor.parentNode;
  }
  return false;
}

String _elementStructurePath(Element element) {
  final List<int> indexes = <int>[];
  Node? current = element;
  while (current is Element && current.localName != 'body') {
    final Node? parent = current.parentNode;
    if (parent == null) {
      break;
    }
    indexes.add(parent.children.indexOf(current));
    current = parent;
  }
  return indexes.reversed.join('/');
}

bool _looksLikeEnglishWorkTitle(String text) {
  final String normalized = QualityScriptUtils.normalizeText(text);
  if (normalized.isEmpty || normalized.length > 140) {
    return false;
  }
  // Source HTML often keeps a trailing period inside italicized titles
  // ("The Great Reckoning.") without making them ordinary sentences.
  final String titleCore = normalized.replaceFirst(RegExp(r'[.!?。！？]+$'), '');
  if (titleCore.isEmpty || titleCore.length > 140) {
    return false;
  }
  // Short abbreviations inside a title (for example `Alt. Abracadabra`)
  // are not sentence punctuation. Remove those abbreviation periods before
  // checking for punctuation that should disqualify a title candidate.
  final String withoutAbbreviationPeriods = titleCore
      .replaceAll(RegExp(r'\b(?:[A-Za-z]\.){2,}(?=\s|$)'), '')
      .replaceAll(RegExp(r'\b[A-Za-z]{1,3}\.(?=\s+[A-Z])'), '');
  if (RegExp(r'[.!?。！？]').hasMatch(withoutAbbreviationPeriods) ||
      RegExp(
        r'[\u0400-\u04FF\u0600-\u06FF\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]',
      ).hasMatch(titleCore)) {
    return false;
  }
  final List<String> words = QualityScriptUtils.englishWorkTitleWords(
    titleCore,
  );
  // Two-word title-case names are common for books and newsletters
  // ("Strategic Investment", "Blade Runner").
  return words.length >= 2 &&
      words.length <= 16 &&
      QualityResidualDetector.looksLikeEnglishTitleOrName(words);
}

bool _looksLikeSentenceOrInstruction(String text) {
  final List<String> words = QualityScriptUtils.englishWorkTitleWords(
    text,
  ).map((String word) => word.toLowerCase()).toList(growable: false);
  if (words.isEmpty) {
    return false;
  }
  const Set<String> commandOpeners = <String>{
    'click',
    'close',
    'continue',
    'do',
    "don't",
    'enter',
    'follow',
    'never',
    'open',
    'please',
    'press',
    'read',
    'restart',
    'select',
    'sign',
    'start',
    'stop',
    'tap',
    'turn',
    'wait',
  };
  if (commandOpeners.contains(words.first)) {
    return true;
  }
  const Set<String> sentenceSubjects = <String>{
    'he',
    'i',
    'it',
    'she',
    'that',
    'these',
    'they',
    'this',
    'those',
    'we',
    'you',
  };
  if (sentenceSubjects.contains(words.first)) {
    return true;
  }
  const Set<String> auxiliariesAndModals = <String>{
    'am',
    'are',
    'can',
    'could',
    'did',
    'do',
    'does',
    'had',
    'has',
    'have',
    'is',
    'may',
    'might',
    'must',
    'shall',
    'should',
    'was',
    'were',
    'will',
    'would',
  };
  if (words.any(auxiliariesAndModals.contains)) {
    return true;
  }
  return words.length >= 2 &&
      words[0] == 'important' &&
      const <String>{
        'information',
        'notice',
        'safety',
        'warning',
      }.contains(words[1]);
}

bool _looksLikeImperativeOrNotice(String text) {
  final List<String> words = QualityScriptUtils.englishWorkTitleWords(
    text,
  ).map((String word) => word.toLowerCase()).toList(growable: false);
  if (words.isEmpty) {
    return false;
  }
  const Set<String> imperativeOpeners = <String>{
    'click',
    'close',
    'continue',
    'do',
    "don't",
    'enter',
    'follow',
    'never',
    'open',
    'please',
    'press',
    'read',
    'restart',
    'select',
    'sign',
    'start',
    'stop',
    'tap',
    'turn',
    'wait',
  };
  return imperativeOpeners.contains(words.first) ||
      (words.length >= 2 &&
          words.first == 'important' &&
          const <String>{
            'information',
            'notice',
            'safety',
            'warning',
          }.contains(words[1]));
}

String _sourceTextBeforeNode(
  Document document,
  Node target, {
  int? maxLength = 120,
}) {
  final StringBuffer precedingText = StringBuffer();

  bool collectUntilTarget(Node node) {
    if (identical(node, target)) {
      return true;
    }
    if (node.nodeType == Node.TEXT_NODE) {
      precedingText.write(' ${node.text ?? ''}');
      return false;
    }
    for (final Node child in node.nodes) {
      if (collectUntilTarget(child)) {
        return true;
      }
    }
    return false;
  }

  collectUntilTarget(
    _nearestSemanticBlock(target) ?? document.body ?? document,
  );
  final String normalized = QualityScriptUtils.normalizeText(
    precedingText.toString(),
  );
  return maxLength == null || normalized.length <= maxLength
      ? normalized
      : normalized.substring(normalized.length - maxLength);
}

Element? _nearestSemanticBlock(Node target) {
  const Set<String> semanticBlockTags = <String>{
    'p',
    'li',
    'blockquote',
    'dd',
    'dt',
    'figcaption',
    'caption',
    'summary',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'td',
    'th',
  };
  Node? ancestor = target.parentNode;
  while (ancestor != null) {
    if (ancestor is Element && semanticBlockTags.contains(ancestor.localName)) {
      return ancestor;
    }
    ancestor = ancestor.parentNode;
  }
  return null;
}

bool _hasWorkTitleSemantics(
  Document document,
  Element element,
  String title, {
  required Map<Node, WorkTitleBlockContext> contexts,
}) {
  final Element? semanticBlock = _nearestSemanticBlock(element);
  if (semanticBlock != null && _hasSignatureSemantics(semanticBlock)) {
    return false;
  }
  if (element.localName == 'cite' || element.querySelector('cite') != null) {
    return true;
  }
  if (_looksLikeImperativeOrNotice(title)) {
    return false;
  }
  // 性能-#39: the text around the candidate is traversed once here and
  // shared by every context check below, instead of re-traversed per
  // check (O(checks × text)). The 120-char window is a suffix of the
  // full preceding text, so one traversal serves both.
  final root = semanticBlock ?? document.body ?? document;
  final context = contexts.putIfAbsent(root, () => WorkTitleBlockContext(root));
  final span = context.spans[element]!;
  final String precedingFull = QualityScriptUtils.normalizeText(
    context.text.substring(0, span.$1),
  );
  final String precedingText = precedingFull.length <= 120
      ? precedingFull
      : precedingFull.substring(precedingFull.length - 120);
  final String followingText = QualityScriptUtils.normalizeText(
    context.text.substring(span.$2),
  );
  return _hasExplicitWorkReferenceContext(precedingText) ||
      _hasAttributedWorkContext(precedingText, followingText) ||
      _hasDescriptiveWorkContext(precedingText) ||
      _hasBibliographicContext(
        precedingFull,
        followingText,
        semanticBlock,
        title,
      ) ||
      _hasSubjectWorkContext(followingText) ||
      _hasNamedPublicationContext(precedingText) ||
      _hasSerialWorkTitleContext(
        element,
        precedingText,
        semanticBlock,
        title,
      ) ||
      _isOnlyTitleInSemanticBlock(semanticBlock, title);
}

bool _hasExplicitWorkReferenceContext(String precedingText) {
  final String lower = precedingText.toLowerCase();
  return RegExp(
    r'(?:\bauthors?\s+of|\bwriters?\s+of|\b(?:book|novel|work|essay|article|report|study|volume|memoir|guide|paper|newsletter|magazine|journal)(?:\s+(?:called|named|titled))?|\b(?:read|reading)|\bwent\s+into)\s*(?:[:\-–—]\s*)?$',
  ).hasMatch(lower);
}

bool _hasAttributedWorkContext(String precedingText, String followingText) {
  final String lower = precedingText.toLowerCase();
  if (!RegExp(r'(?:^|\s)(?:in|within)\s*$').hasMatch(lower)) {
    return false;
  }
  return RegExp(
    r"^[,;:]?\s*[A-Z][A-Za-z'’\-]*(?:\s+[A-Z][A-Za-z'’\-]*){0,3}\s+(?:argues?|contends?|describes?|explains?|maintains?|notes?|observes?|proposes?|writes?)\b",
  ).hasMatch(followingText);
}

bool _hasDescriptiveWorkContext(String precedingText) {
  final String lower = precedingText.toLowerCase();
  return RegExp(
    r"(?:\b(?:his|her|their|the)\s+)?(?:acclaimed|award-winning|best-selling|celebrated|classic|famous|influential|landmark|seminal)(?:\s+(?:book|essay|memoir|novel|report|study|work))?\s*$",
  ).hasMatch(lower);
}

bool _hasSubjectWorkContext(String followingText) {
  return RegExp(
    r'^(?:[,;:]?\s*)?(?:'
    r'builds?\s+upon|draws?\s+(?:on|from)|is\s+based\s+on|'
    r'explores?|examines?|argues?|contends?|describes?|chronicles?|'
    r'recounts?|presents?|offers?|provides?|remains?|became|becomes|'
    r'changed|continues?|develops?|extends?|follows?|'
    r'is\s+a|was\s+a|were|are\s+a'
    r')\b',
    caseSensitive: false,
  ).hasMatch(followingText);
}

bool _hasNamedPublicationContext(String precedingText) {
  final String lower = precedingText.toLowerCase();
  return RegExp(
    r'(?:\b(?:our|the|his|her|their)\s+)?(?:newsletter|magazine|journal|newspaper|column|periodical|publication|bulletin|digest)\b[,:\s]*$',
  ).hasMatch(lower);
}

bool _hasSerialWorkTitleContext(
  Element element,
  String precedingText,
  Element? semanticBlock,
  String title,
) {
  final String lower = precedingText.toLowerCase();
  if (!RegExp(r'\b(?:and|or)\s*$').hasMatch(lower)) {
    return false;
  }
  final Element? block = semanticBlock;
  if (block == null) {
    return false;
  }
  for (final Element candidate in block.querySelectorAll('i, em, cite')) {
    if (identical(candidate, element)) {
      continue;
    }
    final String other = QualityScriptUtils.normalizeText(candidate.text);
    if (other != title && _looksLikeEnglishWorkTitle(other)) {
      return true;
    }
  }
  return false;
}

bool _hasBibliographicContext(
  String precedingFull,
  String followingText,
  Element? semanticBlock,
  String title,
) {
  final Element? block = semanticBlock;
  if (block == null) {
    return false;
  }
  final String blockText = QualityScriptUtils.normalizeText(block.text);
  if (blockText == title) {
    return false;
  }
  final String before = precedingFull;
  final String after = followingText;
  final bool hasYearOrIdentifier = RegExp(
    r'\b(?:18|19|20)\d{2}\b|\bISBN\b|(?:(?:https?|ftp)://|www\.)',
    caseSensitive: false,
  ).hasMatch('$before $after');
  final bool hasAuthorLikePrefix = RegExp(
    r"(?:^|[.;])\s*[A-Z][A-Za-z'’\-]+,\s*(?:[A-Z][A-Za-z'’\-]*\s*){1,4}[.:]?\s*$",
  ).hasMatch(before);
  return hasYearOrIdentifier && hasAuthorLikePrefix;
}

bool _isOnlyTitleInSemanticBlock(Element? semanticBlock, String title) {
  final Element? block = semanticBlock;
  if (block == null || QualityScriptUtils.normalizeText(block.text) != title) {
    return false;
  }
  final int wordCount = QualityScriptUtils.englishWorkTitleWords(title).length;
  return wordCount <= 4 || !_looksLikeSentenceOrInstruction(title);
}
