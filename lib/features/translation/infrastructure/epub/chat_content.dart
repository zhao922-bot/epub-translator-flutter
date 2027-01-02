part of 'translation_api_client.dart';

final RegExp _whitespace = RegExp(r'\s');

final RegExp _leadingReasoningBlocks = RegExp(
  r'^(?:\s*<think(?:\s[^>]*)?>[\s\S]*?</think>)+',
  caseSensitive: false,
);

final RegExp _thinkOpeningPrefix = RegExp(
  r'<think(?=[\s>])',
  caseSensitive: false,
);

final RegExp _jsonFence = RegExp(r'```(?:json)?\s*([\s\S]*?)\s*```');

String _safeFinishReason(Object? reason) => switch (reason) {
  null => 'omitted',
  'stop' ||
  'eos_token' ||
  'length' ||
  'content_filter' ||
  'tool_calls' ||
  'function_call' => reason as String,
  _ => 'unsupported',
};

/// A trailing reasoning block needs a complete closing tag at the end.
bool _endsWithThinkClose(String content) {
  int end = content.length;
  // Match the non-Unicode regexp's trailing \s*: tab, LF, VT, FF, CR, space.
  while (end > 0) {
    final int unit = content.codeUnitAt(end - 1);
    if (unit != 0x20 &&
        unit != 0x09 &&
        unit != 0x0A &&
        unit != 0x0B &&
        unit != 0x0C &&
        unit != 0x0D) {
      break;
    }
    end--;
  }
  const String close = '</think>';
  if (end < close.length) return false;
  return content.substring(end - close.length, end).toLowerCase() == close;
}

/// Protect a JSON envelope's literal tags before scanning its suffix.
/// Each JSON string is traversed once, including its escape sequences.
int _jsonEnvelopeEnd(String content) {
  int start = 0;
  while (start < content.length && _whitespace.hasMatch(content[start])) {
    start++;
  }
  if (content.startsWith('```', start)) {
    start += 3;
    if (content.startsWith('json', start)) start += 4;
    while (start < content.length && _whitespace.hasMatch(content[start])) {
      start++;
    }
  }
  if (start >= content.length ||
      (content[start] != '{' && content[start] != '[')) {
    return 0;
  }
  int depth = 0;
  for (int cursor = start; cursor < content.length; cursor++) {
    final String character = content[cursor];
    if (character == '"') {
      try {
        cursor = _jsonStringEnd(content, cursor);
      } on FormatException {
        return 0;
      }
    } else if (character == '{' || character == '[') {
      depth++;
    } else if (character == '}' || character == ']') {
      if (--depth == 0) return cursor + 1;
    }
  }
  return 0;
}

/// Scan backwards over complete, consecutive suffix blocks. A preceding
/// closing tag bounds each scan; no prefix is repeatedly searched.
int _trailingReasoningStart(String content) {
  final int lowerBound = _jsonEnvelopeEnd(content);
  int strippedEnd = content.length;
  int end = strippedEnd;
  const String close = '</think>';
  while (end > lowerBound) {
    while (end > lowerBound && _whitespace.hasMatch(content[end - 1])) {
      end--;
    }
    final int closingStart = end - close.length;
    if (closingStart < lowerBound ||
        content.substring(closingStart, end).toLowerCase() != close) {
      break;
    }
    int opening = -1;
    int tagEnd = -1;
    bool sawClosingTag = false;
    for (int cursor = closingStart - 1; cursor >= lowerBound; cursor--) {
      if (content[cursor] == '>') {
        if (sawClosingTag) break;
        tagEnd = cursor;
      }
      if (content[cursor] != '<') continue;
      if (cursor + close.length <= closingStart &&
          content.substring(cursor, cursor + close.length).toLowerCase() ==
              close) {
        // An opening tag's attributes may contain this literal close.
        // Search only to the preceding '>', never across another block.
        sawClosingTag = true;
        continue;
      }
      final Match? prefix = _thinkOpeningPrefix.matchAsPrefix(content, cursor);
      if (prefix != null && tagEnd >= prefix.end) {
        // Keep the earliest opening before the next closing tag, matching
        // the previous stripping semantics for nested opening tags.
        opening = cursor;
      }
    }
    if (opening < 0) break;
    strippedEnd = end = opening;
  }
  return strippedEnd;
}

/// Removes `<think>...</think>` reasoning blocks that reasoning models
/// (for example DeepSeek-R1 variants) may prepend or append to the content.
///
/// These blocks are model-internal reasoning, not translation output; they
/// would otherwise break strict JSON parsing in batch mode and be mistaken
/// for untranslated source text in single-block mode.
String _stripReasoningBlocks(String content) {
  // Interior blocks can be literal translation text, including JSON values.
  String stripped = content.replaceFirst(_leadingReasoningBlocks, '');
  if (_endsWithThinkClose(stripped)) {
    stripped = stripped.substring(0, _trailingReasoningStart(stripped));
  }
  return stripped.trim();
}

String _stripJsonFence(String content) {
  final String normalized = content.trim();
  final Match? fenced = _jsonFence.firstMatch(normalized);
  return fenced?.group(1)?.trim() ?? normalized;
}
