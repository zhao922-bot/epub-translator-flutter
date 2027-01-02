import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../../translation/domain/models/translation_profile.dart';
import '../../application/settings_controller.dart';
import 'settings_strings.dart';
import '../../../../shared/localization/settings_options_strings.dart';

extension _ProfileCopy on AppStrings {
  String get profileTitle => SettingsOptionsStrings(isChinese).profile;

  String label(TranslationProfile profile) => switch (profile) {
    TranslationProfile.economy => SettingsOptionsStrings(isChinese).economy,
    TranslationProfile.balanced => SettingsOptionsStrings(isChinese).balanced,
    TranslationProfile.highQuality => SettingsOptionsStrings(isChinese).quality,
    TranslationProfile.custom => SettingsOptionsStrings(isChinese).custom,
  };

  String description(TranslationProfile profile) => switch (profile) {
    TranslationProfile.economy => SettingsOptionsStrings(isChinese).economyHint,
    TranslationProfile.balanced => SettingsOptionsStrings(
      isChinese,
    ).balancedHint,
    TranslationProfile.highQuality => SettingsOptionsStrings(
      isChinese,
    ).qualityHint,
    TranslationProfile.custom => SettingsOptionsStrings(isChinese).customHint,
  };

  List<String> changes(
    TranslationProfileSettings before,
    TranslationProfileSettings after,
  ) {
    String toggle(bool value) => value
        ? (SettingsOptionsStrings(isChinese).on)
        : (SettingsOptionsStrings(isChinese).off);
    String scope(SemanticReviewScope value) => value == SemanticReviewScope.all
        ? (SettingsOptionsStrings(isChinese).allParagraphs)
        : (SettingsOptionsStrings(isChinese).risks);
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
      SettingsOptionsStrings(isChinese).semanticReview,
      before.semanticQualityCheck,
      after.semanticQualityCheck,
    );
    if (before.semanticReviewScope != after.semanticReviewScope) {
      final name = SettingsOptionsStrings(isChinese).reviewScope;
      result.add(
        '$name · ${scope(before.semanticReviewScope)} → ${scope(after.semanticReviewScope)}',
      );
    }
    change(
      SettingsOptionsStrings(isChinese).applyVerified,
      before.autoApplyVerifiedCorrections,
      after.autoApplyVerifiedCorrections,
    );
    change(
      SettingsOptionsStrings(isChinese).retryRejected,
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
          content: Text(SettingsOptionsStrings(strings.isChinese).staleProfile),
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
              SettingsOptionsStrings(zh).changes,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            for (final line in changes) Text(line),
            const SizedBox(height: 12),
            if (after.semanticQualityCheck)
              Text(SettingsOptionsStrings(zh).extraCost),
            Text(SettingsOptionsStrings(zh).preservedSettings),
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
            child: Text(SettingsOptionsStrings(zh).customize),
          )
        else
          FilledButton(
            key: const ValueKey('translation-profile-apply'),
            onPressed: changes.isEmpty
                ? null
                : () => Navigator.pop(context, selected),
            child: Text(SettingsOptionsStrings(zh).applyProfile),
          ),
      ],
    );
  }
}
