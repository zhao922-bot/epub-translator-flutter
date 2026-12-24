import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../infrastructure/epub/epub_chapter_translator.dart';
import '../infrastructure/translation_cache_store.dart';

export '../infrastructure/epub/epub_chapter_translator.dart'
    show TrialPair, TrialRange, TrialResult, countReusableBlocks;
export '../infrastructure/epub/translation_budget_paused.dart'
    show TranslationBudgetAccountingException, TranslationBudgetPausedException;
export '../infrastructure/translation_cache_store.dart'
    show translationCacheStoreProvider;

final trialTranslatorProvider = Provider(
  (ref) => EpubChapterTranslator(
    cacheStore: ref.watch(translationCacheStoreProvider),
  ).translateTrial,
);

final cacheCheckProvider = Provider((ref) => countReusableBlocks);
