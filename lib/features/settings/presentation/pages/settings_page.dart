import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/widgets/page_scaffold.dart';
import '../../application/settings_controller.dart';
import '../widgets/settings_api_section.dart';
import '../widgets/settings_appearance_section.dart';
import '../widgets/settings_notices.dart';
import '../widgets/settings_translation_section.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage>
    with WidgetsBindingObserver {
  final _apiSection = GlobalKey<SettingsApiSectionState>();
  final _translationSection = GlobalKey();
  final _appearanceSection = GlobalKey();

  void _jump(GlobalKey key) {
    FocusScope.of(context).unfocus();
    final target = key.currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      unawaited(ref.read(settingsProvider.notifier).flushSliderChanges());
      final apiSection = _apiSection.currentState;
      if (apiSection != null) unawaited(apiSection.commitPendingFields());
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    return PageScaffold(
      title: strings.settingsTitle,
      subtitle: strings.settingsSubtitle,
      child: Column(
        children: [
          const SettingsNotices(),
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 6,
              children: [
                TextButton(
                  onPressed: () => _jump(_apiSection),
                  child: Text(strings.isChinese ? '接口与模型' : 'API and model'),
                ),
                TextButton(
                  key: const ValueKey('jump-appearance'),
                  onPressed: () => _jump(_appearanceSection),
                  child: Text(
                    strings.isChinese ? '语言与外观' : 'Language and appearance',
                  ),
                ),
                TextButton(
                  onPressed: () => _jump(_translationSection),
                  child: Text(
                    strings.isChinese ? '翻译选项' : 'Translation options',
                  ),
                ),
              ],
            ),
          ),
          SettingsApiSection(key: _apiSection),
          const SizedBox(height: 14),
          SettingsTranslationSection(
            key: _translationSection,
            commitPendingApiFields: () =>
                _apiSection.currentState?.commitPendingFields() ??
                Future<bool>.value(true),
          ),
          const SizedBox(height: 28),
          SettingsAppearanceSection(key: _appearanceSection),
          const SizedBox(height: 14),
        ],
      ),
    );
  }
}
