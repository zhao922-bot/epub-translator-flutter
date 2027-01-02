import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../../../shared/io/atomic_file_writer.dart';
import '../../../shared/io/settings_file_lock.dart';
import '../../../shared/io/strip_bom.dart';
import '../../../shared/platform/platform_utils.dart';
import '../../translation/domain/models/translation_config.dart';
import '../application/api_profile.dart';
import 'settings_store.dart';

enum ApiProfileError {
  invalid,
  duplicate,
  changed,
  unavailable,
  reload,
  cleanup,
}

/// The index contains only random revision IDs. Each immutable secure record
/// binds the entire route, key and capabilities together. A missing record
/// never borrows a key from the current provider or another profile.
class ApiProfileStore {
  ApiProfileStore({
    this.indexFile,
    this.secrets = const NativeSettingsSecretStore(),
    this.writeIndex = writeFileAtomically,
    this.writeSettings = writeFileAtomically,
  });

  final File? indexFile;
  final VersionedSettingsSecretStore secrets;
  final Future<void> Function(File, String) writeIndex;
  final Future<void> Function(File, String) writeSettings;
  static const _timeout = Duration(seconds: 30);
  static final _validId = RegExp(r'^[a-f0-9]{32}$');
  static String _slot(String id) => 'epub_translator_profile_$id';

  Future<T> _locked<T>(Future<T> Function(File, List<String>) action) async {
    try {
      final file =
          indexFile ??
          File(
            path.join(
              await PlatformUtils.appDocumentsDirectory(),
              'api_profiles.json',
            ),
          );
      return await withSettingsFileLock(file, () async {
        final raw = await file.exists()
            ? jsonDecode(await file.readAsString())
            : <String>[];
        final ids = List<String>.from(raw as List);
        if (ids.any((id) => !_validId.hasMatch(id)) ||
            ids.toSet().length != ids.length) {
          throw ApiProfileError.unavailable;
        }
        return action(file, ids);
      });
    } on SettingsWriteConflict {
      rethrow;
    } on ApiProfileError {
      rethrow;
    } catch (_) {
      // Platform errors and decoding failures may contain credential material.
      throw ApiProfileError.unavailable;
    }
  }

