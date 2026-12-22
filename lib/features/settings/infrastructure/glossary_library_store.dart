import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as path;

import '../../../shared/io/atomic_file_writer.dart';
import '../../../shared/io/settings_file_lock.dart';
import '../../../shared/io/strip_bom.dart';
import '../../../shared/platform/platform_utils.dart';
import '../../translation/infrastructure/epub/translation_batch_planner.dart';

enum GlossaryLibraryError { invalid, duplicate, notFound, unavailable }

enum GlossaryMergeMode { replace, mergeKeepCurrent, mergePreferIncoming }

class GlossaryConflict {
  const GlossaryConflict({
    required this.source,
    required this.currentTarget,
    required this.incomingTarget,
  });

  final String source;
  final String currentTarget;
  final String incomingTarget;
}

class GlossaryMergePreview {
  const GlossaryMergePreview({
    required this.addedEntries,
    required this.unchangedEntries,
    required this.conflicts,
    required this.addedNotes,
  });

  final int addedEntries;
  final int unchangedEntries;
  final List<GlossaryConflict> conflicts;
  final int addedNotes;
}

class GlossaryLibrary {
  const GlossaryLibrary({
    required this.id,
    required this.name,
    required this.content,
    required this.updatedAtMs,
  });

  final String id;
  final String name;
  final String content;
  final int updatedAtMs;

  static final _validId = RegExp(r'^[a-f0-9]{32}$');
  static final _controlChars = RegExp(r'[\x00-\x1f\x7f]');

  static bool validName(String value) {
    final trimmed = value.trim();
    return trimmed.isNotEmpty &&
        trimmed.length <= 64 &&
        !_controlChars.hasMatch(trimmed);
  }

  static bool validContent(String value) {
    final trimmed = value.trim();
    return trimmed.isNotEmpty &&
        trimmed.length <= GlossaryLibraryStore.maxContentLength;
  }

  int get entryCount => parseLockedGlossary(content).entries.length;
  int get noteCount => parseLockedGlossary(content).notes.length;

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'content': content,
    'updatedAtMs': updatedAtMs,
  };

  factory GlossaryLibrary.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final content = json['content'];
    final updatedAtMs = json['updatedAtMs'];
    if (id is! String ||
        !_validId.hasMatch(id) ||
        name is! String ||
        !validName(name) ||
        content is! String ||
        !validContent(content) ||
        updatedAtMs is! int ||
        updatedAtMs < 0) {
      throw const FormatException('Invalid glossary library entry.');
    }
    return GlossaryLibrary(
      id: id,
      name: name.trim(),
      content: content.trim(),
      updatedAtMs: updatedAtMs,
    );
  }
}

final _glossaryApostrophe = RegExp(r'[‘’ʼ＇]');
final _glossaryHyphen = RegExp(r'[‐‑‒–—−]');
final _glossaryWhitespace = RegExp(r'\s+');
final _glossarySpaceOrHyphen = RegExp(
  r'(?<=[\p{L}\p{M}\p{N}])[- ]+(?=[\p{L}\p{N}])',
  unicode: true,
);

String _normalizeGlossaryKey(String value) => value
    .replaceAll('\u00ad', '')
    .replaceAll(_glossaryApostrophe, "'")
    .replaceAll(_glossaryHyphen, '-')
    .replaceAll(_glossaryWhitespace, ' ')
    .trim()
    .toLowerCase()
    .replaceAll(_glossarySpaceOrHyphen, ' ');

Set<String> _entryKeys(String source) => {
  for (final variant in expandLockedGlossaryVariants(source))
    if (_normalizeGlossaryKey(variant) case final key when key.isNotEmpty) key,
};

