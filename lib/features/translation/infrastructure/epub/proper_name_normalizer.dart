import 'dart:convert';

import '../../domain/planning/glossary_index.dart';
import 'epub_html_extractor.dart';
import 'epub_dom.dart';
import 'xhtml_html_compatibility.dart';

typedef _NameOccurrence = ({int start, int end});

/// Text runs retain their original ancestor identities when a reverse gloss
/// changes order. A wrapper crossing both names can be reopened, but its ID
/// (or legacy named-anchor identity) must only be emitted once.
class _NameWrapper {
  _NameWrapper(this.name, this.opening, this.start, this.firstPiece);
  final String name, opening;
  final int start, firstPiece;
  String closing = '';

  static final _attributes = RegExp(
    r'''\s+([^\s=<>/]+)\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)''',
  );
  String get continuation => opening.replaceAllMapped(_attributes, (match) {
    return const {
          'id',
          'xml:id',
          'name',
        }.contains(match.group(1)!.toLowerCase())
        ? ''
        : match.group(0)!;
  });
}

class _NamePiece {
  _NamePiece(this.start, this.end, this.raw, this.parents, {this.text = true});
  final int start, end;
  final String raw;
  final List<_NameWrapper> parents;
  final bool text;
  _NamePiece withText(String value) =>
      _NamePiece(start, end, value, parents, text: text);
}

class _NameMarkup {
  _NameMarkup(this.pieces);
  final List<_NamePiece> pieces;

  static _NameMarkup? parse(String html) {
    final pieces = <_NamePiece>[];
    final parents = <_NameWrapper>[];
    var cursor = 0;
    for (final token in epubMarkupTokens.allMatches(html)) {
      if (cursor < token.start) {
        pieces.add(
          _NamePiece(
            cursor,
            token.start,
            html.substring(cursor, token.start),
            List.of(parents),
          ),
        );
      }
      final name = token.group(2)?.toLowerCase();
      final raw = token.group(0)!;
      if (name == null ||
          raw.endsWith('/>') ||
          const {
            'area',
            'base',
            'br',
            'col',
            'embed',
            'hr',
            'img',
            'input',
            'link',
            'meta',
            'param',
            'source',
            'track',
            'wbr',
          }.contains(name.split(':').last)) {
        pieces.add(
          _NamePiece(
            token.start,
            token.end,
            raw,
            List.of(parents),
            text: false,
          ),
        );
      } else if (token.group(1) == '/') {
        if (parents.isEmpty || parents.last.name != name) return null;
        final parent = parents.removeLast()..closing = raw;
        if (pieces.length == parent.firstPiece) {
          pieces.add(
            _NamePiece(
              parent.start,
              token.end,
              html.substring(parent.start, token.end),
              List.of(parents),
              text: false,
            ),
          );
        }
      } else {
        parents.add(_NameWrapper(name, raw, token.start, pieces.length));
      }
      cursor = token.end;
    }
    if (parents.isNotEmpty) return null;
    if (cursor < html.length) {
      pieces.add(_NamePiece(cursor, html.length, html.substring(cursor), []));
    }
    return _NameMarkup(pieces);
  }

  Iterable<_NamePiece> slice(int start, int end) sync* {
    if (start >= end) return;
    var low = 0, high = pieces.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (pieces[middle].end <= start) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    for (var i = low; i < pieces.length && pieces[i].start < end; i++) {
      final piece = pieces[i];
      final from = start > piece.start ? start : piece.start;
      final to = end < piece.end ? end : piece.end;
      yield _NamePiece(
        from,
        to,
        piece.raw.substring(from - piece.start, to - piece.start),
        piece.parents,
        text: piece.text,
      );
    }
  }

  static String render(Iterable<_NamePiece> pieces) {
    final out = StringBuffer();
    final active = <_NameWrapper>[];
    final emitted = <_NameWrapper>{};
    for (final piece in pieces) {
      var common = 0;
      while (common < active.length &&
          common < piece.parents.length &&
          identical(active[common], piece.parents[common])) {
        common++;
      }
      while (active.length > common) {
        out.write(active.removeLast().closing);
      }
      for (final parent in piece.parents.skip(common)) {
        out.write(emitted.add(parent) ? parent.opening : parent.continuation);
        active.add(parent);
      }
      out.write(piece.raw);
    }
    for (final parent in active.reversed) {
      out.write(parent.closing);
    }
    return out.toString();
  }
}

/// Visible text offsets for forward name glosses. Formatting markup is
/// transparent, while block and non-prose boundaries remain opaque. Keeping
/// offsets lets removal preserve the exact original tags and owned anchors.
class _NameGlossIndex {
  _NameGlossIndex(String html, String masked) {
    final out = StringBuffer();
    final decodedEntities = <String, String>{};
    void text(int start, int end) {
      for (var i = start; i < end; i++) {
        // XML entities are visible characters, not markup. Keep both raw
        // boundaries so encoded letters and parentheses can be spliced safely.
        final entity = masked[i] == '&'
            ? _entity.matchAsPrefix(masked, i)
            : null;
        if (entity != null && entity.end <= end) {
          final raw = entity.group(0)!;
          final decoded = decodedEntities.putIfAbsent(
            raw,
            () => XhtmlHtmlCompatibility.parseFragment(raw).text ?? raw,
          );
          if (decoded != raw) {
            out.write(decoded);
            for (var j = 0; j < decoded.length; j++) {
              offsets.add(i);
              ends.add(entity.end);
            }
            i = entity.end - 1;
            continue;
          }
        }
        out.write(masked[i]);
        offsets.add(i);
        ends.add(i + 1);
      }
    }

    var cursor = 0;
    for (final token in epubMarkupTokens.allMatches(html)) {
      text(cursor, token.start);
      final tag = token.group(2)?.toLowerCase().split(':').last;
      if (!_inlineTags.contains(tag)) {
        out.write('\uE002');
        offsets.add(token.start);
        ends.add(token.end);
      }
      cursor = token.end;
    }
    text(cursor, html.length);
    visible = out.toString();
  }

