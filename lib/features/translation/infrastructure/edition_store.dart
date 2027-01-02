import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../../../shared/io/atomic_file_writer.dart';
import '../../../shared/io/file_fingerprint.dart';
import '../../../shared/platform/native_platform_bridge.dart';
import '../domain/models/translation_job.dart';
import 'epub/epub_repacker.dart';
import 'epub_isolate_worker.dart';

enum EditionStatus { present, missing, changed, unavailable, unverified }

/// A snapshot of an export. No book contents, job configuration or review
/// choices are copied to the catalogue. Legacy entries exist only in memory.
class Edition {
  const Edition._({
    required this.sourcePath,
    required this.outputPath,
    this.created,
    this.bilingual,
    this.language,
    this.localExport = false,
    this.accepted = 0,
    this.edited = 0,
    this.reviewed = 0,
    this.fingerprint,
    this.size,
    this.modified,
  });

  final String sourcePath, outputPath;
  final DateTime? created;
  final bool? bilingual;
  final String? language, fingerprint;
  final bool localExport;
  final int accepted, edited, reviewed;
  final int? size, modified;

  String get sourceKey => _key(sourcePath);
  bool get legacy => fingerprint == null;

  TranslationJob? reviewJob(Iterable<TranslationJob> history) {
    final input = sourceKey;
    final output = _key(outputPath);
    return history
        .where(
          (job) =>
              job.hasExportableEpub &&
              job.qualityReportPath?.isNotEmpty == true &&
              _key(job.outputPath) == output &&
              _key(job.inputPath) == input &&
              (job.outputSha256 == null || job.outputSha256 == fingerprint),
        )
        .firstOrNull;
  }

  Map<String, Object?> _toJson() => {
    'version': 1,
    'source': sourcePath,
    'output': outputPath,
    'created': created!.microsecondsSinceEpoch,
    'bilingual': bilingual,
    'language': language,
    'localExport': localExport,
    'accepted': accepted,
    'edited': edited,
    'reviewed': reviewed,
    'sha256': fingerprint,
    'size': size,
    'modified': modified,
  };

  static Edition? _parse(Object? value) {
    if (value case {
      'version': 1,
      'source': String source,
      'output': String output,
      'created': int created,
      'bilingual': bool bilingual,
      'language': String? language,
      'localExport': bool local,
      'accepted': int accepted,
      'edited': int edited,
      'reviewed': int reviewed,
      'sha256': String digest,
      'size': int size,
      'modified': int modified,
    }) {
      if (!_epub(source) ||
          !_epub(output) ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) ||
          (language != null && !_tag.hasMatch(language)) ||
          created <= 0 ||
          created > 8640000000000000000 ||
          size <= 0 ||
          accepted < 0 ||
          edited < 0 ||
          reviewed < 0) {
        return null;
      }
      return Edition._(
        sourcePath: source,
        outputPath: output,
        created: DateTime.fromMicrosecondsSinceEpoch(created),
        bilingual: bilingual,
        language: language,
        localExport: local,
        accepted: accepted,
        edited: edited,
        reviewed: reviewed,
        fingerprint: digest,
        size: size,
        modified: modified,
      );
    }
    return null;
  }

  /// A cheap first pass avoids reading every EPUB (possibly on a slow or
  /// offline drive) just to display a list. Always verify bytes before opening.
  Future<EditionStatus> status({bool verify = false}) async {
    try {
      final file = File(outputPath);
      final type = await FileSystemEntity.type(outputPath, followLinks: false);
      if (type == FileSystemEntityType.notFound) return EditionStatus.missing;
      if (type != FileSystemEntityType.file) return EditionStatus.unavailable;
      final stat = await file.stat();
      if (size != null && size != stat.size) return EditionStatus.changed;
      if (legacy) {
        if (verify) {
          // The old history has no digest. Check the EPUB package before
          // offering the current file, without claiming it is the old version.
          await EpubIsolateWorker.loadInspectionSnapshot(
            outputPath,
            selectEntries: (_, _) => <String>{},
          );
        }
        return EditionStatus.unverified;
      }
      if (verify || modified != stat.modified.microsecondsSinceEpoch) {
        if (await _digest(outputPath) != fingerprint) {
          return EditionStatus.changed;
        }
      }
      return EditionStatus.present;
    } catch (_) {
      return EditionStatus.unavailable;
    }
  }
}

final _tag = RegExp(r'^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8}){0,2}$');

String _key(String file) => Platform.isWindows
    ? path.normalize(file).toLowerCase()
    : path.normalize(file);

