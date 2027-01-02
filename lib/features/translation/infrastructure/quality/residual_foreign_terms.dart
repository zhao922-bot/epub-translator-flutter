part of 'quality_document_residual.dart';

/// A retained short quotation with an adjacent translated gloss is already
/// bilingual. Clear only its matching inline node in the audit copies, never
/// unrelated prose or another occurrence of the same words.
bool _clearMatchingExplainedInlinePhrases(
  Document source,
  Document translated, {
  required String targetLanguage,
}) {
  if (!QualityScriptUtils.isChineseTargetLanguage(
    targetLanguage.trim().toLowerCase(),
  )) {
    return true;
  }
  final originals = source.querySelectorAll('em, i');
  final outputs = translated.querySelectorAll('em, i');
  if (originals.length != outputs.length) return true;
  for (var index = 0; index < originals.length; index++) {
    final a = originals[index], b = outputs[index];
    final phrase = _normalizedWorkTitleText(_normalizedExplainedPhrase(a.text));
    final translatedPhrase = _normalizedExplainedPhrase(b.text);
    if (a.children.isNotEmpty ||
        b.children.isNotEmpty ||
        phrase.length > 100 ||
        QualityScriptUtils.englishWordCount(phrase) < 2 ||
        QualityScriptUtils.englishWordCount(phrase) > 8 ||
        !RegExp(r"^[A-Za-zÀ-ɏ ,.'’\-]+$").hasMatch(phrase) ||
        !RegExp(r"^[A-Za-zÀ-ɏ ,.'’\-]+$").hasMatch(translatedPhrase) ||
        a.localName != b.localName ||
        _taggedElementStructurePath(a) != _taggedElementStructurePath(b)) {
      continue;
    }
    String following(Element node) {
      final siblings = node.parentNode!.nodes;
      final next = siblings.indexOf(node) + 1;
      return next < siblings.length && siblings[next] is Text
          ? (siblings[next] as Text).data
          : '';
    }

    final after = following(b);
    // Explicit "(Chinese explanation)" or "—Chinese explanation)".
    final marked = RegExp(
      r'^\s*(?:[（(]\s*|[—–:：]+\s*)([^（）()\r\n]{2,160})[）)]',
    ).firstMatch(after);
    var gloss = marked?.group(1);
    if (gloss == null) {
      // A complete, standalone phrase + explanatory sentence. The source
      // must have the same paired layout, not an emphasized word buried in
      // an ordinary paragraph followed by unrelated translated prose.
      final ap = a.parentNode, bp = b.parentNode;
      if (ap is! Element ||
          bp is! Element ||
          ap.localName != 'p' ||
          bp.localName != 'p' ||
          ap.children.length != 1 ||
          bp.children.length != 1 ||
          ap.nodes
              .takeWhile((n) => !identical(n, a))
              .any((n) => (n.text ?? '').trim().isNotEmpty) ||
          bp.nodes
              .takeWhile((n) => !identical(n, b))
              .any((n) => (n.text ?? '').trim().isNotEmpty) ||
          !RegExp(r'^\s*[.。]\s*[A-Z]').hasMatch(following(a)) ||
          QualityScriptUtils.englishWordCount(following(a)) < 3) {
        continue;
      }
      gloss = RegExp(
        r'^\s*[.。]\s*([^。！？\r\n]{2,160})[。！？]\s*$',
      ).firstMatch(after)?.group(1);
    }
    if (gloss == null ||
        RegExp(r'[A-Za-z]').hasMatch(gloss) ||
        RegExp(r'[\u3400-\u9FFF]').allMatches(gloss).length < 2) {
      continue;
    }
    if (phrase != _normalizedWorkTitleText(translatedPhrase)) {
      return false;
    }
    a.text = '';
    b.text = '';
  }
  return true;
}

// Chinese typesetting may localize punctuation while retaining the exact
// words of an explained quotation. This normalization is audit-only.
String _normalizedExplainedPhrase(String text) =>
    QualityScriptUtils.normalizeText(
      text,
    ).replaceAll('。', '.').replaceAll('．', '.').replaceAll('，', ',');