GlossaryMergePreview analyzeGlossaryMerge({
  required String current,
  required String incoming,
}) {
  final currentParsed = parseLockedGlossary(current);
  final incomingParsed = parseLockedGlossary(incoming);
  final currentByKey = <String, ({String source, String target})>{};
  for (final entry in currentParsed.entries) {
    for (final key in _entryKeys(entry.source)) {
      currentByKey[key] = entry;
    }
  }

  var addedEntries = 0;
  var unchangedEntries = 0;
  final conflicts = <GlossaryConflict>[];
  for (final entry in incomingParsed.entries) {
    final matched = <({String source, String target})>[];
    final seenTargets = <String>{};
    for (final key in _entryKeys(entry.source)) {
      final existing = currentByKey[key];
      if (existing != null && seenTargets.add(existing.target)) {
        matched.add(existing);
      }
    }
    if (matched.isEmpty) {
      addedEntries++;
    } else if (matched.every((item) => item.target == entry.target)) {
      unchangedEntries++;
    } else {
      final conflicting = matched.firstWhere(
        (item) => item.target != entry.target,
      );
      conflicts.add(
        GlossaryConflict(
          source: entry.source,
          currentTarget: conflicting.target,
          incomingTarget: entry.target,
        ),
      );
    }
  }

  final currentNotes = currentParsed.notes.toSet();
  final addedNotes = incomingParsed.notes
      .where((note) => !currentNotes.contains(note))
      .length;
  return GlossaryMergePreview(
    addedEntries: addedEntries,
    unchangedEntries: unchangedEntries,
    conflicts: List<GlossaryConflict>.unmodifiable(conflicts),
    addedNotes: addedNotes,
  );
}

String mergeLockedGlossary({
  required String current,
  required String incoming,
  required GlossaryMergeMode mode,
}) {
  final trimmedIncoming = incoming.trim();
  if (mode == GlossaryMergeMode.replace || current.trim().isEmpty) {
    return trimmedIncoming;
  }

  final currentParsed = parseLockedGlossary(current);
  final incomingParsed = parseLockedGlossary(trimmedIncoming);
  final currentKeys = <String>{};
  for (final entry in currentParsed.entries) {
    currentKeys.addAll(_entryKeys(entry.source));
  }
  final currentNotes = currentParsed.notes.toSet();

  if (mode == GlossaryMergeMode.mergeKeepCurrent) {
    final lines = <String>[
      for (final raw in const LineSplitter().convert(current))
        if (raw.trim().isNotEmpty) raw.trim(),
    ];
    for (final entry in incomingParsed.entries) {
      final keys = _entryKeys(entry.source);
      if (keys.any(currentKeys.contains)) continue;
      lines.add('${entry.source} => ${entry.target}');
      currentKeys.addAll(keys);
    }
    for (final note in incomingParsed.notes) {
      if (currentNotes.add(note)) lines.add(note);
    }
    return lines.join('\n');
  }

  // mergePreferIncoming: keep non-conflicting current lines and all notes,
  // drop only current entries whose variant key collides with an incoming
  // entry that specifies a different target, then append new/overriding
  // incoming entries and new incoming notes.
  final incomingByKey = <String, ({String source, String target})>{};
  for (final entry in incomingParsed.entries) {
    for (final key in _entryKeys(entry.source)) {
      incomingByKey[key] = entry;
    }
  }

  final lines = <String>[];
  final keptCurrentKeys = <String>{};
  for (final raw in const LineSplitter().convert(current)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final parsedLine = parseLockedGlossary(line);
    if (parsedLine.entries.isEmpty) {
      lines.add(line);
      continue;
    }
    final entry = parsedLine.entries.single;
    final keys = _entryKeys(entry.source);
    final overridden = keys.any((key) {
      final incomingEntry = incomingByKey[key];
      return incomingEntry != null && incomingEntry.target != entry.target;
    });
    if (overridden) continue;
    lines.add(line);
    keptCurrentKeys.addAll(keys);
  }

  final keptCurrentTargetByKey = <String, String>{};
  for (final line in lines) {
    final parsedLine = parseLockedGlossary(line);
    if (parsedLine.entries.isEmpty) continue;
    final entry = parsedLine.entries.single;
    for (final key in _entryKeys(entry.source)) {
      keptCurrentTargetByKey[key] = entry.target;
    }
  }

  for (final entry in incomingParsed.entries) {
    final keys = _entryKeys(entry.source);
    final alreadyIdentical =
        keys.isNotEmpty &&
        keys.every((key) => keptCurrentTargetByKey[key] == entry.target);
    if (alreadyIdentical) continue;
    lines.add('${entry.source} => ${entry.target}');
    for (final key in keys) {
      keptCurrentTargetByKey[key] = entry.target;
    }
  }
  for (final note in incomingParsed.notes) {
    if (currentNotes.add(note)) lines.add(note);
  }
  return lines.join('\n');
}