  Future<({ApiProfile profile, String key})> _read(String id) async {
    final raw = await secrets.readCredential(_slot(id)).timeout(_timeout);
    if (raw == null) throw ApiProfileError.unavailable;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['revision'] != id) throw ApiProfileError.unavailable;
    final key = data['key'] as String;
    final fields = data['profile'] as Map<String, dynamic>;
    final config = TranslationConfig.fromJson(
      fields,
    ).copyWith(apiKey: key, customApiKey: key, deepseekApiKey: key);
    final profile = ApiProfile.capture(fields['name'] as String, config);
    if (profile == null ||
        key != key.trim() ||
        jsonEncode(profile.toJson()) != jsonEncode(fields)) {
      throw ApiProfileError.unavailable;
    }
    return (profile: profile, key: key);
  }

  // Bound platform calls and discard the actual key as each read completes.
  // Names and settings stay inside the encrypted revision, never in the index.
  Future<Map<String, ApiProfile?>> _profiles(List<String> ids) async {
    final result = <String, ApiProfile?>{for (final id in ids) id: null};
    var next = 0;
    Future<void> worker() async {
      while (next < ids.length) {
        final id = ids[next++];
        try {
          result[id] = (await _read(id)).profile;
        } catch (_) {
          // A damaged sibling can still be removed individually.
          result[id] = null;
        }
      }
    }

    await Future.wait(List.generate(min(4, ids.length), (_) => worker()));
    return result;
  }

  Future<Map<String, ApiProfile?>> list() =>
      _locked((_, ids) => _profiles(ids));

  Future<void> _remove(String id) async {
    try {
      await secrets.deleteCredential(_slot(id)).timeout(_timeout);
    } catch (_) {
      throw ApiProfileError.cleanup;
    }
  }

  Future<void> _discard(String slot) async {
    try {
      await secrets.deleteCredential(slot).timeout(_timeout);
    } catch (_) {
      /* Unreachable revision. */
    }
  }

  Future<String> save(
    String name,
    TranslationConfig config, {
    String? replace,
  }) => _locked((file, ids) async {
    final profile = ApiProfile.capture(name.trim(), config);
    if (profile == null) throw ApiProfileError.invalid;
    if (replace != null && !ids.contains(replace)) {
      throw ApiProfileError.changed;
    }
    final others = await _profiles(ids.where((id) => id != replace).toList());
    if (others.values.any(
      (entry) => entry?.name.toLowerCase() == profile.name.toLowerCase(),
    )) {
      throw ApiProfileError.duplicate;
    }
    final id = _revision();

    final value = jsonEncode({
      'revision': id,
      'key': config.apiKey.trim(),
      'profile': profile.toJson(),
    });
    final write = Future<void>.sync(
      () => secrets.writeCredential(_slot(id), value),
    );
    try {
      await write.timeout(_timeout);
      // Some unsupported backends silently ignore writes.
      if (await secrets.readCredential(_slot(id)).timeout(_timeout) != value) {
        throw ApiProfileError.unavailable;
      }
      if (replace == null) {
        ids.add(id);
      } else {
        ids[ids.indexOf(replace)] = id;
      }
      await writeIndex(file, jsonEncode(ids));
    } catch (_) {
      // A timeout does not cancel the native write. Only discard our own ID.
      unawaited(
        write.catchError((Object _) {}).then((_) => _discard(_slot(id))),
      );
      rethrow;
    }
    if (replace != null) await _remove(replace);
    return id;
  });

  Future<void> delete(String id) => _locked((file, ids) async {
    if (!ids.remove(id)) throw ApiProfileError.changed;
    await writeIndex(file, jsonEncode(ids));
    await _remove(id);
  });

  Future<TranslationConfig> resolve(
    String id,
    ApiProfile confirmed,
    TranslationConfig current,
  ) => _locked((_, ids) => _resolveLocked(ids, id, confirmed, current));

  Future<TranslationConfig> _resolveLocked(
    List<String> ids,
    String id,
    ApiProfile confirmed,
    TranslationConfig current,
  ) async {
    if (!ids.contains(id)) throw ApiProfileError.changed;
    final saved = await _read(id);
    if (saved.profile.name != confirmed.name ||
        !saved.profile.matches(confirmed)) {
      throw ApiProfileError.changed;
    }
    return saved.profile.applyTo(current, saved.key);
  }

  static String _revision() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  // SettingsStore's versioned credential format. Keep the active copies
  // independent of the profile so deleting a profile cannot break a run.
  static String _activeSlot(String slot, String version) =>
      'epub_translator_credential_${slot}_$version';
  static String _binding(String key) =>
      sha256.convert(utf8.encode(key.trim())).toString();

  /// SettingsStore.save can commit non-secret edits after a partial failure.
  /// For a switch, stage both credential versions first, then publish exactly
  /// one ordinary schema-2 settings snapshot under the same settings lock.
  Future<void> activate({
    required SettingsStore settings,
    required TranslationConfig current,
    required String id,
    required ApiProfile confirmed,
    required bool Function() canCommit,
  }) => _locked((_, ids) async {
    // Always lock the profile index before settings. A concurrent update or
    // delete cannot retire this confirmed revision while we stage the keys.
    final next = await _resolveLocked(ids, id, confirmed, current);
    final file =
        await settings.settingsFileProvider?.call() ??
        File(
          path.join(
            await PlatformUtils.appDocumentsDirectory(),
            'settings.json',
          ),
        );
    final target = confirmed.provider == ApiProviderSelection.custom
        ? SettingsSecretSlot.custom
        : SettingsSecretSlot.deepSeek;
    await withSettingsFileLock(file, () async {
      final exists = await file.exists();
      final data = exists
          ? jsonDecode(stripLeadingBom(await file.readAsString()))
                as Map<String, dynamic>
          : <String, dynamic>{};
      // Never reassign a legacy fallback while migration is incomplete.
      if (exists &&
          ((data['credentialSchemaVersion'] != 2 &&
                  !settings.legacyMigrationComplete) ||
              data.containsKey('apiKey') ||
              data.containsKey('customApiKey') ||
              data.containsKey('deepseekApiKey'))) {
        throw ApiProfileError.unavailable;
      }
      final disk = exists
          ? TranslationConfig.fromJson(data)
          : TranslationConfig.defaults();
      final normalizedCurrent = TranslationConfig.fromJson(current.toJson());
      if (disk.httpProxyAuthentication.isNotEmpty ||
          jsonEncode(disk.toJson()) != jsonEncode(normalizedCurrent.toJson())) {
        throw SettingsWriteConflict();
      }
      final versions = Map<String, String>.from(
        data['credentialVersions'] as Map? ?? const {},
      );
      final bindings = Map<String, String>.from(
        data['credentialBindings'] as Map? ?? const {},
      );
      if (settings.secretReadFailed(target) ||
          settings.secretReadFailed(SettingsSecretSlot.legacy)) {
        throw ApiProfileError.unavailable;
      }
      for (final slot in [
        SettingsSecretSlot.custom,
        SettingsSecretSlot.deepSeek,
      ]) {
        if (settings.secretReadFailed(slot)) continue;
        final key = slot == SettingsSecretSlot.custom
            ? current.customApiKey
            : current.deepseekApiKey;
        final diskBinding = bindings[slot.name];
        if (exists &&
            diskBinding != null &&
            !(key.isEmpty && settings.secretMissing(slot)) &&
            diskBinding != _binding(key)) {
          throw SettingsWriteConflict();
        }
        if (diskBinding == null ||
            (key.isEmpty && settings.secretMissing(slot))) {
          bindings[slot.name] = _binding(key);
        }
      }
      final obsolete = <String>[];
      final staged = <String>[];
      try {
        for (final slot in [SettingsSecretSlot.legacy.name, target.name]) {
          if (!canCommit()) throw ApiProfileError.changed;
          final old = versions[slot];
          if (old != null && _validId.hasMatch(old)) {
            obsolete.add(_activeSlot(slot, old));
          }
          final version = versions[slot] = _revision();
          final name = _activeSlot(slot, version);
          final write = secrets.writeCredential(name, next.apiKey);
          try {
            await write.timeout(_timeout);
          } catch (_) {
            unawaited(
              write.catchError((Object _) {}).then((_) => _discard(name)),
            );
            rethrow;
          }
          staged.add(name);
          if (await secrets.readCredential(name).timeout(_timeout) !=
              next.apiKey) {
            throw ApiProfileError.unavailable;
          }
        }
        bindings[target.name] = _binding(next.apiKey);
        final updated = next.toJson();
        // copyWith(null) would retain the previous model's custom field.
        if (target == SettingsSecretSlot.custom &&
            confirmed.parameters == null) {
          updated.remove('customReasoning');
        }
        updated.addAll({
          'credentialSchemaVersion': 2,
          'credentialVersions': versions,
          'credentialBindings': bindings,
          'settingsRevision': (data['settingsRevision'] as int? ?? 0) + 1,
        });
        if (!canCommit()) throw ApiProfileError.changed;
        await writeSettings(
          file,
          const JsonEncoder.withIndent('  ').convert(updated),
        );
      } catch (_) {
        for (final slot in staged) {
          unawaited(_discard(slot));
        }
        rethrow;
      }
      for (final slot in obsolete) {
        unawaited(_discard(slot));
      }
      settings.discardRetiredUnversionedLegacySlots(const [
        SettingsSecretSlot.legacy,
        SettingsSecretSlot.custom,
        SettingsSecretSlot.deepSeek,
      ]);
    });
  });
}
