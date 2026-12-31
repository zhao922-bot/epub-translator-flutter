import '../../domain/models/inspected_chapter.dart';
import '../quality/quality_residual_detector.dart';
import 'epub_repacker.dart';
import 'translation_consistency_checker.dart';

/// A local signal for services echoing prose, including in languages using
/// the same script. Keeps block references only, never the chapter texts.
class UnchangedProseCheck {
  final _unchanged = <String>{};
  final _flaggedChapters = <String>{};
  int _eligible = 0;

  static final _words = RegExp(r'\p{L}+', unicode: true);
  static final _spaces = RegExp(r'\s+');
  static final _protected = RegExp(
    r'<(?:code|kbd|pre|var|samp|math|svg|cite|blockquote|q)\b|notranslate|translate\s*=\s*["\x27]?no\b',
    caseSensitive: false,
  );

  static bool _mostlyUnchanged(int unchanged, int total) =>
      unchanged * 5 >= total * 4;

  Set<String> get suspiciousKeys =>
      _unchanged.length >= 4 && _mostlyUnchanged(_unchanged.length, _eligible)
      ? _unchanged
      : _flaggedChapters;

  void addChapter(
    String path,
    List<ExtractedBlock> blocks, {
    required String glossary,
    required Set<String> degraded,
  }) {
    var eligible = 0;
    final matches = <String>[];
    for (final block in blocks) {
      final result = block.translatedHtml;
      if (result == null ||
          block.isAuthorSignature ||
          !const {'p', 'div', 'li', 'node', 'dd'}.contains(block.tagName) ||
          block.sourceText.length < 16) {
        continue;
      }
      final key = EpubRepacker.degradedKeyForBlock(
        chapterPath: path,
        blockId: block.id,
      );
      if (degraded.contains(key) || _protected.hasMatch(block.sourceHtml)) {
        continue;
      }
      final text = block.sourceText.trim();
      final prose = QualityResidualDetector.stripLockedTerms(
        text,
        glossary,
      ).trim();
      if (prose.length < 16 ||
          _isQuotation(prose) ||
          QualityResidualDetector.looksLikeBibliographicCitation(prose)) {
        continue;
      }
      final words = _words
          .allMatches(prose)
          .take(12)
          .map((m) => m[0]!)
          .toList();
      if (words.length < 4) {
        if (!words.any((s) => s.length >= 16) ||
            !prose.contains(RegExp('[。！？.!?]'))) {
          continue;
        }
      } else if (QualityResidualDetector.looksLikeEnglishTitleOrName(words)) {
        continue;
      }
      ++eligible;
      // Most genuine translations do not contain the initial source word.
      // Avoid parsing their HTML a second time.
      if (result == block.sourceHtml ||
          (result.contains(words.first) &&
              TranslationConsistencyChecker.text(
                    result,
                  ).trim().replaceAll(_spaces, ' ') ==
                  text.replaceAll(_spaces, ' '))) {
        matches.add(key);
      }
    }
    _eligible += eligible;
    _unchanged.addAll(matches);
    if (matches.length >= 3 && _mostlyUnchanged(matches.length, eligible)) {
      _flaggedChapters.addAll(matches);
    }
  }

  static bool _isQuotation(String text) {
    const pairs = {
      '“': '”',
      '‘': '’',
      '"': '"',
      '«': '»',
      '「': '」',
      '『': '』',
      "'": "'",
    };
    final close = pairs[text[0]];
    return close != null && text.endsWith(close);
  }
}