  static const _inlineTags = {
    'a',
    'abbr',
    'b',
    'bdi',
    'bdo',
    'big',
    'cite',
    'del',
    'dfn',
    'em',
    'font',
    'i',
    'ins',
    'mark',
    'q',
    's',
    'small',
    'span',
    'strike',
    'strong',
    'sub',
    'sup',
    'time',
    'tt',
    'u',
    'var',
  };
  final offsets = <int>[];
  final ends = <int>[];
  late final String visible;
  static final _space = RegExp(r'\s');
  static final _entity = RegExp(
    r'&(?:#[xX][0-9a-fA-F]{1,8}|#[0-9]{1,10}|[A-Za-z][A-Za-z0-9]{1,31});',
  );

  int _position(int originalOffset) {
    var low = 0, high = offsets.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (offsets[middle] < originalOffset) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  bool isNameRange(_NameOccurrence match) {
    // Entity spellings and markup must not create artificial word boundaries.
    final first = _position(match.start), last = _position(match.end) - 1;
    return first < offsets.length &&
        last >= first &&
        offsets[first] == match.start &&
        ends[last] == match.end &&
        ProperNameNormalizer._hasNameWordBoundary(visible, (
          start: first,
          end: last + 1,
        ));
  }

  ({
    int start,
    int end,
    int contentStart,
    int contentEnd,
    int prefixEnd,
    bool halfWidth,
  })?
  range(_NameOccurrence match) {
    var start = _position(match.start), end = _position(match.end);
    while (start > 0 && _space.hasMatch(visible[start - 1])) {
      start--;
    }
    while (end < visible.length && _space.hasMatch(visible[end])) {
      end++;
    }
    if (start == 0 || end == visible.length) return null;
    final opening = visible[start - 1], closing = visible[end];
    if (!((opening == '（' && closing == '）') ||
        (opening == '(' && closing == ')'))) {
      return null;
    }
    return (
      start: offsets[start - 1],
      end: ends[end],
      contentStart: ends[start - 1],
      contentEnd: offsets[end],
      prefixEnd: start - 1,
      halfWidth: opening == '(',
    );
  }

  bool hasTargetBefore(int end, String target) {
    // Bound by visible characters, so a long inline attribute cannot cut
    // the Chinese name in half. The headroom allows whitespace in the name.
    final window = target.length * 12 + 64;
    final start = end > window ? end - window : 0;
    final text = visible.substring(start, end);
    return ProperNameNormalizer._glossComparisonKey(
      text,
    ).endsWith(ProperNameNormalizer._glossComparisonKey(target));
  }
}

/// Deterministic post-processing layer that converts every configuration-
/// locked proper name to the canonical display form across the whole book.
///
/// The translation model is not reliable about "first occurrence annotated
/// with 中文（English）, later occurrences in Chinese only". This normalizer
/// reads the same locked glossary the prompts use and canonicalizes each
/// name:
///
/// * The first occurrence in the book is rendered as `中文（English）`.
/// * Later occurrences use `中文` alone.
/// * Bare English, `English（中文）` reverse glosses and half-width
///   parentheses are all converged to the same canonical shape.
///
/// Endnotes / bibliography / index / acknowledgments / epigraph attributions
/// are left untouched: those are conventionally retained in the original
/// language. The normalizer only walks text runs that the model actually
/// translated into the target script, and it mirrors the punctuation style
/// already used by the surrounding block.
class ProperNameNormalizer {
  const ProperNameNormalizer();
  static ({String text, ProperNameGlossary rules})? _lastGlossary;

  /// Only the immutable rules are shared. First-occurrence history stays
  /// with the book, never with the glossary or the isolate.
  static ProperNameGlossary compileGlossary(String text) {
    final last = _lastGlossary;
    if (last != null && last.text == text) return last.rules;
    final rules = ProperNameGlossary._(parseGlossary(text));
    _lastGlossary = (text: text, rules: rules);
    return rules;
  }

  static String _text(String value) => const HtmlEscape().convert(value);

  /// Mutable per-book state shared across chapter renders so "first
  /// occurrence in the book" is truly book-wide and not scoped to a single
  /// HTML fragment.
  static ProperNameBookState bookState() => ProperNameBookState();

  /// Parses the user-locked glossary expressed as `source => target` lines.
  ///
  /// Blank lines and lines without a mapping separator are ignored, so the
  /// same free-text box used by the translation prompt can be reused here.
  static List<ProperNameMap> parseGlossary(String lockedGlossary) {
    final List<ProperNameMap> entries = <ProperNameMap>[];
    if (lockedGlossary.trim().isEmpty) {
      return entries;
    }
    for (final String rawLine in lockedGlossary.split('\n')) {
      final String line = rawLine.trim();
      if (line.isEmpty) {
        continue;
      }
      final int separator = line.indexOf('=>');
      if (separator <= 0) {
        continue;
      }
      final String source = line.substring(0, separator).trim();
      final String target = line.substring(separator + 2).trim();
      if (source.isEmpty || target.isEmpty || source == target) {
        continue;
      }
      // Only map source-language (Latin-script) names; a Chinese input
      // provides nothing to normalize.
      if (!_isLatinScript(source)) {
        continue;
      }
      entries.add(ProperNameMap(source: source, target: target));
    }
    return entries;
  }

  /// Canonicalizes [html] with [mappings] where the source text is considered
  /// "translated content" (it contains target-script characters).
  static String normalizeHtml(
    String html,
    List<ProperNameMap> mappings, {
    required String targetLanguage,
    ProperNameBookState? state,
  }) => _normalize(html, mappings, targetLanguage, state, null);