bool _clearMatchingAuditedForeignTerms(
  Document sourceDocument,
  Document translatedDocument, {
  required String targetLanguage,
}) {
  const Map<String, Set<String>> auditedNodeTexts =
      QualityDocumentResidual.auditedForeignTermNodes;
  final List<Element> sourceInline = sourceDocument.querySelectorAll('i, em');
  final List<Element> translatedInline = translatedDocument.querySelectorAll(
    'i, em',
  );
  if (sourceInline.length != translatedInline.length) {
    // A model may fully translate an audited foreign term into the target
    // language and drop the italic wrapper entirely (for example
    // <i>—de facto</i> -> “实际上”), or it may keep the audited term as
    // plain text without the italic wrapper (for example
    // <i>politique,</i> -> “politique”). Both are acceptable: the term
    // itself is approved for retention; the wrapper is presentation only.
    final String translatedVisibleText = QualityScriptUtils.normalizeText(
      translatedDocument.body?.text ?? translatedDocument.text ?? '',
    );
    for (final Element element in sourceInline) {
      if (element.children.isNotEmpty ||
          !auditedNodeTexts.containsKey(element.text)) {
        continue;
      }
      final String core = _auditedCoreText(element.text);
      if (core.isNotEmpty) {
        // Whether the term is translated away or retained verbatim, the
        // source node is no longer a residual to complain about.
        element.text = '';
        if (translatedVisibleText.contains(core)) {
          final List<Element> translatedMatching = translatedDocument
              .querySelectorAll('*')
              .where(
                (Element candidate) =>
                    candidate.children.isEmpty &&
                    QualityScriptUtils.normalizeText(candidate.text) == core,
              )
              .toList(growable: false);
          for (final Element candidate in translatedMatching) {
            candidate.text = '';
          }
        }
      }
    }
    return true;
  }

  for (int index = 0; index < sourceInline.length; index += 1) {
    final Element sourceElement = sourceInline[index];
    final Element translatedElement = translatedInline[index];
    final Set<String>? allowedTranslations =
        auditedNodeTexts[sourceElement.text];
    if (sourceElement.children.isNotEmpty || allowedTranslations == null) {
      continue;
    }
    if (sourceElement.localName != translatedElement.localName ||
        _taggedElementStructurePath(sourceElement) !=
            _taggedElementStructurePath(translatedElement) ||
        !_sameElementAttributes(sourceElement, translatedElement) ||
        translatedElement.children.isNotEmpty) {
      return false;
    }
    final String normalizedTranslated = _normalizeAuditedTerm(
      translatedElement.text,
    );
    final bool normalizedAllowed = allowedTranslations.any(
      (String candidate) =>
          _normalizeAuditedTerm(candidate) == normalizedTranslated,
    );
    if (!normalizedAllowed) {
      if (translatedElement.text.runes.any(
            QualityScriptUtils.isLatinLetterRune,
          ) ||
          !QualityScriptUtils.hasTargetScript(
            translatedElement.text,
            targetLanguage: targetLanguage,
          )) {
        return false;
      }
      continue;
    }
    sourceElement.text = '';
    translatedElement.text = '';
  }
  return true;
}

/// Normalizes only quote variants (curly to straight/absent) and a single
/// trailing comma or period so audited foreign terms still match when the
/// model normalizes quotes or drops the audited boundary comma (for example
/// `“sistema del potere,”` -> `"sistema del potere"`). Any other change --
/// leading whitespace, a semicolon, an internal edit -- must stay a
/// rejection, because those unreviewed forms are exactly what the strict
/// tests require to fail.
String _normalizeAuditedTerm(String value) {
  final String withoutQuotes = value.replaceAll(RegExp(r'[“”"„‟«»]'), '');
  return withoutQuotes.replaceFirst(RegExp(r'[,，。.]$'), '');
}

/// Normalizes a work-title candidate so trailing punctuation (for example
/// `The General Crisis of the Seventeenth Century,`) does not prevent
/// matching the same title retained without that punctuation in the
/// translation.
String _normalizedWorkTitleText(String text) {
  return QualityScriptUtils.normalizeText(
    text,
  ).replaceFirst(RegExp(r'[,;:。，；：.!?！？]+$'), '');
}

