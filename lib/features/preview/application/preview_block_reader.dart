import 'package:flutter/foundation.dart';

import '../../translation/domain/models/inspected_chapter.dart';
import '../../translation/infrastructure/epub/chapter_source_restorer.dart';
import '../../translation/infrastructure/epub/xhtml_html_compatibility.dart';

typedef PreviewBlockText = ({String source, String translation});

/// Both the reader and the warning dialog render bounded, UTF-16-safe pages.
const previewPageSize = 4000;

String previewPageText(String text, int page) {
  int boundary(int index) {
    if (index >= text.length) return text.length;
    if (index > 0 && (text.codeUnitAt(index) & 0xfc00) == 0xdc00) {
      return index - 1;
    }
    return index;
  }

  return text.substring(
    boundary(page * previewPageSize),
    boundary((page + 1) * previewPageSize),
  );
}

class PreviewBlockReader {
  PreviewBlockReader(this.chapter, this._isCancelled);

  final InspectedChapter chapter;
  final bool Function() _isCancelled;
  Future<InspectedChapter?>? _restoredSource;

  Future<PreviewBlockText> read(int index) async {
    final block = chapter.blocks[index];
    final markup = block.translatedHtml ?? '';
    final results = await Future.wait([
      _sourceText(index, block.sourceText),
      _translationText(markup),
    ]);
    return (source: results[0], translation: results[1]);
  }

  Future<String> _translationText(String markup) async =>
      markup.length > 32 * 1024
      ? compute(_plainText, markup)
      : _plainText(markup);

  Future<String> _sourceText(int index, String source) async {
    if (source.isNotEmpty ||
        (chapter.originalHtml.isEmpty && chapter.sourceIdentity == null)) {
      return source;
    }
    final restored = await (_restoredSource ??= _restoreSource());
    if (restored == null || index < 0 || index >= restored.blocks.length) {
      return '';
    }
    return restored.blocks[index].sourceText;
  }

  Future<InspectedChapter?> _restoreSource() async {
    try {
      return await ChapterSourceRestorer.restoreChapter(
        chapter: chapter.copyWith(includeInTranslation: true),
        isCancelled: _isCancelled,
      );
    } catch (_) {
      _restoredSource = null;
      // The input archive may have been moved or changed after translation.
      // Keep the translated block available independently of its source.
      return null;
    }
  }
}

String _plainText(String markup) {
  if (markup.isEmpty) return '';
  return (XhtmlHtmlCompatibility.parseFragment(markup).text ?? '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