  static String _normalize(
    String html,
    List<ProperNameMap> mappings,
    String targetLanguage,
    ProperNameBookState? state,
    GlossaryIndex? index,
  ) {
    if (mappings.isEmpty || !_isCjkTarget(targetLanguage)) {
      return html;
    }
    final prose = _maskNonProse(html);
    // Numeric entities can encode all target-script text in a valid XHTML
    // fragment. Decode visible prose only; attributes/non-prose stay opaque.
    if (!_containsCjk(prose) &&
        (!prose.contains('&') ||
            !_containsCjk(
              _NameGlossIndex(html, _maskHtmlMarkup(html)).visible,
            ))) {
      return html;
    }

    // Leave bibliography / endnote / index entries alone: the lock rule
    // (Chinese（English） first, Chinese after) only applies to translated
    // prose. Entries are conventionally rendered with the source-language
    // author name intact.
    if (_isBibliographicOrIndexEntry(prose)) {
      return html;
    }

    final String prefixed = _prefixAndSuffixLatinIdentifiers(html, mappings);
    String working = prefixed;
    Iterable<int> eligible() {
      if (index == null) return Iterable.generate(mappings.length);
      // Bare names can cross empty anchors, while bracketed glosses can
      // also span visible inline content or use numeric character references.
      final masked = _maskHtmlMarkup(working);
      final visible = _NameGlossIndex(working, masked).visible;
      return index.candidates(
        '$masked\n$visible'.replaceAll('\uE003', '').toLowerCase(),
      );
    }

    var candidates = eligible().iterator;
    var next = 0;
    while (candidates.moveNext()) {
      final i = candidates.current;
      if (i < next) continue;
      final mapping = mappings[i];
      final before = working;
      working = _canonicalizeForwardHalfWidthGloss(working, mapping);
      working = _canonicalizeReverseGlosses(working, mapping);
      working = _normalizeNameInHtml(
        working,
        mapping,
        bracket: _preferredBracket(working),
        targetLanguage: targetLanguage,
        state: state,
      );
      // A target may introduce another source name. Recheck the changed
      // text, without revisiting rules that have already taken their turn.
      if (index != null && before != working && i + 1 < mappings.length) {
        next = i + 1;
        candidates = eligible().iterator;
      }
    }
    // Remove the placeholder sentinels left around latin identifiers so they
    // stay untouched (URLs, footnotes anchors, work-title glosses, ...).
    return _stripIdentifierSentinels(working);
  }

  /// Applies [pattern] to the markup-masked copy of [html] and splices the
  /// [buildReplacement] results back into the original HTML at the same
  /// offsets (the mask is length-preserving, so match offsets stay valid).
  ///
  /// Capture-group slices are taken from the ORIGINAL [html], so text-flow
  /// markup between the matched parts is preserved exactly as before.
  /// Matches are impossible inside tag names or attribute values: those
  /// regions are fully masked, and neither gloss pattern can anchor there
  /// (the forward gloss needs a CJK character, the reverse gloss a Latin
  /// name start, and masked regions contain neither).
  static String _rewriteOnMaskedText(
    String html,
    RegExp pattern,
    String Function(String html, String masked, Match maskedMatch)
    buildReplacement, {
    bool retryRejectedSuffix = false,
  }) {
    final String masked = _maskHtmlMarkup(html);
    if (!pattern.hasMatch(masked)) {
      return html;
    }
    final identifierSpans = _identifierSentinelSpans(masked);
    final StringBuffer output = StringBuffer();
    int cursor = 0;
    bool changed = false;
    var searchFrom = 0;
    while (searchFrom < masked.length) {
      final match = pattern.allMatches(masked, searchFrom).firstOrNull;
      if (match == null) break;
      if (_inSpans(identifierSpans, match.start, match.end)) {
        searchFrom = match.end;
        continue;
      }
      final replacement = buildReplacement(html, masked, match);
      if (retryRejectedSuffix &&
          replacement == html.substring(match.start, match.end)) {
        // The bounded heading may include preceding CJK prose. Try its
        // next suffix rather than counting the Latin name a second time.
        searchFrom = match.start + 1;
        continue;
      }
      output
        ..write(html.substring(cursor, match.start))
        ..write(replacement);
      cursor = match.end;
      searchFrom = match.end;
      changed = true;
    }
    if (!changed) {
      return html;
    }
    output.write(html.substring(cursor));
    return output.toString();
  }

  /// Maps a [maskedText] slice -- taken from the masked copy at [maskedStart]
  /// -- back to the original HTML. The mask is length-preserving, so every
  /// maximal mask run maps 1:1 onto the original substring at the same
  /// offsets; everything else is copied through unchanged.
  static String _unmaskSlice(String html, String maskedText, int maskedStart) {
    final StringBuffer out = StringBuffer();
    int cursor = 0;
    final RegExp runs = RegExp(r'[\uE002\uE003]+');
    for (final Match run in runs.allMatches(maskedText)) {
      out.write(maskedText.substring(cursor, run.start));
      out.write(html.substring(maskedStart + run.start, maskedStart + run.end));
      cursor = run.end;
    }
    out.write(maskedText.substring(cursor));
    return out.toString();
  }

  /// Normalizes a gloss candidate for comparison against a locked target:
  /// whitespace is insignificant, and `·・•` are orthographic variants of
  /// the same separator.
  static String _glossComparisonKey(String value) =>
      value.replaceAll(RegExp(r'\s+'), '').replaceAll(RegExp(r'[·・•]'), '');

