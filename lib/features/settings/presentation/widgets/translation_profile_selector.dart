import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../../translation/domain/models/translation_profile.dart';
import '../../application/settings_controller.dart';
import 'settings_copy.dart';

extension _ProfileCopy on AppStrings {
  String get profileTitle => isChinese ? '翻译方案' : 'Translation profile';

  String label(TranslationProfile profile) => switch (profile) {
    TranslationProfile.economy => isChinese ? '经济' : 'Economy',
    TranslationProfile.balanced => isChinese ? '均衡' : 'Balanced',
    TranslationProfile.highQuality => isChinese ? '高质量' : 'High quality',
    TranslationProfile.custom => isChinese ? '自定义' : 'Custom',
  };

  String description(TranslationProfile profile) => switch (profile) {
    TranslationProfile.economy =>
      isChinese
          ? '精简请求，保留残留检查，跳过风格分析和语义复核。'
          : 'Use compact prompts and check for untranslated text. Skip style analysis and semantic review.',
    TranslationProfile.balanced =>
      isChinese
          ? '分析书籍风格，复核风险段落并进行少量抽查。'
          : 'Analyze the book’s style, review risky passages and spot-check others.',
    TranslationProfile.highQuality =>
      isChinese
          ? '分析书籍风格，在预算内复核全部段落。'
          : 'Analyze the book’s style and review all paragraphs within budget.',
    TranslationProfile.custom =>
      isChinese
          ? '保留当前设置。可在翻译设置和高级参数中逐项调整。'
          : 'Keep your settings. Customize individual options in Translation and Advanced parameters.',
  };

  List<String> changes(
    TranslationProfileSettings before,
    TranslationProfileSettings after,
  ) {
    String toggle(bool value) =>
        value ? (isChinese ? '开启' : 'On') : (isChinese ? '关闭' : 'Off');
    String scope(SemanticReviewScope value) => value == SemanticReviewScope.all
        ? (isChinese ? '全部段落' : 'All paragraphs')
        : (isChinese ? '风险段落与抽查' : 'Risks and spot checks');
    final result = <String>[];
    void change(String name, bool from, bool to) {
      if (from != to) result.add('$name · ${toggle(from)} → ${toggle(to)}');
    }

    change(tokenSavingMode, before.tokenSavingMode, after.tokenSavingMode);
    change(
      residualQualityCheck,
      before.residualQualityCheck,
      after.residualQualityCheck,
    );
    change(
      styleProfileEnabled,
      before.styleProfileEnabled,
      after.styleProfileEnabled,
    );
    change(
      isChinese ? '译文语义复核' : 'Semantic translation review',
      before.semanticQualityCheck,
      after.semanticQualityCheck,
    );
    if (before.semanticReviewScope != after.semanticReviewScope) {
      final name = isChinese ? '复核范围' : 'Review scope';
      result.add(
        '$name · ${scope(before.semanticReviewScope)} → ${scope(after.semanticReviewScope)}',
      );
    }
    change(
      isChinese ? '自动应用已验证的修正' : 'Automatically apply verified corrections',
      before.autoApplyVerifiedCorrections,
      after.autoApplyVerifiedCorrections,
    );
    change(
      isChinese ? '重试上次未通过的复核' : 'Retry previously rejected reviews',
      before.retryIncompleteReviews,
      after.retryIncompleteReviews,
    );
    return result;
  }
}

class TranslationProfileSelector extends ConsumerWidget {
  const TranslationProfileSelector({super.key, required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final current = ref.watch(
      settingsProvider.select((c) => c.translationProfile),
    );
    return ListTile(
      key: const ValueKey('settings-translation-profile'),
      contentPadding: EdgeInsets.zero,
      title: Text('${strings.profileTitle} · ${strings.label(current)}'),
      subtitle: Text(strings.description(current)),
      trailing: const Icon(Icons.chevron_right),
      enabled: enabled,
      onTap: enabled ? () => _choose(context, ref, strings) : null,
    );
  }

  Future<void> _choose(
    BuildContext context,
    WidgetRef ref,
    AppStrings strings,
  ) async {
    final controller = ref.read(settingsProvider.notifier);
    await controller.ready;
    if (!context.mounted ||
        ref.read(translationDashboardProvider).isRunActive) {
      return;
    }
    final config = ref.read(settingsProvider);
    final before = config.profileSettings;
    final choice = await showDialog<TranslationProfile>(
      context: context,
      builder: (_) => _ProfileDialog(
        strings: strings,
        current: config.translationProfile,
        before: before,
      ),
    );
    if (!context.mounted ||
        choice == null ||
        ref.read(translationDashboardProvider).isRunActive) {
      return;
    }
    if (ref.read(settingsProvider).profileSettings != before) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isChinese
                ? '设置已更新，请重新预览方案。'
                : 'Settings changed. Preview the profile again.',
          ),
        ),
      );
      return;
    }
    await controller.applyTranslationProfile(choice);
  }
}

class _ProfileDialog extends StatefulWidget {
  const _ProfileDialog({
    required this.strings,
    required this.current,
    required this.before,
  });

  final AppStrings strings;
  final TranslationProfile current;
  final TranslationProfileSettings before;

  @override
  State<_ProfileDialog> createState() => _ProfileDialogState();
}

class _ProfileDialogState extends State<_ProfileDialog> {
  late TranslationProfile selected = widget.current;

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final after = selected.settings ?? widget.before;
    final changes = strings.changes(widget.before, after);
    final zh = strings.isChinese;
    return AlertDialog(
      scrollable: true,
      title: Text(strings.profileTitle),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final profile in TranslationProfile.values)
                ChoiceChip(
                  key: ValueKey('translation-profile-${profile.name}'),
                  label: Text(strings.label(profile)),
                  selected: profile == selected,
                  onSelected: (_) => setState(() => selected = profile),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(strings.description(selected)),
          if (changes.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              zh ? '将更改以下设置' : 'Changes',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            for (final line in changes) Text(line),
            const SizedBox(height: 12),
            if (after.semanticQualityCheck)
              Text(
                zh
                    ? '风格分析和语义复核会增加 API 请求和费用。复核仅提供建议。'
                    : 'Style analysis and semantic review incur extra API costs. Review provides suggestions only.',
              ),
            Text(
              zh ? '保留当前速度、模型和预算。' : 'Speed, model and budgets stay unchanged.',
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.dialogCancel),
        ),
        if (selected == TranslationProfile.custom)
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(zh ? '手动调整' : 'Customize in settings'),
          )
        else
          FilledButton(
            key: const ValueKey('translation-profile-apply'),
            onPressed: changes.isEmpty
                ? null
                : () => Navigator.pop(context, selected),
            child: Text(zh ? '应用方案' : 'Apply profile'),
          ),
      ],
    );
  }
}
