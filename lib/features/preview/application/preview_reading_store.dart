import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../shared/io/atomic_file_writer.dart';
import '../../../shared/logging/app_logger.dart';
import '../../../shared/platform/platform_utils.dart';

enum ReadingMode { source, translation, bilingual }

typedef ReadingPosition = ({int chapter, int passage, int page});

final previewReadingProvider = ChangeNotifierProvider((ref) {
  Future<File> file() async => File(
    path.join(
      await PlatformUtils.appDocumentsDirectory(),
      'preview_reading.json',
    ),
  );
  return PreviewReadingStore(file: file);
});

/// Keeps only display options and numeric coordinates for recent books.
/// An unidentified book uses an in-memory position only.
class PreviewReadingStore extends ChangeNotifier {
  PreviewReadingStore({Future<File> Function()? file}) {
    ready = _load(file);
  }

  static const _limit = 64;
  static final _digest = RegExp(r'^[0-9a-f]{64}$');
  late final Future<void> ready;
  File? _file;
  Future<void>? _writing;
  bool _dirty = false;
  bool _disposed = false;
  final _positions = <String, ReadingPosition>{};
  ReadingMode? _mode;
  int? _fontSize;
  int? _lineHeight;

  ReadingMode get mode => _mode ?? ReadingMode.bilingual;
  int get fontSize => _fontSize ?? 16;
  // Tenths keep discrete steps exact when preferences are saved repeatedly.
  int get lineHeight => _lineHeight ?? 18;
  ReadingPosition position(String book) =>
      _positions[book] ?? (chapter: 0, passage: 0, page: 0);

  Future<void> remember(String book, ReadingPosition position) async {
    _positions.remove(book);
    _positions[book] = position;
    _trim();
    notifyListeners();
    if (_digest.hasMatch(book)) await _save();
  }

  Future<void> configure({
    ReadingMode? mode,
    int? fontSize,
    int? lineHeight,
  }) async {
    if (mode != null) _mode = mode;
    if (fontSize != null) _fontSize = fontSize.clamp(12, 28);
    if (lineHeight != null) _lineHeight = lineHeight.clamp(12, 24);
    notifyListeners();
    await _save();
  }

  void _trim() {
    while (_positions.length > _limit) {
      _positions.remove(_positions.keys.first);
    }
  }

  Future<void> _load(Future<File> Function()? file) async {
    if (file == null) return;
    try {
      final target = _file = await file();
      if (!await target.exists() || await target.length() > 32768) return;
      final data = jsonDecode(await target.readAsString());
      if (data is! Map<String, dynamic>) return;
      // Input received while the disk read was pending takes precedence.
      if (data['fontSize'] case int value) _fontSize ??= value.clamp(12, 28);
      if (data['lineHeight'] case int value) {
        _lineHeight ??= value.clamp(12, 24);
      }
      for (final mode in ReadingMode.values) {
        if (mode.name == data['mode']) _mode ??= mode;
      }
      if (data['positions'] case Map<String, dynamic> saved) {
        final pending = Map.of(_positions);
        _positions.clear();
        for (final entry in saved.entries) {
          if (!_digest.hasMatch(entry.key) || pending.containsKey(entry.key)) {
            continue;
          }
          if (entry.value case [int chapter, int passage, int page]) {
            if (chapter >= 0 && passage >= 0 && page >= 0) {
              _positions[entry.key] = (
                chapter: chapter,
                passage: passage,
                page: page,
              );
            }
          }
        }
        _positions.addAll(pending);
        _trim();
      }
      if (!_disposed) notifyListeners();
    } catch (error) {
      // Missing, corrupt or unavailable local preferences must not block reading.
      AppLogger.warn(
        'Failed to load preview reading preferences (${error.runtimeType}); using defaults.',
        tag: 'preview',
      );
    }
  }

  Future<void> _save() {
    // Coalesce slider ticks and rapid navigation while a write is in flight.
    _dirty = true;
    return _writing ??= _flush();
  }

  Future<void> _flush() async {
    try {
      await ready;
      while (_dirty) {
        _dirty = false;
        await _writeSnapshot();
      }
    } finally {
      _writing = null;
    }
  }

  Future<void> _writeSnapshot() async {
    final file = _file;
    if (file == null) return;
    try {
      await writeFileAtomically(
        file,
        jsonEncode({
          'mode': mode.name,
          'fontSize': fontSize,
          'lineHeight': lineHeight,
          'positions': {
            for (final entry in _positions.entries)
              if (_digest.hasMatch(entry.key))
                entry.key: [
                  entry.value.chapter,
                  entry.value.passage,
                  entry.value.page,
                ],
          },
        }),
      );
    } on FileSystemException catch (error) {
      // Read-only storage still allows changes for this session.
      AppLogger.warn(
        'Failed to save preview reading preferences (${error.runtimeType}); keeping in-memory state.',
        tag: 'preview',
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