  /// Folds a half-width forward gloss `中文 (English)` to the canonical
  /// `中文（English）` shape BEFORE the bare-name state machine runs, so a
  /// model that emitted `亚当·斯密 (Adam Smith)` converges to the same
  /// full-width shape as everything else instead of being double-glossed.
  ///
  /// Only folds when the text before the paren IS this name's locked
  /// translation (after normalization): an unrelated preceding phrase
  /// (`他在北京 (Adam Smith)`) or a truncated transliteration is left
  /// alone instead of being mislabeled as the name's gloss.
  ///
  /// Runs on the markup-masked text: attribute values such as
  /// `alt="亚当 (Adam Smith) pic"` are metadata and are never canonicalized.
  static String _canonicalizeForwardHalfWidthGloss(
    String html,
    ProperNameMap mapping,
  ) {
    final String source = RegExp.escape(mapping.source);
    final RegExp pattern = RegExp(
      // No trailing `\s*`: the whitespace after `)` belongs to the prose and
      // must survive the fold (`亚当·斯密 (Adam Smith) is` keeps its space).
      r'([\u3400-\u9FFF][^()（）]{0,24}?)\s*\(\s*' + source + r'\s*\)',
    );
    return _rewriteOnMaskedText(html, pattern, (
      String original,
      String masked,
      Match match,
    ) {
      // Group 1 opens the match, so its masked offsets map 1:1 back onto
      // the original HTML.
      final String head = _unmaskSlice(
        original,
        match.group(1)!,
        match.start,
      ).trim();
      // Replacing a formatted head would drop its tags (possibly only one
      // side of a wrapper). The offset-based pass below preserves all markup.
      if (epubMarkupTokens.hasMatch(head)) {
        return original.substring(match.start, match.end);
      }
      // Strict: only the locked translation (after normalization) folds.
      // Anything else — an unrelated phrase, a truncation — is left alone.
      if (_glossComparisonKey(
            XhtmlHtmlCompatibility.parseFragment(head).text ?? '',
          ) !=
          _glossComparisonKey(mapping.target)) {
        return original.substring(match.start, match.end);
      }
      return '${_text(mapping.target)}（${_text(mapping.source)}）';
    }, retryRejectedSuffix: true);
  }

  static bool _isBibliographicOrIndexEntry(String html) {
    return RegExp(
      r'''class=["'][^"']*(?:endnote|bibliograph|reference|index)[^"']*["']'''
      r'''|epub:type=["'][^"']*index[^"']*["']''',
      caseSensitive: false,
    ).hasMatch(html);
  }

  static String _normalizeNameInHtml(
    String html,
    ProperNameMap mapping, {
    required String bracket,
    required String targetLanguage,
    ProperNameBookState? state,
  }) {
    final RegExp english = _tolerantNamePattern(mapping.source);
    // Match against a markup-masked copy: tag names and attribute values are
    // invisible to the pattern, so a locked `Li` can never rewrite `<li>`
    // into `<李（li）>` or corrupt `id="li-note"`. The mask is
    // length-preserving, so match offsets stay valid for splicing the
    // original HTML back together.
    final String masked = _maskHtmlMarkup(html);
    // Identifier spans (URLs, emails, footnote anchors, …) wrapped in
    // `\uE000…\uE001` are off-limits: the sentinel characters read as word
    // boundaries, so the boundary check alone cannot protect them — without
    // this skip a locked `Li` would rewrite `https://example.com/li`.
    final List<(int, int)> identifierSpans = _identifierSentinelSpans(masked);
    final glosses = _NameGlossIndex(html, masked);
    final occurrences = <int, _NameOccurrence>{
      for (final match in english.allMatches(masked))
        if (glosses.isNameRange((start: match.start, end: match.end)))
          match.start: (start: match.start, end: match.end),
    };
    // A forward gloss may split even one word across nonempty formatting
    // elements. Match its visible text, then map back to the original markup.
    // Only bracketed glosses use this path; bare-name rewrites still require
    // the existing mask so they cannot flatten arbitrary formatted prose.
    for (final match in english.allMatches(glosses.visible)) {
      if (!_hasNameWordBoundary(glosses.visible, (
        start: match.start,
        end: match.end,
      ))) {
        continue;
      }
      final occurrence = (
        start: glosses.offsets[match.start],
        end: glosses.ends[match.end - 1],
      );
      final range = glosses.range(occurrence);
      if (range != null &&
          (!range.halfWidth ||
              glosses.hasTargetBefore(range.prefixEnd, mapping.target))) {
        occurrences[occurrence.start] = occurrence;
      }
    }
    final ordered = occurrences.values.toList()
      ..sort((a, b) => a.start.compareTo(b.start));

    final StringBuffer output = StringBuffer();
    int cursor = 0;
    for (final match in ordered) {
      if (_inSpans(identifierSpans, match.start, match.end)) {
        continue;
      }
      // "alliance" must not match a locked `Li`; "blacksmith" must not
      // match a locked `Smith`.
      if (!_hasNameWordBoundary(masked, match)) {
        continue;
      }
      final String raw = masked.substring(match.start, match.end);
      // Transparent empty inline nodes can own IDs, names or page markers.
      // Keep them immediately before the canonical name: links still land
      // at the name, and its Chinese/English display text stays contiguous.
      final markers = RegExp(r'[\uE003]+')
          .allMatches(raw)
          .map(
            (run) =>
                html.substring(match.start + run.start, match.start + run.end),
          )
          .join();
      // Recognize forward glosses through inline formatting without flattening
      // their markup. A half-width pair is a gloss only after the locked target.
      final range = glosses.range(match);
      final hasTarget =
          range != null &&
          glosses.hasTargetBefore(range.prefixEnd, mapping.target);
      if (range != null && (!range.halfWidth || hasTarget)) {
        if (state?.countedNames.contains(mapping.source) == true && hasTarget) {
          output.write(html.substring(cursor, range.start));
          for (final token in epubMarkupTokens.allMatches(html, range.start)) {
            if (token.start >= range.end) break;
            output.write(token.group(0));
          }
          cursor = range.end;
        } else if (range.halfWidth) {
          output
            ..write(html.substring(cursor, range.start))
            ..write('（')
            ..write(html.substring(range.contentStart, range.contentEnd))
            ..write('）');
          cursor = range.end;
        }
        state?.countedNames.add(mapping.source);
        continue;
      }
      // A bare name immediately followed by a full-width parenthetical
      // containing CJK already carries a model-provided gloss or appositive
      // (`Adam Smith（亚当）`, `Adam Smith（英国经济学家）`): the strict
      // reverse-gloss rule deliberately left it alone, so the bare-name
      // machine must not stack a second gloss on top of it.
      if (_isFollowedByGlossParen(masked, match)) {
        if (state?.countedNames.contains(mapping.source) == false) {
          state?.countedNames.add(mapping.source);
        }
        continue;
      }
      if (state?.countedNames.contains(mapping.source) == true) {
        output
          ..write(html.substring(cursor, match.start))
          ..write('$markers${_text(mapping.target)}');
        cursor = match.end;
        continue;
      }
      output
        ..write(html.substring(cursor, match.start))
        ..write(
          '$markers${_text(mapping.target)}（${_text(_cleanLooseHtmlTokens(raw, mapping.source))}）',
        );
      state?.countedNames.add(mapping.source);
      cursor = match.end;
    }
    if (cursor == 0) {
      return html;
    }
    output.write(html.substring(cursor));
    return output.toString();
  }

