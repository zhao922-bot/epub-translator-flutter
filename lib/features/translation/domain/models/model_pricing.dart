import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'translation_run_estimate.dart';
import 'translation_token_usage.dart';

/// User-supplied rates per million tokens. Never store endpoint URLs as keys.
class ModelPricing {
  const ModelPricing({
    required this.currency,
    required this.input,
    required this.output,
    this.cachedInput,
  });

  final String currency;
  final double input, output;
  final double? cachedInput;

  static String keyFor(String endpoint, String model) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            endpoint.trim().replaceFirst(RegExp(r'/+$'), ''),
            model.trim(),
          ]),
        ),
      )
      .toString();

  static bool validRate(num? value) =>
      value != null && value.isFinite && value >= 0 && value <= 1e9;

  static Map<String, ModelPricing> readAll(Object? json) {
    if (json is! Map) return const {};
    final prices = <String, ModelPricing>{};
    for (final entry in json.entries) {
      final key = entry.key;
      if (key is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) continue;
      if (entry.value case {
        'currency': final String c,
        'input': final num i,
        'output': final num o,
      }) {
        final cached = (entry.value as Map)['cachedInput'];
        if ((c != 'CNY' && c != 'USD') ||
            !validRate(i) ||
            !validRate(o) ||
            (cached != null && (cached is! num || !validRate(cached)))) {
          continue;
        }
        prices[key] = ModelPricing(
          currency: c,
          input: i.toDouble(),
          output: o.toDouble(),
          cachedInput: (cached as num?)?.toDouble(),
        );
      }
    }
    return Map.unmodifiable(prices);
  }

  Map<String, Object> toJson() => {
    'currency': currency,
    'input': input,
    'output': output,
    'cachedInput': ?cachedInput,
  };

  double cost(int prompt, int completion, {int cached = 0}) {
    final hits = cached.clamp(0, prompt);
    return ((prompt - hits) * input +
            hits * (cachedInput ?? input) +
            completion * output) /
        1e6;
  }

  double reportedCost(TranslationTokenUsage usage) => cost(
    usage.promptTokens,
    usage.completionTokens,
    cached: usage.count('cachedPromptTokens'),
  );

  /// Bounds use the existing whole-book token interval. The input/output mix
  /// and provider prompt-cache hits are unknown before submitting the requests.
  ({double low, double high}) estimate(TranslationRunEstimate work) => (
    low:
        work.bookTokensLow *
        min(input, min(output, cachedInput ?? input)) /
        1e6,
    high:
        work.bookTokensHigh *
        max(input, max(output, cachedInput ?? input)) /
        1e6,
  );

  String _number(double value) => value > 0 && value < 0.0001
      ? '<0.0001'
      : value.toStringAsFixed(value < 1 ? 4 : 2);

  String amount(double value) => '$currency ${_number(value)}';

  String range(double low, double high) {
    final lower = _number(low);
    final upper = _number(high);
    return lower == upper ? '$currency $lower' : '$currency $lower–$upper';
  }
}
