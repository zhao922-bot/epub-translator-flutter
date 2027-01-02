import 'package:flutter/material.dart';

import '../../domain/models/model_pricing.dart';
import '../../domain/models/translation_token_usage.dart';
import '../../../../shared/localization/translation_progress_strings.dart';

class ReportedCost extends StatelessWidget {
  const ReportedCost({
    super.key,
    required this.price,
    required this.usage,
    required this.zh,
  });

  final ModelPricing price;
  final TranslationTokenUsage usage;
  final bool zh;

  @override
  Widget build(BuildContext context) {
    if (usage.requests == 0) return const SizedBox.shrink();
    if (usage.reportedTokens == 0 && usage.reportedRequests == 0) {
      return Text(TranslationProgressStrings(zh).missingUsage);
    }
    return Text(
      [
        TranslationProgressStrings(zh).reportedCost,
        price.amount(price.reportedCost(usage)),
        if (usage.incompleteUsageRequests > 0)
          TranslationProgressStrings(zh).partialUsage,
      ].join(' · '),
    );
  }
}