  /// Spans wrapped in `\uE000…\uE001` identifier sentinels inside [masked].
  /// Nesting (an email match inside an already-wrapped URL) collapses to
  /// the outermost span.
  static List<(int, int)> _identifierSentinelSpans(String masked) {
    final List<(int, int)> spans = <(int, int)>[];
    int depth = 0;
    int spanStart = 0;
    for (int i = 0; i < masked.length; i++) {
      final String char = masked[i];
      if (char == '\uE000') {
        if (depth == 0) {
          spanStart = i;
        }
        depth++;
      } else if (char == '\uE001' && depth > 0) {
        depth--;
        if (depth == 0) {
          spans.add((spanStart, i + 1));
        }
      }
    }
    return spans;
  }

  static bool _inSpans(List<(int, int)> spans, int start, int end) {
    for (final (int, int) span in spans) {
      if (start < span.$2 && end > span.$1) {
        return true;
      }
    }
    return false;
  }

  /// Masks every HTML tag with a same-length run of mask characters so the
  /// bare-name matcher can only ever see text content: tag names and
  /// attribute values become invisible to it.
  ///
  /// Empty tag pairs (`<span …></span>`, e.g. a pagebreak anchor) are masked
  /// with a distinct character (`\uE003`): the tolerant name matcher
  /// deliberately matches a name split by an empty inline tag, and the
  /// word-boundary check looks through the `\uE003` run — so
  /// `Adam<span></span>Smith` still matches while `Li<span></span>mited`
  /// no longer gains a fake word boundary.
  ///
  /// A `<` only starts markup when followed by a tag-name character, `!`
  /// (comment/doctype), `?` (processing instruction) or `/` (close tag):
  /// unescaped prose such as `Tom < Jerry > Spike` stays visible as text
  /// instead of being swallowed as a tag.
  ///
  /// The mask is length-preserving, so match offsets stay valid for
  /// splicing the original HTML back together.
  static String _maskHtmlMarkup(String html) {
    html = _maskNonProse(html);
    final StringBuffer out = StringBuffer();
    int cursor = 0;
    final tokens = epubMarkupTokens.allMatches(html).toList();
    for (var index = 0; index < tokens.length; index++) {
      final match = tokens[index];
      out.write(html.substring(cursor, match.start));
      // An empty tag pair (open tag immediately followed by its close tag)
      // is transparent to the tolerant matcher; everything else is opaque.
      var end = match.end;
      final next = index + 1 < tokens.length ? tokens[index + 1] : null;
      final isEmptyPair =
          match.group(2) != null &&
          _NameGlossIndex._inlineTags.contains(
            match.group(2)!.toLowerCase().split(':').last,
          ) &&
          match.group(1) != '/' &&
          !match.group(0)!.endsWith('/>') &&
          next != null &&
          next.group(1) == '/' &&
          next.group(2) == match.group(2) &&
          html.substring(end, next.start).trim().isEmpty;
      if (isEmptyPair) {
        // Keep visible whitespace between the tags. Hiding it would join
        // distinct words, or remove a real boundary next to a bare name.
        out
          ..write('\uE003' * (match.end - match.start))
          ..write(html.substring(match.end, next.start))
          ..write('\uE003' * (next.end - next.start));
        end = next.end;
        index++;
      } else {
        out.write('\uE002' * (end - match.start));
      }
      cursor = end;
    }
    out.write(html.substring(cursor));
    return out.toString();
  }

  /// Keep source-owned subtrees opaque to every glossary rewrite, without
  /// serializing the DOM or changing offsets in the original HTML.
  static String _maskNonProse(String html) {
    final tokens = epubMarkupTokens;
    final out = StringBuffer();
    var cursor = 0;
    String? root;
    var depth = 0;
    var start = 0;
    for (final token in tokens.allMatches(html)) {
      final tag = token.group(2)?.toLowerCase();
      if (tag == null) continue;
      final closing = token.group(1) == '/';
      final selfClosing = token.group(0)!.endsWith('/>');
      if (root == null) {
        if (closing ||
            !EpubHtmlExtractor.nonTextAncestors.contains(tag.split(':').last)) {
          continue;
        }
        out.write(html.substring(cursor, token.start));
        start = token.start;
        root = tag;
        depth = 1;
      } else if (tag == root) {
        if (closing) {
          depth--;
        } else if (!selfClosing &&
            root.split(':').last != 'script' &&
            root.split(':').last != 'style') {
          depth++;
        }
      }
      if (depth == 0 ||
          (start == token.start &&
              (selfClosing ||
                  const {
                    'img',
                    'link',
                    'meta',
                  }.contains(tag.split(':').last)))) {
        out.write('\uE002' * (token.end - start));
        cursor = token.end;
        root = null;
      }
    }
    if (root != null) {
      out.write('\uE002' * (html.length - start));
    } else {
      out.write(html.substring(cursor));
    }
    return out.toString();
  }

