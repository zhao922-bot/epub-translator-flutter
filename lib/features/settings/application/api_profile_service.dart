import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../translation/infrastructure/epub/translation_api_client.dart';
import '../infrastructure/api_profile_store.dart';

export '../../translation/infrastructure/epub/translation_api_client.dart'
    show ProxySettingError;
export '../infrastructure/api_profile_store.dart'
    show ApiProfileError, ApiProfileStore;
export '../infrastructure/settings_store.dart' show SettingsSecretSlot;

final apiProfileStoreProvider = Provider((ref) => ApiProfileStore());

ProxySettingError? validateProxySetting(String value) =>
    TranslationApiClient.validateProxySetting(value);
