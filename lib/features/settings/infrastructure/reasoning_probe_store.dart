import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../../../shared/io/atomic_file_writer.dart';
import '../../../shared/io/settings_file_lock.dart';
import '../../../shared/platform/platform_utils.dart';
import '../../translation/domain/models/chat_api_endpoint.dart';
import '../../translation/domain/models/translation_config.dart';
import '../application/reasoning_probe.dart';

/// Local history is independent of translation configuration, secrets and
/// cache identities. A result cannot change which parameters a model receives.
class ReasoningProbeStore {
  const ReasoningProbeStore({this.file});
  final File? file;
  static const limit = 64;

  static String _key(TranslationConfig config) {
    final uri = normalizedChatApiBaseUri(config.apiBaseUrl);
    return CustomReasoningParameters.routeKey(
      uri?.removeFragment().toString() ?? config.apiBaseUrl,
      config.model,
    );
  }

  Future<File> _file() async =>
      file ??
      File(
        path.join(
          await PlatformUtils.appDocumentsDirectory(),
          'reasoning_probes.json',
        ),
      );

  Future<Map<String, ProbeReport>> _read(File target) async {
    if (!await target.exists()) return {};
    if (await target.length() > 512 * 1024) throw const FormatException();
    final raw = jsonDecode(await target.readAsString());
    if (raw is! Map || raw['version'] != 1 || raw['reports'] is! Map) {
      throw const FormatException();
    }
    final entries = raw['reports'] as Map;
    if (entries.length > limit) throw const FormatException();
    final reports = <String, ProbeReport>{};
    for (final entry in entries.entries) {
      final id = entry.key;
      if (id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) continue;
      final report = ProbeReport.fromJson(entry.value);
      if (report != null) reports[id] = report;
    }
    return reports;
  }

  Future<ProbeReport?> load(TranslationConfig config) async {
    final target = await _file();
    if (!await target.exists()) return null;
    return withSettingsFileLock(
      target,
      () async => (await _read(target))[_key(config)],
    );
  }

  Future<void> save(TranslationConfig config, ProbeReport report) =>
      _write(_key(config), report);
  Future<void> clear(TranslationConfig config) => _write(_key(config), null);

  Future<void> _write(String key, ProbeReport? report) async {
    final target = await _file();
    await withSettingsFileLock(target, () async {
      final reports = await _read(target);
      if (report != null && reports[key]?.at.isAfter(report.at) == true) return;
      reports.remove(key);
      if (report != null) reports[key] = report;
      while (reports.length > limit) {
        reports.remove(reports.keys.first);
      }
      await writeFileAtomically(
        target,
        jsonEncode({
          'version': 1,
          'reports': reports.map((id, item) => MapEntry(id, item.toJson())),
        }),
      );
    });
  }
}