  /// Word-boundary check tuned for mixed CJK/Latin prose: a bare name must
  /// not be glued to Latin letters, combining marks, digits or `_`, so a
  /// locked `Li` never fires inside "alliance" and a locked `Smith` never
  /// fires inside "blacksmith". CJK characters, punctuation, whitespace,
  /// the opaque mask (`\uE002`) and the identifier sentinels all count as
  /// boundaries; the empty-tag mask (`\uE003`) is transparent and looked
  /// through, so `Li<span></span>mited` is seen as the glued word it is.
  static bool _hasNameWordBoundary(String masked, _NameOccurrence match) {
    int start = match.start;
    while (start > 0 && masked[start - 1] == '\uE003') {
      start--;
    }
    int end = match.end;
    while (end < masked.length && masked[end] == '\uE003') {
      end++;
    }
    if (start > 0 &&
        _nameWordCharacter.hasMatch(_scalarBefore(masked, start))) {
      return false;
    }
    if (end < masked.length &&
        _nameWordCharacter.hasMatch(_scalarAt(masked, end))) {
      return false;
    }
    return true;
  }

  static final _nameWordCharacter = RegExp(
    r'[\p{Script=Latin}\p{M}\p{Nd}_]',
    unicode: true,
  );
  static String _scalarBefore(String text, int end) {
    final unit = text.codeUnitAt(end - 1);
    final pair =
        end > 1 &&
        unit >= 0xDC00 &&
        unit <= 0xDFFF &&
        text.codeUnitAt(end - 2) >= 0xD800 &&
        text.codeUnitAt(end - 2) <= 0xDBFF;
    return text.substring(end - (pair ? 2 : 1), end);
  }

  static String _scalarAt(String text, int start) {
    final unit = text.codeUnitAt(start);
    final pair =
        start + 1 < text.length &&
        unit >= 0xD800 &&
        unit <= 0xDBFF &&
        text.codeUnitAt(start + 1) >= 0xDC00 &&
        text.codeUnitAt(start + 1) <= 0xDFFF;
    return text.substring(start, start + (pair ? 2 : 1));
  }

  /// Builds a matching regex for a possibly multi-token proper name. Tokens
  /// may be separated by whitespace and by an empty inline tag pair (for
  /// example an EPUB `pagebreak` anchor embedded in the middle of a model
  /// returned translation), so `Pierre Van Den <span…></span>Berghe` still
  /// matches the locked `Van Den Berghe`.
  static RegExp _tolerantNamePattern(String source) {
    // The empty-tag mask character (\uE003) is transparent inside words too:
    // anchors emitted at fixed character intervals (`Ad\uE003…am`) must not
    // break the match; the gloss text is re-spaced by _cleanLooseHtmlTokens.
    String wordPattern(String word) =>
        word.split('').map(RegExp.escape).join(r'(?:\uE003+)?');
    if (!RegExp(r'\s').hasMatch(source)) {
      return RegExp(wordPattern(source), caseSensitive: false);
    }
    // The empty-tag mask character (\uE003) is transparent to the matcher,
    // just like whitespace: a pagebreak anchor between name tokens must not
    // break the match. The gap must be non-empty: an all-optional gap would
    // match the empty string and let `#AdamSmith` match a locked
    // `Adam Smith`, splitting the token.
    final String gap = r'[\s\u00A0\uE003]+';
    final String pattern = source
        .split(RegExp(r'\s+'))
        .map(wordPattern)
        .join(gap);
    return RegExp(pattern, caseSensitive: false);
  }