/// Detects Windows alternate data streams while allowing drive colons in
/// standard (`C:\...`) and extended-length (`\\?\C:\...`, `\\.\C:\...`) paths.
bool hasWindowsAlternateDataStream(String file) {
  final lower = file.toLowerCase();
  if (lower.startsWith(r'\\?\unc\') || lower.startsWith(r'\\.\unc\')) {
    return file.substring(8).contains(':');
  }
  if (file.startsWith(r'\\?\') || file.startsWith(r'\\.\')) {
    final rest = file.substring(4);
    if (rest.length >= 2 && rest[1] == ':') {
      return rest.substring(2).contains(':');
    }
    return rest.contains(':');
  }
  if (file.length >= 2 && file[1] == ':') {
    return file.substring(2).contains(':');
  }
  return file.contains(':');
}

bool _epub(String file) =>
    path.isAbsolute(file) &&
    !file.contains('\x00') &&
    path.extension(file).toLowerCase() == '.epub' &&
    (!Platform.isWindows || !hasWindowsAlternateDataStream(file));

Future<String> _digest(String file) =>
    Isolate.run(() => FileFingerprint.digestFile(File(file)));

/// One atomic metadata file per export permits independent app instances to
/// record exports concurrently. No read-modify-write of a shared list.
class EditionStore {
  const EditionStore({this.directory});
  final Directory? directory;

  Future<Directory> _directory() async {
    if (directory != null) return directory!;
    final root = await NativePlatformBridge.appDocumentsDirectory();
    if (root == null ||
        !path.isAbsolute(root) ||
        path.equals(root, Directory.current.path)) {
      throw const FileSystemException('No private app directory');
    }
    return Directory(path.join(root, 'editions'));
  }

  /// New jobs bind actions to the exact bytes. Legacy history has no digest.
  static Future<bool> matchesOutput(TranslationJob job) async {
    final expected = job.outputSha256;
    if (expected == null) return true;
    if (expected.isEmpty) return false;
    try {
      return await FileSystemEntity.type(job.outputPath, followLinks: false) ==
              FileSystemEntityType.file &&
          await _digest(job.outputPath) == expected;
    } on FileSystemException {
      return false;
    }
  }

  Future<bool> recordTranslation(
    TranslationJob job, {
    required bool bilingual,
    required String targetLanguage,
  }) async {
    if (!job.hasExportableEpub) return false;
    return _record(
      sourcePath: job.inputPath,
      outputPath: job.outputPath,
      expectedDigest: job.outputSha256,
      bilingual: bilingual,
      targetLanguage: targetLanguage,
    );
  }

  Future<bool> recordReview({
    required String baseOutputPath,
    required String baseFingerprint,
    required String outputPath,
    required bool bilingual,
    required String targetLanguage,
    required int accepted,
    required int edited,
    required int reviewed,
    String? sourcePath,
  }) async {
    try {
      // Resolve by baseline bytes as well as path. A new translation can
      // overwrite that same path and belong to a different source book.
      final original = (await load())
          .where(
            (e) =>
                !e.localExport &&
                _key(e.outputPath) == _key(baseOutputPath) &&
                e.fingerprint == baseFingerprint,
          )
          .firstOrNull;
      return await _record(
        sourcePath: original?.sourcePath ?? sourcePath ?? baseOutputPath,
        outputPath: outputPath,
        bilingual: bilingual,
        targetLanguage: targetLanguage,
        localExport: true,
        accepted: accepted,
        edited: edited,
        reviewed: reviewed,
      );
    } catch (_) {
      return false;
    }
  }

  Future<bool> _record({
    required String sourcePath,
    required String outputPath,
    required bool bilingual,
    required String targetLanguage,
    String? expectedDigest,
    bool localExport = false,
    int accepted = 0,
    int edited = 0,
    int reviewed = 0,
  }) async {
    try {
      if (!_epub(sourcePath) ||
          !_epub(outputPath) ||
          await FileSystemEntity.type(outputPath, followLinks: false) !=
              FileSystemEntityType.file) {
        return false;
      }
      final file = File(outputPath);
      final before = await file.stat();
      final fingerprint = await _digest(outputPath);
      if (expectedDigest != null && fingerprint != expectedDigest) return false;
      final after = await file.stat();
      if (before.size <= 0 ||
          before.size != after.size ||
          before.modified != after.modified) {
        return false;
      }
      final tag = EpubRepacker.languageTagForTarget(targetLanguage);
      final edition = Edition._(
        sourcePath: sourcePath,
        outputPath: outputPath,
        created: DateTime.now(),
        bilingual: bilingual,
        language: tag != null && _tag.hasMatch(tag) ? tag : null,
        localExport: localExport,
        accepted: accepted,
        edited: edited,
        reviewed: reviewed,
        fingerprint: fingerprint,
        size: after.size,
        modified: after.modified.microsecondsSinceEpoch,
      );
      final dir = await _directory();
      await dir.create(recursive: true);
      final json = jsonEncode(edition._toJson());
      final key = sha256.convert(utf8.encode(json));
      await writeFileAtomically(File(path.join(dir.path, '$key.json')), json);
      return true;
    } catch (_) {
      // The EPUB has already been exported. Never turn a catalogue failure
      // into a failed translation or encourage an expensive retry.
      return false;
    }
  }

  /// The review page can retain the last export path across restarts, including
  /// reports created before the catalogue existed. Verify it there too.
  Future<EditionStatus> verifyReview(String outputPath) async {
    if (!_epub(outputPath)) return EditionStatus.unavailable;
    Edition? entry;
    try {
      entry = (await load())
          .where((e) => e.localExport && _key(e.outputPath) == _key(outputPath))
          .firstOrNull;
    } on FileSystemException {
      // Keep the already exported book accessible if the catalogue is offline.
    }
    final current =
        entry ?? Edition._(sourcePath: outputPath, outputPath: outputPath);
    return current.status(verify: true);
  }

  // A hidden marker is scoped to one immutable record. Keep the original
  // fingerprint for verification if the user restores the file later.
  static String _marker(Edition item) {
    final key = item.legacy
        ? jsonEncode([item.sourcePath, item.outputPath])
        : jsonEncode(item._toJson());
    return '${sha256.convert(utf8.encode(key))}.hidden';
  }

  Future<int> removeMissing(Iterable<Edition> candidates) async {
    final dir = await _directory();
    var changed = 0;
    for (final item in candidates) {
      if (await item.status() != EditionStatus.missing) continue;
      // A detached volume or inaccessible directory is not a deleted book.
      if (!await File(item.outputPath).parent.exists()) continue;
      await dir.create(recursive: true);
      final marker = File(path.join(dir.path, _marker(item)));
      if (await marker.exists()) continue;
      if (await item.status() != EditionStatus.missing) continue;
      await writeFileAtomically(marker, '1');
      changed++;
    }
    return changed;
  }

  // Private catalogue files are immutable and content-addressed. Cache only
  // validated records and stat each one so other processes remain visible.
  static final _cache =
      <String, ({int size, DateTime stamp, DateTime changed, Edition value})>{};

  static Future<Edition?> _read(File file) async {
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file || stat.size > 512 * 1024) {
        return null;
      }
      final cached = _cache[file.path];
      if (cached != null &&
          cached.size == stat.size &&
          cached.stamp == stat.modified &&
          cached.changed == stat.changed) {
        return cached.value;
      }
      final text = await file.readAsString();
      final value = Edition._parse(jsonDecode(text));
      if (value == null ||
          path.basename(file.path) !=
              '${sha256.convert(utf8.encode(text))}.json') {
        return null;
      }
      if (_cache.length >= 512) _cache.remove(_cache.keys.first);
      _cache[file.path] = (
        size: stat.size,
        stamp: stat.modified,
        changed: stat.changed,
        value: value,
      );
      return value;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  Future<List<Edition>> load([
    Iterable<TranslationJob> history = const [],
  ]) async {
    final records = <Edition>[];
    final dir = await _directory();
    final hidden = <String>{};
    if (await dir.exists()) {
      final batch = <Future<Edition?>>[];
      Future<void> flush() async {
        records.addAll((await Future.wait(batch)).whereType<Edition>());
        batch.clear();
      }

      await for (final file in dir.list(followLinks: false)) {
        if (file is! File) continue;
        if (file.path.endsWith('.hidden')) hidden.add(path.basename(file.path));
        if (!file.path.endsWith('.json')) continue;
        batch.add(_read(file));
        if (batch.length == 8) await flush();
      }
      await flush();
    }
    records.sort((a, b) => b.created!.compareTo(a.created!));
    final seen = records.map((e) => _key(e.outputPath)).toSet();
    for (final job in history) {
      if (job.hasExportableEpub &&
          _epub(job.inputPath) &&
          _epub(job.outputPath) &&
          seen.add(_key(job.outputPath))) {
        records.add(
          Edition._(sourcePath: job.inputPath, outputPath: job.outputPath),
        );
      }
    }
    if (hidden.isNotEmpty) {
      final missing = <Edition>{};
      final pending = <Future<void>>[];
      Future<void> checkHidden(Edition record) async {
        // Only absence matters here. Do not rehash large restored EPUBs
        // while listing the catalogue.
        if (await FileSystemEntity.type(
              record.outputPath,
              followLinks: false,
            ) ==
            FileSystemEntityType.notFound) {
          missing.add(record);
        }
      }

      for (final item in records) {
        if (!hidden.contains(_marker(item))) continue;
        pending.add(checkHidden(item));
        if (pending.length == 8) {
          await Future.wait(pending);
          pending.clear();
        }
      }
      await Future.wait(pending);
      records.removeWhere(missing.contains);
    }
    return records;
  }
}
