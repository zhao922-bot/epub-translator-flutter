import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../application/settings_controller.dart';
import 'settings_sections.dart';
import 'settings_slider.dart';
import '../../../../shared/localization/settings_options_strings.dart';

class SettingsAppearanceSection extends ConsumerWidget {
  const SettingsAppearanceSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final controller = ref.read(settingsProvider.notifier);
    final (uiLanguage, themeMode, systemLanguage, systemScale) = ref.watch(
      settingsProvider.select(
        (c) => (
          c.uiLanguage,
          c.themeMode,
          c.followSystemLanguage,
          c.followSystemTextScale,
        ),
      ),
    );
    return SettingsSection(
      title: strings.appearanceSection,
      icon: Icons.palette_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            strings.uiLanguage,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              ChoiceChip(
                label: Text(
                  SettingsOptionsStrings(strings.isChinese).systemLanguage,
                ),
                selected: systemLanguage,
                onSelected: (_) => controller.followDeviceLanguage(true),
              ),
              for (final language in UiLanguage.values)
                ChoiceChip(
                  label: Text(
                    language == UiLanguage.english
                        ? strings.englishLabel
                        : strings.chineseLabel,
                  ),
                  selected: !systemLanguage && uiLanguage == language,
                  onSelected: (_) => controller.setUiLanguage(language),
                ),
            ],
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              SettingsOptionsStrings(strings.isChinese).systemFontSize,
            ),
            value: systemScale,
            onChanged: controller.followDeviceTextScale,
          ),
          if (!systemScale)
            SettingsSlider(
              select: (c) => c.textScale.clamp(0.9, 1.3),
              label: (v) =>
                  '${strings.textScaleLabel}: ${v.toStringAsFixed(2)}x',
              min: 0.9,
              max: 1.3,
              divisions: 8,
              onChanged: controller.setTextScale,
              onChangeEnd: (_) => controller.flushSliderChanges(),
            ),
          const SizedBox(height: 16),
          Text(
            strings.themeSection,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
          SegmentedButton<AppThemeMode>(
            showSelectedIcon: false,
            segments: <ButtonSegment<AppThemeMode>>[
              ButtonSegment<AppThemeMode>(
                value: AppThemeMode.system,
                label: Text(strings.systemThemeLabel),
              ),
              ButtonSegment<AppThemeMode>(
                value: AppThemeMode.light,
                label: Text(strings.lightThemeLabel),
              ),
              ButtonSegment<AppThemeMode>(
                value: AppThemeMode.dark,
                label: Text(strings.darkThemeLabel),
              ),
            ],
            selected: <AppThemeMode>{themeMode},
            onSelectionChanged: (Set<AppThemeMode> selection) {
              controller.setThemeMode(selection.first);
            },
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}