  /// Strips any empty inline tag pairs / bare tags that the tolerant matcher
  /// may have travelled through so the parenthetical keeps a clean Latin
  /// name (a pagebreak anchor is meaningless inside a gloss).
  ///
  /// [raw] is matched against the markup-masked HTML, so empty tags show up
  /// as `\\uE003` runs. They are transparent separators: an empty tag between
  /// words (`Adam\\uE003…Smith`) must keep a space, while one inside a word
  /// (`Ad\\uE003…am Smith`, from anchors emitted at fixed character
  /// intervals) must not gain one. The word boundaries are therefore
  /// re-aligned to [source]: when the de-spaced cleaned text equals the
  /// de-spaced source, spaces are re-inserted at the source's word
  /// boundaries (keeping the text's own letter casing).
  static String _cleanLooseHtmlTokens(String value, String source) {
    final String cleaned = value
        .replaceAll(RegExp(r'<[^>]+>\s*</[^>]+>'), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('\uE003', ' ')
        .replaceAll(RegExp(r'[\uE002]+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final List<String> sourceWords = source.split(RegExp(r'\s+'));
    final String cleanedCompact = cleaned.replaceAll(' ', '');
    if (sourceWords.isNotEmpty &&
        cleanedCompact.toLowerCase() == sourceWords.join().toLowerCase()) {
      final StringBuffer out = StringBuffer();
      int pos = 0;
      for (int i = 0; i < sourceWords.length; i++) {
        if (i > 0) out.write(' ');
        final int len = sourceWords[i].length;
        out.write(cleanedCompact.substring(pos, pos + len));
        pos += len;
      }
      return out.toString();
    }
    return cleaned;
  }

  /// Whether [match] is immediately followed by a parenthetical containing
  /// CJK — the shape of a model-provided `English（中文）` gloss or appositive
  /// that the strict reverse-gloss rule left untouched.
  ///
  /// The gap sees through whitespace and empty inline-tag pairs (`\uE003`,
  /// transparent to the name matcher per m18); opaque markup (`\uE002`) still
  /// blocks, so a parenthetical in the next block is never claimed. One
  /// nesting level is allowed (`（亚当（字幼常））`), and half-width parens
  /// count too — but only with CJK inside, so `(the economist)` is not
  /// mistaken for a gloss.
  static bool _isFollowedByGlossParen(String html, _NameOccurrence match) {
    // NB: `^` anchors to the start of the *string*, not to `match.end`, so
    // slice first like the sibling helpers do.
    final Match? paren = RegExp(
      r'^[\s\uE003]*[（(][^()（）]*(?:[（(][^()（）]*[)）][^()（）]*)*[)）]',
    ).matchAsPrefix(html.substring(match.end));
    return paren != null && _containsCjk(paren.group(0)!);
  }

  /// Rewrites `English（中文）` → `中文（English）` across the block before the
  /// bare-name state machine runs, so the trailing parenthetical never
  /// survives and the same name cannot be re-matched twice.
  ///
  /// Only rewrites when the parenthetical IS this name's locked translation
  /// (after normalization): an appositive or truncated transliteration
  /// is left alone instead of being disguised as a gloss (which
  /// would also pollute the book-wide first-occurrence state). An exact
  /// variant (`亚当斯密` for locked `亚当·斯密`) is unified to the locked target.
  ///
  /// Matches visible text, then splices by original offsets. Source/target
  /// formatting and entities are preserved without rewriting attributes.
  static String _canonicalizeReverseGlosses(
    String html,
    ProperNameMap mapping,
  ) {
    final masked = _maskHtmlMarkup(html);
    final index = _NameGlossIndex(html, masked);
    final identifiers = _identifierSentinelSpans(masked);
    final source = _tolerantNamePattern(mapping.source).pattern;
    final String pattern =
        r'('
        '$source'
        r')\s*[（(]\s*'
        r'([^()（）]{0,40}?[\u3400-\u9FFF][^()（）]{0,24}?)\s*[)）]';
    final RegExp reverse = RegExp(pattern, caseSensitive: false);
    _NameMarkup? markup;
    final output = <_NamePiece>[];
    var cursor = 0;
    for (final match in reverse.allMatches(index.visible)) {
      final sourceEnd = match.start + match.group(1)!.length;
      final start = index.offsets[match.start];
      final end = index.ends[match.end - 1];
      if (!_hasNameWordBoundary(index.visible, (
            start: match.start,
            end: sourceEnd,
          )) ||
          _inSpans(identifiers, start, end) ||
          _glossComparisonKey(match.group(2)!) !=
              _glossComparisonKey(mapping.target)) {
        continue;
      }
      final separator = RegExp(
        r'\s*[（(]\s*',
      ).matchAsPrefix(index.visible, sourceEnd)!;
      final targetStart = index.offsets[separator.end];
      final targetEnd = index.ends[separator.end + match.group(2)!.length - 1];
      markup ??= _NameMarkup.parse(html);
      // A malformed fragment cannot safely have its wrappers reordered.
      if (markup == null) return html;
      final sourceRawEnd = index.ends[sourceEnd - 1];
      var opening = sourceEnd;
      while (index.visible[opening] != '(' && index.visible[opening] != '（') {
        opening++;
      }
      final closing = match.end - 1;
      Iterable<_NamePiece> markers(int start, int end) =>
          markup!.slice(start, end).map((p) => p.text ? p.withText('') : p);
      final targetPieces = markup.slice(targetStart, targetEnd).toList();
      // Preserve formatted/encoded target text; unify plain spelling variants.
      if (targetPieces.length == 1) {
        targetPieces[0] = targetPieces[0].withText(_text(mapping.target));
      }
      var previousSpace = false;
      final sourcePieces = markup.slice(start, sourceRawEnd).map((piece) {
        if (!piece.text) return piece;
        final decoded =
            XhtmlHtmlCompatibility.parseFragment(piece.raw).text ?? '';
        var value = decoded.replaceAll(RegExp(r'\s+'), ' ');
        if (previousSpace && value.startsWith(' ')) value = value.substring(1);
        if (value.isNotEmpty) previousSpace = value.endsWith(' ');
        return piece.withText(_text(value));
      });
      // Reorder text together with its original wrappers, including the
      // parentheses. Crossed wrappers are reopened without duplicate IDs.
      output
        ..addAll(markup.slice(cursor, start))
        ..addAll(markers(sourceRawEnd, index.offsets[opening]))
        ..addAll(markers(index.ends[opening], targetStart))
        ..addAll(targetPieces)
        ..addAll(markers(targetEnd, index.offsets[closing]))
        ..addAll(
          markup
              .slice(index.offsets[opening], index.ends[opening])
              .map((p) => p.withText('（')),
        )
        ..addAll(sourcePieces)
        ..addAll(
          markup.slice(index.offsets[closing], end).map((p) => p.withText('）')),
        );
      cursor = end;
    }
    if (cursor == 0) return html;
    output.addAll(markup!.slice(cursor, html.length));
    return _NameMarkup.render(output);
  }

  /// Guesses the bracket style already used by the surrounding block so the
  /// normalizer stays visually consistent.
  static String _preferredBracket(String html) {
    // We always emit full-width parens; the model already prefers them, and
    // the residual checker treats half-width inside CJK as fine, but
    // normalizing everything to full-width gives a single consistent look.
    return 'full';
  }

  static bool _isLatinScript(String text) =>
      RegExp(r"^[A-Za-z][A-Za-z .'-]*$").hasMatch(text);

  static bool _isCjkTarget(String targetLanguage) {
    final String lower = targetLanguage.trim().toLowerCase();
    return lower.startsWith('zh') ||
        lower.contains('chinese') ||
        lower.contains('中文') ||
        lower.contains('汉语') ||
        lower.contains('漢語');
  }

  static bool _containsCjk(String text) {
    return RegExp(r'[\u3400-\u9FFF\uF900-\uFAFF\u3040-\u30FF]').hasMatch(text);
  }

  /// Wraps Latin identifiers (URLs / email / footnote anchors / work-title
  /// glosses) in sentinels so the name substitution cannot corrupt them.
  static String _prefixAndSuffixLatinIdentifiers(
    String html,
    List<ProperNameMap> mappings,
  ) {
    // Protect footnote-back link anchors: <a ...>II</a> etc. Those are pure
    // anchor text and must not be treated as a name occurrence.
    final anchors = <Match>[];
    final spans = <(int, int)>[];
    for (final token in epubMarkupTokens.allMatches(html)) {
      final name = token.group(2)?.toLowerCase();
      if (name?.split(':').last != 'a' || token.group(0)!.endsWith('/>')) {
        continue;
      }
      if (token.group(1) != '/') {
        anchors.add(token);
      } else if (anchors.isNotEmpty &&
          anchors.last.group(2)!.toLowerCase() == name) {
        final opening = anchors.removeLast();
        final raw = html.substring(opening.end, token.start);
        if (!raw.contains('&') &&
            !raw.contains('<') &&
            raw.runes.take(13).length > 12) {
          continue;
        }
        final text = XhtmlHtmlCompatibility.parseFragment(raw).text ?? '';
        if (text.trim().isNotEmpty && text.runes.length <= 12) {
          spans.add((opening.start, token.end));
        }
      }
    }
    spans.sort((a, b) => a.$1.compareTo(b.$1));
    final protected = StringBuffer();
    var cursor = 0;
    for (final span in spans) {
      // An outer protected anchor already covers any nested anchor.
      if (span.$1 < cursor) continue;
      protected
        ..write(html.substring(cursor, span.$1))
        ..write('\uE000')
        ..write(html.substring(span.$1, span.$2))
        ..write('\uE001');
      cursor = span.$2;
    }
    protected.write(html.substring(cursor));
    String out = protected.toString();
    // Protect inline work titles in 《》 already carrying the original Latin
    // gloss, e.g. 《国富论》（The Wealth of Nations） — but NOT when the
    // parenthesized span is itself a locked proper name (`《国富论》(Adam
    // Smith)`): that is a name occurrence and must flow through the normal
    // name pipeline instead of being protected away.
    out = out.replaceAllMapped(
      RegExp(
        r'[《「『]\s*[\u3400-\u9FFF\w\s、·，。：；（）()\-—]+\s*[」』》]'
        r"\s*[（(]\s*([A-Za-z][A-Za-z0-9 ,.;:()'\-]{2,60})\s*[)）]",
      ),
      (Match match) {
        final String latin = match
            .group(1)!
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        for (final ProperNameMap mapping in mappings) {
          if (latin.toLowerCase() == mapping.source.toLowerCase()) {
            return match.group(0)!;
          }
          // `《国富论》(by Adam Smith)`: the span is not exactly the locked
          // name, but it contains it as a whole phrase — still a name
          // occurrence. Only multi-word sources get this leniency: a
          // single-word source like `An` would collide with ordinary
          // English words inside work-title glosses (`An American Tragedy`).
          if (mapping.source.trim().contains(' ') &&
              RegExp(
                '\\b${RegExp.escape(mapping.source.trim())}\\b',
                caseSensitive: false,
              ).hasMatch(latin)) {
            return match.group(0)!;
          }
        }
        return '\uE000${_protect(match.group(0)!)}\uE001';
      },
    );
    // Also protect plain URLs/emails/docs so a name that happens to be a URL
    // path component is never treated as a person.
    out = out.replaceAllMapped(
      RegExp(
        r'''(?:(?:https?|ftp)://|www\.)[A-Z0-9._~:/?#\[\]@!$&'()*+,;=%-]+''',
        caseSensitive: false,
      ),
      (Match match) => '\uE000${_protect(match.group(0)!)}\uE001',
    );
    // Email addresses: the local part is a Latin identifier that must not
    // be rewritten even when it equals a locked name (`li@example.com`
    // with `Li` locked).
    out = out.replaceAllMapped(
      RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'),
      (Match match) => '\uE000${_protect(match.group(0)!)}\uE001',
    );
    return out;
  }

  static String _stripIdentifierSentinels(String html) {
    return html
        .replaceAll('\uE001\uE000', '')
        .replaceAll('\uE000', '')
        .replaceAll('\uE001', '');
  }

  static String _protect(String value) => value;
}

/// One compiled set of Latin source names for export and review. A literal
/// word is necessary but never sufficient for a name match.
final class ProperNameGlossary {
  ProperNameGlossary._(this._mappings);
  final List<ProperNameMap> _mappings;
  bool get isEmpty => _mappings.isEmpty;

  late final _index = GlossaryIndex(
    _mappings.map(
      (e) => GlossaryIndex.longestPart(e.source.toLowerCase().split(' ')),
    ),
  );
  late final Map<String, String> targets = Map.unmodifiable({
    for (final entry in _mappings) entry.source: entry.target,
  });

  Iterable<String> matchingSources(String text) sync* {
    if (isEmpty) return;
    final included = <String>{};
    for (final i in _index.candidates(text.toLowerCase())) {
      final key = _mappings[i].source;
      if (included.add(key)) yield key;
    }
  }

  String normalizeHtml(
    String html, {
    required String targetLanguage,
    ProperNameBookState? state,
  }) => ProperNameNormalizer._normalize(
    html,
    _mappings,
    targetLanguage,
    state,
    _index,
  );
}

/// Book-wide first-occurrence tracking for [ProperNameNormalizer].
class ProperNameBookState {
  final Set<String> countedNames = <String>{};
}

/// A single source → target proper-name mapping parsed from the locked
/// glossary.
class ProperNameMap {
  const ProperNameMap({required this.source, required this.target});

  final String source;
  final String target;
}