/// Whether [translatedText] holds [sourceTitle] as an original-title gloss
/// inside a Chinese book-title wrapper, for example
/// `《道德与立法原理导论》（An Introduction to the Principles of Morals and
/// Legislation）`.
bool _isWorkTitleGlossRetention(String translatedText, String sourceTitle) {
  final String normalizedTranslated = QualityScriptUtils.normalizeText(
    translatedText,
  );
  if (!RegExp(r'[《「『〈（]').hasMatch(normalizedTranslated)) {
    return false;
  }
  final String normalizedSource = _normalizedWorkTitleText(sourceTitle);
  if (normalizedSource.isEmpty) {
    return false;
  }
  return normalizedTranslated.contains(normalizedSource);
}

/// Clears one retained source work title when the model moved it out of its
/// original inline wrapper and placed it inside CJK book-title/parenthesis
/// marks (for example `《The Sovereign Individual》`). This only mutates the
/// parsed quality-check document, never the final HTML returned to callers.
bool _clearCjkMarkedWorkTitleGloss(
  Document translatedDocument,
  String sourceTitle, {
  required String targetLanguage,
}) {
  final String normalizedSource = _normalizedWorkTitleText(sourceTitle);
  if (normalizedSource.isEmpty ||
      _looksLikeSentenceOrInstruction(normalizedSource)) {
    return false;
  }
  final String translatedBody =
      translatedDocument.body?.text ?? translatedDocument.text ?? '';
  if (!QualityScriptUtils.hasTargetScript(
    translatedBody,
    targetLanguage: targetLanguage,
  )) {
    return false;
  }
  final RegExp retainedTitle = RegExp(
    r'[《「『〈（]\s*' +
        RegExp.escape(normalizedSource) +
        r'\s*[,.;:，。；：]?\s*[》」』〉）]',
    caseSensitive: false,
  );
  for (final Text node in _textNodes(translatedDocument)) {
    final String data = node.data;
    final RegExpMatch? match = retainedTitle.firstMatch(data);
    if (match == null) {
      continue;
    }
    final String matchedTitle = match.group(0)!;
    final int titleStart = matchedTitle.toLowerCase().indexOf(
      normalizedSource.toLowerCase(),
    );
    if (titleStart < 0) {
      continue;
    }
    final int absoluteStart = match.start + titleStart;
    node.data = data.replaceRange(
      absoluteStart,
      absoluteStart + normalizedSource.length,
      '',
    );
    return true;
  }
  return false;
}

/// Removes audited foreign terms that the *source* actually contains from
/// [text] before heuristic counts (for example work-title word counting and
/// CJK-adjacent checks) so retained terms such as `patria` or `de facto`
/// are not mistaken for untranslated English prose. Unreviewed source forms
/// (for example `agri deserti` without its audited comma form) stay intact
/// and continue to be flagged.
String _stripSourceAuditedForeignTermsFromText(
  Set<String> sourceCores,
  String text,
) {
  String stripped = text;
  for (final String core in sourceCores) {
    stripped = stripped.replaceAll(
      RegExp(RegExp.escape(core), caseSensitive: false),
      ' ',
    );
  }
  return stripped;
}

Set<String> _sourceAuditedForeignTermCores(Document sourceDocument) {
  final Set<String> sourceCores = <String>{};
  for (final Element element in sourceDocument.querySelectorAll('i, em')) {
    if (element.children.isNotEmpty ||
        !QualityDocumentResidual.auditedForeignTermNodes.containsKey(
          element.text,
        )) {
      continue;
    }
    final String core = _auditedCoreText(element.text);
    if (core.isNotEmpty) {
      sourceCores.add(core);
    }
  }
  return sourceCores;
}

/// Strips surrounding punctuation/quotes/whitespace from an audited source
/// node so we can detect whether the source-language term still appears in
/// the translated text (for example `—de facto` -> `de facto`).
String _auditedCoreText(String value) {
  return value.replaceAll(
    RegExp(r'^[\s\p{P}\p{S}]+|[\s\p{P}\p{S}]+$', unicode: true),
    '',
  );
}

String _taggedElementStructurePath(Element element) {
  final List<String> segments = <String>[];
  Node? current = element;
  while (current is Element && current.localName != 'body') {
    final Node? parent = current.parentNode;
    if (parent == null) {
      break;
    }
    segments.add('${current.localName}:${parent.children.indexOf(current)}');
    current = parent;
  }
  return segments.reversed.join('/');
}
