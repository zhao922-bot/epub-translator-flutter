import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/settings/application/settings_controller.dart';
import '../../features/translation/domain/models/translation_config.dart';
import 'app_messages.dart';

export 'app_messages.dart';

final appStringsProvider = Provider<AppStrings>((ref) {
  final UiLanguage language = ref.watch(
    settingsProvider.select((TranslationConfig config) => config.uiLanguage),
  );
  return AppStrings(language);
});
