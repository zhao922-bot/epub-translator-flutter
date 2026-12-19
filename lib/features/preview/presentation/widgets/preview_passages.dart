import 'package:flutter/material.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../application/preview_reading_store.dart';
import '../preview_strings.dart';

ReadingMode readingModeFor(
  ReadingMode preferred,
  String source,
  String translation,
) {
  if (translation.trim().isEmpty) return ReadingMode.source;
  if (source.trim().isEmpty) return ReadingMode.translation;
  return preferred;
}

RegExp? previewSearchPattern(String text) {
  final query = text.trim();
  return query.isEmpty
      ? null
      : RegExp(RegExp.escape(query), caseSensitive: false, unicode: true);
}

class PreviewPassages extends StatelessWidget {
  const PreviewPassages({
    super.key,
    required this.strings,
    required this.source,
    required this.translation,
    required this.parallel,
    required this.pattern,
    this.mode = ReadingMode.bilingual,
    this.fontSize,
    this.lineHeight = 1.8,
    this.sourcePlaceholder = '',
    this.translationPlaceholder,
  });

  final AppStrings strings;
  final String source;
  final String translation;
  final bool parallel;
  final RegExp? pattern;
  final ReadingMode mode;
  final double? fontSize;
  final double lineHeight;
  final String sourcePlaceholder;
  final String? translationPlaceholder;

  @override
  Widget build(BuildContext context) {
    final bodyStyle = Theme.of(
      context,
    ).textTheme.bodyLarge?.copyWith(fontSize: fontSize, height: lineHeight);
    final original = _Passage(
      bodyStyle: bodyStyle,
      title: strings.sourcePreview,
      body: source,
      placeholder: sourcePlaceholder,
      pattern: pattern,
    );
    final translated = _Passage(
      bodyStyle: bodyStyle,
      title: strings.translatedPreview,
      body: translation,
      placeholder: translationPlaceholder ?? strings.noTranslationYet,
      pattern: pattern,
    );
    final query = pattern;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (query != null &&
            (mode == ReadingMode.translation || !query.hasMatch(source)) &&
            (mode == ReadingMode.source || !query.hasMatch(translation)))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Semantics(
              liveRegion: true,
              child: Text(strings.noMatchingText),
            ),
          ),
        if (mode == ReadingMode.source)
          original
        else if (mode == ReadingMode.translation)
          translated
        else if (parallel)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: original),
              const SizedBox(width: 28),
              Expanded(child: translated),
            ],
          )
        else ...[
          original,
          const SizedBox(height: 28),
          translated,
        ],
      ],
    );
  }
}

class _Passage extends StatelessWidget {
  const _Passage({
    required this.bodyStyle,
    required this.title,
    required this.body,
    required this.placeholder,
    required this.pattern,
  });

  final TextStyle? bodyStyle;
  final String title;
  final String body;
  final String placeholder;
  final RegExp? pattern;

  List<TextSpan> _highlightedSpans(TextStyle style) {
    final query = pattern;
    if (query == null) return const [];
    final spans = <TextSpan>[];
    var position = 0;
    for (final match in query.allMatches(body)) {
      if (match.start > position) {
        spans.add(TextSpan(text: body.substring(position, match.start)));
      }
      spans.add(TextSpan(text: match.group(0), style: style));
      position = match.end;
    }
    if (spans.isNotEmpty && position < body.length) {
      spans.add(TextSpan(text: body.substring(position)));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final spans = _highlightedSpans(
      TextStyle(
        backgroundColor: theme.colorScheme.tertiaryContainer,
        color: theme.colorScheme.onTertiaryContainer,
        fontWeight: FontWeight.w700,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 14),
        if (spans.isEmpty)
          SelectableText(body.isEmpty ? placeholder : body, style: bodyStyle)
        else
          SelectableText.rich(TextSpan(children: spans), style: bodyStyle),
      ],
    );
  }
}
