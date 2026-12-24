import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../infrastructure/glossary_library_store.dart';

export '../infrastructure/glossary_library_store.dart'
    show
        GlossaryConflict,
        GlossaryLibrary,
        GlossaryLibraryError,
        GlossaryLibraryStore,
        GlossaryMergeMode,
        GlossaryMergePreview,
        analyzeGlossaryMerge,
        mergeLockedGlossary;

final glossaryLibraryStoreProvider = Provider((ref) => GlossaryLibraryStore());
