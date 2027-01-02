import 'dart:math';

/// An estimate of a physical request's input and maximum output tokens.
typedef TranslationAttemptEstimate = ({int input, int output});

/// Counts physical attempts. Only numeric usage and fixed labels are retained.
class TranslationApiMetrics {
  int requests = 0,
      errors = 0,
      promptTokens = 0,
      completionTokens = 0,
      elapsedMs = 0;
  int usageReportedRequests = 0;
  int totalUsageReportedRequests = 0;
  int reportedTotalTokens = 0;
  int reasoningReportedRequests = 0;
  int reasoningTokens = 0;
  int cachedPromptTokens = 0;
  int promptCacheReportedRequests = 0;
  int chargedTokensEstimate = 0;
  int estimatedUnreportedTokens = 0;
  final Map<String, int> byKind = {},
      finishReasons = {},
      elapsedMsByKind = {},
      promptTokensByKind = {},
      completionTokensByKind = {},
      chargedTokensEstimateByKind = {};

  Map<String, int> get _counts => {
    'requests': requests,
    'errors': errors,
    'promptTokens': promptTokens,
    'completionTokens': completionTokens,
    'elapsedMs': elapsedMs,
    'usageReportedRequests': usageReportedRequests,
    'totalUsageReportedRequests': totalUsageReportedRequests,
    'reportedTotalTokens': reportedTotalTokens,
    'reasoningReportedRequests': reasoningReportedRequests,
    'reasoningTokens': reasoningTokens,
    'cachedPromptTokens': cachedPromptTokens,
    'promptCacheReportedRequests': promptCacheReportedRequests,
    'chargedTokensEstimate': chargedTokensEstimate,
    'estimatedUnreportedTokens': estimatedUnreportedTokens,
  };

  Map<String, Map<String, int>> get _groups => {
    'byKind': byKind,
    'finishReasons': finishReasons,
    'elapsedMsByKind': elapsedMsByKind,
    'promptTokensByKind': promptTokensByKind,
    'completionTokensByKind': completionTokensByKind,
    'chargedTokensEstimateByKind': chargedTokensEstimateByKind,
  };

  Map<String, Object> toJson() => {
    ..._counts,
    for (final e in _groups.entries) e.key: Map<String, int>.of(e.value),
  };

  TranslationApiMetrics();

  TranslationApiMetrics.fromJson(Map<String, Object?> json) {
    _addCounts((key) {
      final value = json[key];
      if (value is! int || value < 0) {
        throw const FormatException('Invalid translation usage counter.');
      }
      return value;
    });
    for (final group in _groups.entries) {
      final value = json[group.key];
      if (value is! Map) {
        throw const FormatException('Invalid translation usage group.');
      }
      for (final e in value.entries) {
        final key = e.key;
        final count = e.value;
        if (key is! String || count is! int || count < 0) {
          throw const FormatException('Invalid translation usage group item.');
        }
        group.value[key] = count;
      }
    }
  }

  void _addCounts(int Function(String) count) {
    requests = _satAdd(requests, count('requests'));
    errors = _satAdd(errors, count('errors'));
    promptTokens = _satAdd(promptTokens, count('promptTokens'));
    completionTokens = _satAdd(completionTokens, count('completionTokens'));
    elapsedMs = _satAdd(elapsedMs, count('elapsedMs'));
    usageReportedRequests = _satAdd(
      usageReportedRequests,
      count('usageReportedRequests'),
    );
    totalUsageReportedRequests = _satAdd(
      totalUsageReportedRequests,
      count('totalUsageReportedRequests'),
    );
    reportedTotalTokens = _satAdd(
      reportedTotalTokens,
      count('reportedTotalTokens'),
    );
    reasoningReportedRequests = _satAdd(
      reasoningReportedRequests,
      count('reasoningReportedRequests'),
    );
    reasoningTokens = _satAdd(reasoningTokens, count('reasoningTokens'));
    cachedPromptTokens = _satAdd(
      cachedPromptTokens,
      count('cachedPromptTokens'),
    );
    promptCacheReportedRequests = _satAdd(
      promptCacheReportedRequests,
      count('promptCacheReportedRequests'),
    );
    chargedTokensEstimate = _satAdd(
      chargedTokensEstimate,
      count('chargedTokensEstimate'),
    );
    estimatedUnreportedTokens = _satAdd(
      estimatedUnreportedTokens,
      count('estimatedUnreportedTokens'),
    );
  }

  void add(TranslationApiMetrics other) {
    final counts = other._counts;
    _addCounts((key) => counts[key]!);
    final groups = _groups;
    for (final group in other._groups.entries) {
      for (final e in group.value.entries) {
        _increment(groups[group.key]!, e.key, e.value);
      }
    }
  }

