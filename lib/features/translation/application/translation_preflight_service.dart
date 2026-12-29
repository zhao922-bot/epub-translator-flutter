import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/platform/native_platform_bridge.dart';
import '../infrastructure/epub/epub_chapter_translator.dart';
import 'translation_cache_provider.dart';

export '../infrastructure/epub/epub_chapter_translator.dart'
    show TrialPair, TrialRange, TrialResult, countReusableBlocks;
export '../infrastructure/epub/translation_budget_paused.dart'
    show TranslationBudgetAccountingException, TranslationBudgetPausedException;
export 'translation_cache_provider.dart';

final trialTranslatorProvider = Provider(
  (ref) => EpubChapterTranslator(
    cacheStore: ref.watch(translationCacheStoreProvider),
    longPathsEnabledReader: NativePlatformBridge.windowsLongPathsEnabled,
  ).translateTrial,
);

final cacheCheckProvider = Provider((ref) => countReusableBlocks);
