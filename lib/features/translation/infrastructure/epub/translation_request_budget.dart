part of 'epub_chapter_translator.dart';

/// UTF-8 byte/4 is a common Latin-text token estimate. Byte counts also avoid
/// undercounting non-Latin text; 1.2 headroom covers markup and JSON escaping.
class _TranslationRequestBudget {
  static const int bytesPerToken = 4;
  static const double conservativeFactor = 1.2;

  /// Provider-agnostic guard for the max_tokens request parameter: no
  /// legitimate batch (bounded by the chunk-size planner) needs more output
  /// than this, while an unbounded estimate risks a provider-side 400 for an
  /// out-of-range parameter. Providers with a stricter output cap surface a
  /// context-overflow 400, which takes the shrink fallback instead of
  /// aborting the run (see TranslationApiClient.isContextOverflowError).
  static const int maxOutputTokensCeiling = 32768;

  /// Absolute sanity bound for the adaptive single-block ceiling below: no
  /// current model accepts more output tokens than this, so a larger
  /// max_tokens would be rejected outright instead of degrading gracefully.
  /// This is intentionally not per-model: providers with a stricter cap
  /// surface a 400 that the shrink/degrade path already handles.
  static const int maxAdaptiveOutputTokens = 131072;

  static int estimateTokens(String value) =>
      (utf8.encode(value).length / bytesPerToken * conservativeFactor).ceil();

  static ({int fixedTokens, int payloadTokens, int totalTokens}) forRequest(
    Map<String, Object?> data,
  ) {
    final messages = data['messages'] as List<Map<String, String>>;
    final fixed = messages
        .where((m) => m['role'] != 'user')
        .map((m) => m['content'] ?? '')
        .join('\n');
    final payload = messages
        .where((m) => m['role'] == 'user')
        .map((m) => m['content'] ?? '')
        .join('\n');
    final fixedTokens = estimateTokens(fixed);
    final payloadTokens = estimateTokens(payload);
    return (
      fixedTokens: fixedTokens,
      payloadTokens: payloadTokens,
      totalTokens: fixedTokens + payloadTokens,
    );
  }

  static void apply(Map<String, Object?> data) {
    final budget = forRequest(data);
    // Equivalent upward budget: the HTML/JSON baseline plus every fixed
    // instruction, including style, locks and idiomatic rules. No private
    // accounting fields are sent to OpenAI-compatible gateways. The model
    // output ceiling keeps a misestimated input from sending a max_tokens
    // value the provider rejects outright.
    data['max_tokens'] = min(
      _adaptiveCeiling(data),
      max(256, budget.totalTokens),
    );
  }

  /// Ceiling for [apply]: the default [maxOutputTokensCeiling] for normal
  /// multi-block batches, or — when a single block occupies the whole batch
  /// (e.g. one giant block alone after the shrink fallbacks) — an adaptive
  /// ceiling scaled from that block's own estimated output tokens, so the
  /// translation is not truncated mid-block. Bounded by
  /// [maxAdaptiveOutputTokens] as the model-side sanity limit.
  static int _adaptiveCeiling(Map<String, Object?> data) {
    final String? blockText = _singleBlockText(data);
    if (blockText == null) return maxOutputTokensCeiling;
    // Translation output tracks input size; estimateTokens already carries
    // the conservative headroom, so it doubles as the output estimate.
    return min(
      maxAdaptiveOutputTokens,
      max(maxOutputTokensCeiling, estimateTokens(blockText)),
    );
  }

  /// Returns the source text when the request payload carries exactly one
  /// translatable block, else null. Batch payloads are JSON objects with a
  /// top-level "blocks" array; the single-block HTML fallback and the
  /// protected-slot text fallback carry the block as a raw (non-JSON) user
  /// message, recognized by their distinctive system prompts (P2-#17).
  /// Other non-batch requests (memory, style profile, ...) never match and
  /// keep the default ceiling.
  static String? _singleBlockText(Map<String, Object?> data) {
    try {
      final messages = data['messages'];
      if (messages is! List) return null;
      String? lastUserContent;
      bool sawBlocksPayload = false;
      bool htmlFragmentFallback = false;
      bool slotTextFallback = false;
      for (final message in messages) {
        if (message is! Map) continue;
        final content = message['content'];
        if (content is! String) continue;
        if (message['role'] == 'system') {
          // The batch payloads share the "You translate EPUB HTML fragments"
          // prefix with the single-block fallback; they are told apart by
          // the JSON "blocks" payload detected below.
          if (content.startsWith('You translate EPUB HTML fragments into ')) {
            htmlFragmentFallback = true;
          } else if (content.startsWith(
            'Read-only plain-text summary of the source block.',
          )) {
            slotTextFallback = true;
          }
          continue;
        }
        if (message['role'] != 'user') continue;
        lastUserContent = content;
        // A non-JSON user message is not a batch payload, but may still be
        // a raw fallback block; keep scanning instead of aborting.
        Map<Object?, Object?>? decoded;
        try {
          final Object? parsed = jsonDecode(content);
          if (parsed is Map) decoded = parsed;
        } catch (_) {
          // Not JSON: not a batch payload, but may still be a raw fallback
          // block; keep scanning instead of aborting.
        }
        if (decoded == null) continue;
        final blocks = decoded['blocks'];
        if (blocks is! List) continue;
        sawBlocksPayload = true;
        if (blocks.length != 1) continue;
        final block = blocks.single;
        if (block is! Map) continue;
        final html = block['html'];
        if (html is String && html.isNotEmpty) return html;
        final slots = block['slots'];
        if (slots is List) {
          final texts = <String>[
            for (final slot in slots)
              if (slot is Map && slot['text'] is String) slot['text'] as String,
          ];
          if (texts.isNotEmpty) return texts.join('\n');
        }
      }
      // P2-#17: fallback requests carry a single raw block in the user
      // message. Without recognition the adaptive ceiling stays at the
      // default and a giant block is truncated mid-translation. Batch-shaped
      // payloads (even multi-block ones) keep the default ceiling.
      if (lastUserContent == null ||
          sawBlocksPayload ||
          (!htmlFragmentFallback && !slotTextFallback)) {
        return null;
      }
      // The retry instruction suffix is prompt scaffolding, not block text.
      // Truncate only a trailing retry marker (P2-#10): the old code cut at
      // the first "\n\n[RETRY]" anywhere, so a source block literally
      // containing it (e.g. pasted logs) was truncated mid-text. A marker
      // is only scaffolding when it trails the message — bare at the very
      // end, or followed by the retry instruction the client appends.
      String text = lastUserContent.trim();
      const String retryMarker = '\n\n[RETRY]';
      final int retryIndex = text.lastIndexOf(retryMarker);
      if (retryIndex >= 0) {
        final String after = text.substring(retryIndex + retryMarker.length);
        if (after.trim().isEmpty ||
            after.startsWith(' The previous translation was rejected')) {
          text = text.substring(0, retryIndex).trim();
        }
      }
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }
}