class GlossaryLibraryStore {
  GlossaryLibraryStore({this.file, this.writeFile = writeFileAtomically});

  final File? file;
  final Future<void> Function(File, String) writeFile;

  static const int schemaVersion = 1;
  static const int maxLibraries = 100;
  static const int maxContentLength = 100000;

  Future<File> _resolveFile() async =>
      file ??
      File(
        path.join(
          await PlatformUtils.appDocumentsDirectory(),
          'glossary_libraries.json',
        ),
      );

  Future<T> _locked<T>(
    Future<T> Function(File target, List<GlossaryLibrary> libraries) action,
  ) async {
    try {
      final target = await _resolveFile();
      return await withSettingsFileLock(target, () async {
        final libraries = await _readUnlocked(target);
        return action(target, libraries);
      });
    } on GlossaryLibraryError {
      rethrow;
    } catch (_) {
      throw GlossaryLibraryError.unavailable;
    }
  }

  Future<List<GlossaryLibrary>> _readUnlocked(File target) async {
    if (!await target.exists()) return <GlossaryLibrary>[];
    final decoded = jsonDecode(stripLeadingBom(await target.readAsString()));
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] != schemaVersion ||
        decoded['libraries'] is! List) {
      throw GlossaryLibraryError.unavailable;
    }
    final rawList = decoded['libraries'] as List;
    final seenIds = <String>{};
    final libraries = <GlossaryLibrary>[];
    for (final item in rawList) {
      if (item is! Map<String, dynamic>) {
        throw GlossaryLibraryError.unavailable;
      }
      final entry = GlossaryLibrary.fromJson(item);
      if (!seenIds.add(entry.id)) {
        throw GlossaryLibraryError.unavailable;
      }
      libraries.add(entry);
    }
    return libraries;
  }

  Future<void> _writeUnlocked(
    File target,
    List<GlossaryLibrary> libraries,
  ) async {
    final payload = const JsonEncoder.withIndent('  ').convert({
      'version': schemaVersion,
      'libraries': [for (final item in libraries) item.toJson()],
    });
    await writeFile(target, payload);
  }

  List<GlossaryLibrary> _sorted(List<GlossaryLibrary> libraries) {
    final copy = List<GlossaryLibrary>.of(libraries);
    copy.sort((a, b) {
      final byTime = b.updatedAtMs.compareTo(a.updatedAtMs);
      if (byTime != 0) return byTime;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return List<GlossaryLibrary>.unmodifiable(copy);
  }

  Future<List<GlossaryLibrary>> list() =>
      _locked((_, libraries) async => _sorted(libraries));

  Future<GlossaryLibrary> save({
    required String name,
    required String content,
    String? id,
  }) => _locked((target, libraries) async {
    if (!GlossaryLibrary.validName(name) ||
        !GlossaryLibrary.validContent(content)) {
      throw GlossaryLibraryError.invalid;
    }
    final trimmedName = name.trim();
    final trimmedContent = content.trim();
    final lowerName = trimmedName.toLowerCase();
    for (final existing in libraries) {
      if (existing.id == id) continue;
      if (existing.name.toLowerCase() == lowerName) {
        throw GlossaryLibraryError.duplicate;
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (id != null) {
      final index = libraries.indexWhere((item) => item.id == id);
      if (index < 0) throw GlossaryLibraryError.notFound;
      final updated = GlossaryLibrary(
        id: id,
        name: trimmedName,
        content: trimmedContent,
        updatedAtMs: now,
      );
      libraries[index] = updated;
      await _writeUnlocked(target, libraries);
      return updated;
    }
    if (libraries.length >= maxLibraries) {
      throw GlossaryLibraryError.invalid;
    }
    final created = GlossaryLibrary(
      id: _newId(),
      name: trimmedName,
      content: trimmedContent,
      updatedAtMs: now,
    );
    libraries.add(created);
    await _writeUnlocked(target, libraries);
    return created;
  });

  Future<void> delete(String id) => _locked((target, libraries) async {
    final before = libraries.length;
    libraries.removeWhere((item) => item.id == id);
    if (libraries.length == before) throw GlossaryLibraryError.notFound;
    await _writeUnlocked(target, libraries);
  });

  static String _newId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}
