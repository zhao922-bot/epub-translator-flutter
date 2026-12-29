import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../shared/platform/platform_utils.dart';
import '../infrastructure/translation_cache_store.dart';

final translationCacheStoreProvider = Provider<TranslationCacheStore>(
  (ref) => TranslationCacheStore(
    resolveCacheRoot: () async => Directory(
      path.join(
        await PlatformUtils.appDocumentsDirectory(),
        'translation_cache',
      ),
    ),
  ),
);
