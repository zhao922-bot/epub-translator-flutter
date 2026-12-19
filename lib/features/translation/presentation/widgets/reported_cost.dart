import 'package:flutter/material.dart';

import '../../domain/models/model_pricing.dart';
import '../../domain/models/translation_token_usage.dart';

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
      return Text(
        zh
            ? '服务商未提供可计价的输入和输出用量。'
            : 'Provider input and output usage unavailable.',
      );
    }
    return Text(
      [
        zh ? '已报告用量按当前单价估算' : 'Reported usage at current rates',
        price.amount(price.reportedCost(usage)),
        if (usage.incompleteUsageRequests > 0)
          zh ? '部分用量未知' : 'some usage unknown',
      ].join(' · '),
    );
  }
}
