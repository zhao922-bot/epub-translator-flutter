/// Standalone Dart API for inspecting books, controlling translation and
/// restoring verified progress. Hosts supply storage and platform policy.
library;

export 'features/translation/domain/models/inspected_chapter.dart';
export 'features/translation/domain/models/inspection_result.dart';
export 'features/translation/domain/models/translation_config.dart';
export 'features/translation/domain/models/translation_job.dart';
export 'features/translation/domain/models/translation_run_estimate.dart';
export 'features/translation/domain/models/translation_run_result.dart';
export 'features/translation/domain/models/translation_style_profile.dart';
export 'features/translation/domain/repositories/translation_repository.dart';
export 'features/translation/engine/translation_engine.dart';
export 'features/translation/engine/translation_history.dart';
export 'features/translation/engine/translation_selection.dart';
export 'features/translation/infrastructure/job_history_store.dart';
export 'features/translation/infrastructure/epub/epub_chapter_translator.dart'
    show countReusableBlocks;
export 'features/translation/infrastructure/repositories/epub_translation_repository.dart'
    show EpubTranslationRepository;
export 'features/translation/infrastructure/translation_cache_store.dart'
    show TranslationCacheStore;
