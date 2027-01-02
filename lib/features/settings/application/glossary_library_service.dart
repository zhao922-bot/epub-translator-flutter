import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../infrastructure/glossary_library_store.dart';
import '../infrastructure/glossary_files.dart';
export '../infrastructure/glossary_files.dart'
    show GlossaryFormat, ImportedGlossary;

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

final glossaryFilesProvider = Provider((ref) => const GlossaryFiles());