  void recordAttempt({
    required String kind,
    required TranslationAttemptEstimate estimate,
    Map<dynamic, dynamic>? usage,
    String? finishReason,
    int elapsed = 0,
    bool failed = false,
  }) {
    requests = _satAdd(requests, 1);
    _increment(byKind, kind, 1);
    if (failed) errors = _satAdd(errors, 1);
    final int safeElapsed = elapsed < 0 ? 0 : _clampCount(elapsed);
    elapsedMs = _satAdd(elapsedMs, safeElapsed);
    _increment(elapsedMsByKind, kind, safeElapsed);
    if (finishReason != null) _increment(finishReasons, finishReason, 1);

    final input =
        _tokenCount(usage?['prompt_tokens']) ??
        _tokenCount(usage?['input_tokens']);
    final output =
        _tokenCount(usage?['completion_tokens']) ??
        _tokenCount(usage?['output_tokens']);
    final total = _tokenCount(usage?['total_tokens']);
    final inputDetails =
        usage?['prompt_tokens_details'] ?? usage?['input_tokens_details'];
    final outputDetails =
        usage?['completion_tokens_details'] ?? usage?['output_tokens_details'];
    final int? primaryCached = _tokenCount(
      inputDetails is Map ? inputDetails['cached_tokens'] : null,
    );
    final int? fallbackCached = _tokenCount(usage?['prompt_cache_hit_tokens']);
    final int? cached = (primaryCached != null && primaryCached > 0)
        ? primaryCached
        : (fallbackCached != null && fallbackCached > 0)
        ? fallbackCached
        : (primaryCached ?? fallbackCached);
    final reasoning =
        _tokenCount(
          outputDetails is Map ? outputDetails['reasoning_tokens'] : null,
        ) ??
        _tokenCount(usage?['reasoning_tokens']);
    // Some gateways synthesize zero counts even for non-empty replies and
    // omit total_tokens. Treat that placeholder like missing usage.
    final reportedInput = max(input ?? 0, cached ?? 0);
    final reportedOutput = max(output ?? 0, reasoning ?? 0);
    final zeroPlaceholder =
        (total ?? 0) == 0 &&
        reportedInput == 0 &&
        reportedOutput == 0 &&
        (estimate.input > 0 || estimate.output > 0);
    if (input != null) {
      promptTokens = _satAdd(promptTokens, input);
      _increment(promptTokensByKind, kind, input);
    }
    if (output != null) {
      completionTokens = _satAdd(completionTokens, output);
      _increment(completionTokensByKind, kind, output);
    }
    if (cached != null) {
      promptCacheReportedRequests = _satAdd(promptCacheReportedRequests, 1);
      cachedPromptTokens = _satAdd(cachedPromptTokens, cached);
    }
    if (reasoning != null) {
      reasoningReportedRequests = _satAdd(reasoningReportedRequests, 1);
      reasoningTokens = _satAdd(reasoningTokens, reasoning);
    }
    if (!zeroPlaceholder && input != null && output != null) {
      usageReportedRequests = _satAdd(usageReportedRequests, 1);
    }
    if (!zeroPlaceholder && total != null) {
      totalUsageReportedRequests = _satAdd(totalUsageReportedRequests, 1);
      reportedTotalTokens = _satAdd(reportedTotalTokens, total);
    }

    if (total != null && !zeroPlaceholder) {
      _recordCharge(kind, max(total, _satAdd(reportedInput, reportedOutput)));
      return;
    }
    final chargedInput =
        (!zeroPlaceholder ? input : null) ?? max(estimate.input, reportedInput);
    final chargedOutput =
        (!zeroPlaceholder ? output : null) ??
        max(estimate.output, reportedOutput);
    _recordCharge(
      kind,
      _satAdd(
        max(chargedInput, reportedInput),
        max(chargedOutput, reportedOutput),
      ),
    );
    estimatedUnreportedTokens = _satAdd(
      estimatedUnreportedTokens,
      _satAdd(
        (zeroPlaceholder || input == null)
            ? max(0, chargedInput - reportedInput)
            : 0,
        (zeroPlaceholder || output == null)
            ? max(0, chargedOutput - reportedOutput)
            : 0,
      ),
    );
  }

  void _recordCharge(String kind, int count) {
    chargedTokensEstimate = _satAdd(chargedTokensEstimate, count);
    _increment(chargedTokensEstimateByKind, kind, count);
  }

  static const int _kMaxCounter = 1 << 50;

  static int _clampCount(int value) =>
      value < 0 ? 0 : (value > _kMaxCounter ? _kMaxCounter : value);

  static int _satAdd(int a, int b) {
    final int safeA = _clampCount(a);
    final int safeB = _clampCount(b);
    final int sum = safeA + safeB;
    return sum > _kMaxCounter ? _kMaxCounter : sum;
  }

  static int? _tokenCount(Object? value) {
    if (value is int) {
      return value >= 0 ? (value > _kMaxCounter ? _kMaxCounter : value) : null;
    }
    if (value is num &&
        value.isFinite &&
        value >= 0 &&
        value.truncateToDouble() == value) {
      return value > _kMaxCounter ? _kMaxCounter : value.toInt();
    }
    return null;
  }

  static void _increment(Map<String, int> map, String key, int count) {
    map.update(
      key,
      (value) => _satAdd(value, count),
      ifAbsent: () => _clampCount(count),
    );
  }
}
