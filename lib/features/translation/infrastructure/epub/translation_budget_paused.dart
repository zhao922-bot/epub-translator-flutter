import '../../domain/models/translation_token_usage.dart';

/// Orchestration must stop without substituting a fallback translation.
sealed class TranslationBookBudgetException implements Exception {
  const TranslationBookBudgetException();
}

/// A whole-book run cannot afford another physical API attempt.
class TranslationBudgetPausedException extends TranslationBookBudgetException {
  const TranslationBudgetPausedException(Map<String, Object> apiUsage)
    : _usageRecord = apiUsage;

  final Map<String, Object> _usageRecord;
  ApiUsage get apiUsage => ApiUsage(_usageRecord);

  int get maxBookTokens => apiUsage.tokens.maxBookTokens;
  int get nextRequestEstimatedTokens => apiUsage.tokens.nextRequestTokens;
}

class TranslationBudgetAccountingException
    extends TranslationBookBudgetException {
  const TranslationBudgetAccountingException({this.inUse = false});

  final bool inUse;

  @override
  String toString() => inUse
      ? 'Another run is recording API usage for this EPUB. Try again after it stops.'
      : 'API usage for this EPUB could not be read or saved.';
}
