part of 'epub_isolate_worker.dart';

Map<String, String> _renderNavigationMetadata({
  required Map<String, List<int>> archiveFiles,
  required Map<String, String> labelsByPath,
  required String? languageTag,
  bool bilingual = false,
  Map<String, String> renderedHtmlByPath = const <String, String>{},
  String? translatedTitle,
  List<String>? sourceLanguageTags,
}) {
  // Unknown language only prevents language annotations, not already-paid
  // title/label translations. Preserve existing language metadata verbatim.
  final List<int>? containerBytes = archiveFiles['META-INF/container.xml'];
  if (containerBytes == null) {
    return const <String, String>{};
  }
  final xml.XmlDocument container = xml.XmlDocument.parse(
    decodeEpubText(
      bytes: containerBytes,
      filePath: 'META-INF/container.xml',
      strict: true,
    ),
  );
  final xml.XmlElement rootFile = container.descendants
      .whereType<xml.XmlElement>()
      .firstWhere(
        (xml.XmlElement element) => element.name.local == 'rootfile',
        orElse: () => xml.XmlElement(xml.XmlName('missing')),
      );
  final String opfPath = rootFile.getAttribute('full-path') ?? '';
  final List<int>? opfBytes = archiveFiles[opfPath];
  if (opfPath.isEmpty || opfBytes == null) {
    return const <String, String>{};
  }

  final xml.XmlDocument opf = xml.XmlDocument.parse(
    decodeEpubText(bytes: opfBytes, filePath: opfPath, strict: true),
  );
  final metadata = opf.rootElement.childElements
      .where(
        (element) =>
            element.name.local == 'metadata' &&
            (element.namespaceUri == 'http://www.idpf.org/2007/opf' ||
                element.namespaceUri == null),
      )
      .firstOrNull;
  final List<xml.XmlElement> languages =
      (metadata?.childElements ?? const <xml.XmlElement>[])
          .where(
            (element) =>
                element.name.local == 'language' &&
                element.namespaceUri == 'http://purl.org/dc/elements/1.1/',
          )
          .toList();
  if (languageTag != null) {
    if (bilingual && sourceLanguageTags != null) {
      // A monolingual baseline has overwritten the source declarations.
      // Restore their values before applying the usual bilingual policy.
      // Reuse nodes where possible to retain IDs and metadata attributes.
      for (var i = 0; i < sourceLanguageTags.length; i++) {
        if (i < languages.length) {
          languages[i].innerText = sourceLanguageTags[i];
        } else if (metadata != null) {
          final element = _dcLanguageElement(opf, sourceLanguageTags[i]);
          metadata.children.add(element);
          languages.add(element);
        }
      }
      for (var i = sourceLanguageTags.length; i < languages.length; i++) {
        languages[i].innerText = languageTag;
      }
    }
    if (bilingual && languages.isNotEmpty) {
      final seen = <String>{};
      for (final language in languages) {
        final value = language.innerText.trim().toLowerCase();
        if (value.isEmpty || !seen.add(value)) {
          language.parent?.children.remove(language);
        }
      }
      if (!seen.contains(languageTag.toLowerCase())) {
        metadata?.children.add(_dcLanguageElement(opf, languageTag));
      }
    } else if (languages.isEmpty) {
      // No dc:language present: append one instead of skipping, so the
      // finished book still carries the target language.
      if (metadata != null) {
        metadata.children.add(_dcLanguageElement(opf, languageTag));
      }
    } else {
      for (final xml.XmlElement language in languages) {
        language.innerText = languageTag;
      }
      // A bilingual baseline has an extra target declaration. Retain one
      // target entry when converting back, as a direct monolingual export
      // does. Preserve metadata refinements attached to removed IDs.
      final first = languages.first;
      for (final duplicate in languages.skip(1)) {
        final id = duplicate.getAttribute('id');
        if (id != null) {
          final retainedId = first.getAttribute('id') ?? id;
          first.setAttribute('id', retainedId);
          for (final element in opf.descendants.whereType<xml.XmlElement>()) {
            if (element.getAttribute('refines') == '#$id') {
              element.setAttribute('refines', '#$retainedId');
            }
          }
        }
        duplicate.parent?.children.remove(duplicate);
      }
    }
  }

  // Translated book title: update OPF dc:title so e-readers show the
  // target-language title in the library. Fail-safe: any problem leaves
  // the original title untouched.
  final String? newTitle = translatedTitle?.trim();
  if (newTitle != null && newTitle.isNotEmpty && metadata != null) {
    try {
      final xml.XmlElement? titleElement = metadata.childElements
          .where(
            (xml.XmlElement e) =>
                e.name.local == 'title' &&
                e.name.namespaceUri == 'http://purl.org/dc/elements/1.1/',
          )
          .firstOrNull;
      if (titleElement != null) {
        titleElement.innerText = newTitle;
        if (languageTag != null) {
          titleElement.setAttribute('xml:lang', languageTag);
        }
      }
    } catch (_) {
      // Keep the original title on any XML manipulation failure.
    }
  }

  final Map<String, String> replacements = <String, String>{
    opfPath: opf.toXmlString(),
  };
  if (opf.rootElement.getAttribute('version') == '2.0') {
    // XHTML 1.1 in EPUB 2 does not allow HTML5 data-* attributes. Keep the
    // generated bilingual marker as a class, after TOC synchronization, so
    // styles and later review exports still identify translated blocks.
    for (final entry in renderedHtmlByPath.entries) {
      if (!entry.value.contains('data-translation=')) continue;
      final document = xml.XmlDocument.parse(entry.value);
      var changed = false;
      for (final element in document.descendants.whereType<xml.XmlElement>()) {
        if (element.getAttribute('data-translation') != 'true') continue;
        element.removeAttribute('data-translation');
        final classes =
            (element.getAttribute('class') ?? '')
                .split(RegExp(r'\s+'))
                .where((c) => c.isNotEmpty)
                .toSet()
              ..add('epub-translator-translation');
        element.setAttribute('class', classes.join(' '));
        changed = true;
      }
      if (changed) replacements[entry.key] = document.toXmlString();
    }
  }
  for (final item in opf.descendants.whereType<xml.XmlElement>().where(
    (element) =>
        _isOpfManifestChild(element, 'item') &&
        (element.getAttribute('properties') ?? '')
            .split(RegExp(r'\s+'))
            .contains('nav'),
  )) {
    final href = item.getAttribute('href') ?? '';
    final uri = Uri.tryParse(href);
    if (href.isEmpty || uri == null || uri.hasScheme || uri.hasAuthority) {
      continue;
    }
    // Manifest hrefs may carry a "#fragment" (seen in the wild, though
    // unusual); archive keys never contain it. Strip it from the raw href
    // before lookup — mirroring EpubInspector.validateNavigationEncodings
    // — so the nav document is not silently skipped. (Stripping the raw
    // href, not the decoded key, keeps a literal %23 in filenames intact.)
    // A bare "#fragment" with no path cannot resolve to a content
    // document; skip it instead of matching the OPF itself.
    final String hrefPath = href.split('#').first;
    if (hrefPath.isEmpty) {
      continue;
    }
    final navPath = navigationTargetKey(opfPath, hrefPath);
    if (!archiveFiles.containsKey(navPath)) continue;
    // Use rendered content when navigation is also a translated chapter,
    // preserving translated prose outside its toc rather than restoring it.
    final markup =
        renderedHtmlByPath[navPath] ??
        decodeEpubText(
          bytes: archiveFiles[navPath]!,
          filePath: navPath,
          strict: true,
        );
    replacements[navPath] = _synchronizeNavigation(
      markup: markup,
      documentPath: navPath,
      labelsByPath: labelsByPath,
      languageTag: languageTag,
      preserveSourceLabels:
          bilingual && renderedHtmlByPath.containsKey(navPath),
    );
    xml.XmlDocument.parse(replacements[navPath]!);
  }
  final xml.XmlElement? spine = opf.descendants
      .whereType<xml.XmlElement>()
      .where((xml.XmlElement element) => element.name.local == 'spine')
      .firstOrNull;
  final String ncxId = spine?.getAttribute('toc') ?? '';
  final items = opf.descendants.whereType<xml.XmlElement>().where(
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
  final ncxItem = explicit ?? fallback;
  final String ncxHref = ncxItem?.getAttribute('href') ?? '';
  if (ncxHref.isEmpty) {
    return replacements;
  }
  final String ncxPath = path.posix.normalize(
    path.posix.join(
      path.posix.dirname(opfPath),
      // Manifest hrefs are URI-encoded while archive entry names are
      // decoded; decode defensively (falling back to the raw href) so an
      // encoded NCX file name still resolves, mirroring the `content src`
      // handling via _decodeNcxSrc below.
      _decodeNcxSrc(ncxHref),
    ),
  );
  final List<int>? ncxBytes = archiveFiles[ncxPath];
  if (ncxBytes == null) {
    return replacements;
  }

  final xml.XmlDocument ncx = xml.XmlDocument.parse(
    decodeEpubText(bytes: ncxBytes, filePath: ncxPath, strict: true),
  );
  if (languageTag != null) {
    ncx.rootElement.setAttribute('xml:lang', languageTag);
  }
  // Translated book title: keep NCX docTitle in sync with OPF dc:title.
  final String? ncxTitle = translatedTitle?.trim();
  if (ncxTitle != null && ncxTitle.isNotEmpty) {
    try {
      final xml.XmlElement? docTitleText = ncx.descendants
          .whereType<xml.XmlElement>()
          .where((xml.XmlElement e) => e.name.local == 'docTitle')
          .firstOrNull
          ?.descendants
          .whereType<xml.XmlElement>()
          .where((xml.XmlElement e) => e.name.local == 'text')
          .firstOrNull;
      if (docTitleText != null) {
        docTitleText.innerText = ncxTitle;
        if (languageTag != null) {
          // NCX text only permits id/class. Language belongs on docTitle/root.
          docTitleText.removeAttribute('xml:lang');
          (docTitleText.parent as xml.XmlElement).setAttribute(
            'xml:lang',
            languageTag,
          );
        }
      }
    } catch (_) {
      // Keep the original docTitle on any XML manipulation failure.
    }
  }
  for (final xml.XmlElement navPoint
      in ncx.descendants.whereType<xml.XmlElement>().where(
        (xml.XmlElement element) => element.name.local == 'navPoint',
      )) {
    final xml.XmlElement? content = navPoint.children
        .whereType<xml.XmlElement>()
        .where((xml.XmlElement element) => element.name.local == 'content')
        .firstOrNull;
    final String source = content?.getAttribute('src') ?? '';
    if (source.isEmpty) {
      continue;
    }
    final chapterPath = navigationTargetKey(ncxPath, source);
    final String? label = labelsByPath[chapterPath];
    if (label == null) {
      continue;
    }
    final navLabel = navPoint.children
        .whereType<xml.XmlElement>()
        .where((element) => element.name.local == 'navLabel')
        .firstOrNull;
    final xml.XmlElement? text = navLabel?.descendants
        .whereType<xml.XmlElement>()
        .where((xml.XmlElement element) => element.name.local == 'text')
        .firstOrNull;
    if (text != null) {
      text.innerText = label;
    }
  }
  replacements[ncxPath] = ncx.toXmlString();
  return replacements;
}

// The shared EPUB 3 helper requires a known tag. For unknown targets use
// its same TOC/link protections and nullable label primitive, without
// inventing a tag or removing source language attributes.
String _synchronizeNavigation({
  required String markup,
  required String documentPath,
  required Map<String, String> labelsByPath,
  required String? languageTag,
  required bool preserveSourceLabels,
}) {
  if (languageTag != null) {
    return synchronizeEpub3Navigation(
      markup: markup,
      documentPath: documentPath,
      labelsByPath: labelsByPath,
      languageTag: languageTag,
      preserveSourceLabels: preserveSourceLabels,
    );
  }
  final document = XhtmlHtmlCompatibility.parseDocument(markup);
  var changed = false;
  for (final nav in epubTags(document, const {'nav'})) {
    if (!isEpubTocElement(nav)) continue;
    for (final anchor in epubTags(nav, const {
      'a',
    }).where((a) => a.attributes.containsKey('href'))) {
      if (preserveSourceLabels && !isTranslatedNavigationAnchor(anchor)) {
        continue;
      }
      final href = anchor.attributes['href'] ?? '';
      final uri = Uri.tryParse(href);
      if (href.isEmpty || uri == null || uri.hasScheme || uri.hasAuthority) {
        continue;
      }
      final label = labelsByPath[navigationTargetKey(documentPath, href)];
      if (label == null || anchor.text.trim().isEmpty) continue;
      changed = replaceNavigationAnchorLabel(anchor, label) || changed;
    }
  }
  return changed ? serializeEpubNavigation(document, markup) : markup;
}

/// Declare the namespace on the new element itself: a declaration on a
/// sibling or descendant cannot bind this element's prefix.
xml.XmlElement _dcLanguageElement(xml.XmlDocument opf, String languageTag) {
  final xml.XmlElement element =
      xml.XmlElement(xml.XmlName.fromString('dc:language'), <xml.XmlAttribute>[
        xml.XmlAttribute(
          xml.XmlName.fromString('xmlns:dc'),
          'http://purl.org/dc/elements/1.1/',
        ),
      ]);
  element.innerText = languageTag;
  return element;
}

/// NCX `content src` values are URI-encoded while [labelsByPath] keys are
/// decoded archive paths; decode defensively so a malformed escape can't
/// break the whole navigation pass.
String _decodeNcxSrc(String raw) {
  try {
    return Uri.decodeFull(raw);
  } catch (_) {
    return raw;
  }
}
