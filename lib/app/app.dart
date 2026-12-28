import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/settings/application/settings_controller.dart';
import '../features/translation/domain/models/translation_config.dart';
import '../shared/localization/app_strings.dart';
import 'routes.dart';
import 'theme/app_theme.dart';

class EpubTranslatorApp extends ConsumerStatefulWidget {
  const EpubTranslatorApp({super.key});

  @override
  ConsumerState<EpubTranslatorApp> createState() => _AppState();
}

class _AppState extends ConsumerState<EpubTranslatorApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _updateLanguage(WidgetsBinding.instance.platformDispatcher.locale);
      }
    });
  }

  @override
  void didChangeLocales(List<Locale>? locales) => _updateLanguage(
    locales?.firstOrNull ?? WidgetsBinding.instance.platformDispatcher.locale,
  );

  void _updateLanguage(Locale locale) {
    ref
        .read(settingsProvider.notifier)
        .systemLanguageChanged(
          locale.languageCode == 'zh' ? UiLanguage.chinese : UiLanguage.english,
        );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final UiLanguage uiLanguage = ref.watch(
      settingsProvider.select((TranslationConfig config) => config.uiLanguage),
    );
    final AppThemeMode appThemeMode = ref.watch(
      settingsProvider.select((TranslationConfig config) => config.themeMode),
    );
    final double? textScale = ref.watch(
      settingsProvider.select(
        (config) => config.followSystemTextScale ? null : config.textScale,
      ),
    );
    return MaterialApp.router(
      title: strings.appTitle,
      locale: Locale(uiLanguage == UiLanguage.chinese ? 'zh' : 'en'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      debugShowCheckedModeBanner: false,
      routerConfig: appRouter,
      theme: AppTheme.light(uiLanguage),
      darkTheme: AppTheme.dark(uiLanguage),
      themeMode: switch (appThemeMode) {
        AppThemeMode.system => ThemeMode.system,
        AppThemeMode.light => ThemeMode.light,
        AppThemeMode.dark => ThemeMode.dark,
      },
      builder: (BuildContext context, Widget? child) {
        if (textScale == null) return child ?? const SizedBox.shrink();
        final MediaQueryData media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: TextScaler.linear(textScale.clamp(0.9, 1.3)),
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}
