part of 'quality_document_residual.dart';

bool _prepareAuthorSignatureForResidualCheck(
  Document sourceDocument,
  Document translatedDocument, {
  required String targetLanguage,
}) {
  final List<Element> sourceElements =
      sourceDocument.body?.children ?? const <Element>[];
  final List<Element> translatedElements =
      translatedDocument.body?.children ?? const <Element>[];
  if (sourceElements.length != 1 || translatedElements.length != 1) {
    return false;
  }
  final Element sourceElement = sourceElements.single;
  final Element translatedElement = translatedElements.single;
  final String sourceText = QualityScriptUtils.normalizeText(
    sourceElement.text,
  );
  final String translatedText = QualityScriptUtils.normalizeText(
    translatedElement.text,
  );
  if (sourceElement.localName != 'p' ||
      translatedElement.localName != 'p' ||
      !_hasSignatureSemantics(sourceElement) ||
      !_hasSignatureSemantics(translatedElement) ||
      sourceElement.children.isNotEmpty ||
      translatedElement.children.isNotEmpty ||
      _canonicalRetainedPersonName(sourceText) == null) {
    return false;
  }

  if (sourceText == translatedText) {
    sourceElement.text = '';
    translatedElement.text = '';
    return true;
  }

  // A translated or transliterated signature is already safe. Keep it in
  // the normal residual pipeline so any unrelated English text is still
  // checked. A different all-Latin name, however, is not an acceptable
  // retained signature and must be retried.
  if (!QualityScriptUtils.hasTargetScript(
        translatedText,
        targetLanguage: targetLanguage,
      ) ||
      RegExp(r'[A-Za-z]').hasMatch(translatedText)) {
    return false;
  }
  return true;
}

bool _hasSignatureSemantics(Element paragraph) {
  const Set<String> recognizedClasses = <String>{
    'author-signature',
    'sig',
    'signature',
  };
  return paragraph.classes
      .map((String token) => token.toLowerCase())
      .any(
        (token) =>
            recognizedClasses.contains(token) ||
            RegExp(r'(?:^|[-_])signature$').hasMatch(token),
      );
}

// Reader-generated text runs carry positions, not linguistic boundaries.
// Normalize diagnostic clones only; rendered markup/IDs remain untouched.
void _unwrapReaderTextSpans(Document document) {
  final spans = document.querySelectorAll('span.koboSpan');
  if (spans.isEmpty) return;
  for (final element in spans.reversed) {
    if (element.attributes.keys.any(
          (key) => !const {
            'id',
            'class',
            'lang',
            'xml:lang',
            'xmlns',
          }.contains(key.toString()),
        ) ||
        !element.classes.contains('koboSpan') ||
        element.classes.any((c) => c != 'koboSpan') ||
        element.namespaceUri != null &&
            element.namespaceUri != 'http://www.w3.org/1999/xhtml') {
      continue;
    }
    final parent = element.parentNode;
    if (parent == null) continue;
    final at = parent.nodes.indexOf(element);
    parent.nodes.insertAll(at, element.nodes.toList());
    element.remove();
  }
  // Adjacent text nodes left by unwrapping must not remain artificial
  // sentence boundaries in the per-node source/target comparison.
  void merge(Node node) {
    for (final child in node.nodes.toList()) {
      merge(child);
    }
    for (var i = node.nodes.length - 1; i > 0; i--) {
      final left = node.nodes[i - 1], right = node.nodes[i];
      if (left is Text && right is Text) {
        left.data += right.data;
        right.remove();
      }
    }
  }

  merge(document);
}

void _clearMatchingPlainAttributions(Document source, Document target) {
  final sources = source.querySelectorAll('p');
  final targets = target.querySelectorAll('p');
  if (sources.length != targets.length) return;
  for (var i = 0; i < sources.length; i++) {
    final a = sources[i], b = targets[i];
    final name = QualityScriptUtils.normalizeText(a.text);
    if (name != QualityScriptUtils.normalizeText(b.text) ||
        _canonicalRetainedPersonName(name) == null ||
        a.children.isNotEmpty ||
        b.children.isNotEmpty ||
        _elementStructurePath(a) != _elementStructurePath(b)) {
      continue;
    }
    bool attribution(Element p) {
      // Publishing-system signature classes are explicit attributions.
      // Keep the older ambiguous `sig` class behind the extractor's
      // contextual author-signature classification.
      if (p.classes.any(
        (c) => RegExp(r'^.+[-_]signature$', caseSensitive: false).hasMatch(c),
      )) {
        return true;
      }
      final parent = p.parent;
      if (parent?.localName != 'blockquote') return false;
      final paragraphs = parent!.children
          .where((e) => e.localName == 'p' && e.text.trim().isNotEmpty)
          .toList();
      return paragraphs.length >= 2 &&
          identical(paragraphs.last, p) &&
          (_hasEpigraphAttributionSemantics(p) ||
              p.classes.any(
                (c) => RegExp(
                  r'(?:^|[-_])epigraph[-_](?:source|author)$',
                  caseSensitive: false,
                ).hasMatch(c),
              ));
    }

    if (attribution(a) && attribution(b)) {
      a.text = '';
      b.text = '';
    }
  }
}

void _clearMatchingPublicationMetadata(Document source, Document target) {
  final sources = source.querySelectorAll('p');
  final targets = target.querySelectorAll('p');
  if (sources.length != targets.length) return;
  final classification = RegExp(
    r'\b(?:LCC\s+[A-Z]{1,3}\d[\w./-]*(?:\s+[A-Z]\d[\w./-]*)?(?:\s+\d{4})?|DDC\s+\d[\d/.\-]*(?:[—-]dc\d+(?:/[a-z]{2,3}/\d{8})?)?)\b',
  );
  for (var i = 0; i < sources.length; i++) {
    final a = sources[i], b = targets[i];
    if (_elementStructurePath(a) != _elementStructurePath(b)) continue;
    final raw = QualityScriptUtils.normalizeText(a.text),
        translated = QualityScriptUtils.normalizeText(b.text);
    if (raw == translated &&
        raw.length <= 160 &&
        RegExp(
          r'^[A-Za-z][A-Za-z0-9]*_(?:[A-Za-z0-9.]+_)+[A-Za-z0-9.]+$',
        ).hasMatch(raw) &&
        RegExp(r'\d').hasMatch(raw)) {
      a.text = '';
      b.text = '';
      continue;
    }
    final metadata = a.classes.any(
      (c) => RegExp(
        r'copyright|bibliograph|metadata',
        caseSensitive: false,
      ).hasMatch(c),
    );
    if (!metadata) continue;
    final title = RegExp(
      r'^Title:\s*(.{1,300})\s*/\s*([^/]+?)\.?$',
    ).firstMatch(raw);
    if (title != null &&
        _canonicalRetainedPersonName(title[2]!.trim()) != null) {
      final colon = translated.indexOf(RegExp(r'[:：]'));
      if (colon > 0 &&
          RegExp(r'[\u3400-\u9fff]').hasMatch(translated.substring(0, colon)) &&
          translated.substring(colon + 1).trim() ==
              raw.substring(raw.indexOf(':') + 1).trim()) {
        a.text = '';
        b.text = '';
        continue;
      }
    }
    if (raw.startsWith('Classification:')) {
      for (final match in classification.allMatches(raw)) {
        final code = match[0]!;
        if (!translated.contains(code)) continue;
        for (final p in [a, b]) {
          void clear(Node node) {
            if (node is Text) node.data = node.data.replaceAll(code, ' ');
            for (final child in node.nodes) {
              clear(child);
            }
          }

          clear(p);
        }
      }
    }
  }
}
