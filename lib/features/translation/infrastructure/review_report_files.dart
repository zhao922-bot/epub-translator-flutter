import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../shared/io/atomic_file_writer.dart';
import '../../../shared/io/output_file_lock.dart';

/// The path belongs to the opener. Never use a path supplied in JSON to
/// locate the companion file. MapView keeps it out of persisted choices.
final class OpenedReview extends MapView<String, dynamic> {
  OpenedReview(this.indexPath, super.map);
  final String indexPath;
}

/// Version 2 remains readable and is still used for small books. In version
/// 3, the JSON index is the commit point. Independently checksummed chapter
/// records live in an immutable, same-directory companion, in spine order.
abstract final class ReviewReportFiles {
  static const maxRecordBytes = 64 * 1024 * 1024;
  static const _inlineBytes = 8 * 1024 * 1024;
  static const _maxTotalBytes = 1536 * 1024 * 1024;
  static final _digestPattern = RegExp(r'^[0-9a-f]{64}$');

  static bool validDigest(Object? value) =>
      value is String && _digestPattern.hasMatch(value);

  static Future<void> writeInitial(
    File file,
    Map<String, dynamic> report,
  ) async {
    final path = file.path;
    // Reuse the book's commit lock. A stale report can appear during the
    // translation or while we prepare the snapshots on another isolate.
    const suffix = '.quality.json';
    final output = path.endsWith(suffix)
        ? File(path.substring(0, path.length - suffix.length))
        : file;
    await OutputFileLock.run(output, () async {
      Future<void> requireVacant(String name) async {
        if (await FileSystemEntity.type(name, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw FileSystemException('A review report already exists.', name);
        }
      }

      await requireVacant(path);
      await requireVacant('$path.bin');
      final prepared = await Isolate.run(() => _prepare(path, report));
      try {
        await requireVacant(path);
        await writeFileAtomically(file, prepared.json);
      } catch (_) {
        if (prepared.split) _discardUnpublished(File('$path.bin'));
        rethrow;
      }
    });
  }

  static void _discardUnpublished(File file) {
    try {
      file.deleteSync();
    } on FileSystemException {
      // An orphaned companion reserves its own edition name. Never reuse it.
    }
  }

  static Future<void> saveChoices(
    File file,
    Map<String, dynamic> report,
  ) async {
    final json = await Isolate.run(() => _encodeIndex(report));
    await writeFileAtomically(file, json);
  }

  static String _encodeIndex(Map<dynamic, dynamic> report) =>
      utf8.decode(_encode(report, maxRecordBytes, indent: '  '));

  static Uint8List _encode(
    Map<dynamic, dynamic> value,
    int limit, {
    String? indent,
  }) {
    final sink = _LimitedReviewBytes(limit);
    JsonUtf8Encoder(indent).startChunkedConversion(sink)
      ..add(value)
      ..close();
    return sink.bytes.takeBytes();
  }

  static ({String json, bool split}) _prepare(
    String path,
    Map<String, dynamic> report,
  ) {
    final rendering = report['rendering'] as Map;
    final snapshots = rendering['chapters'] as Map;
    var length = 0;
    for (final snapshot in snapshots.values.cast<Map<dynamic, dynamic>>()) {
      length += (snapshot['originalHtml'] as String).length;
      for (final text
          in (snapshot['translations'] as Map).values.cast<String>()) {
        length += text.length;
      }
      if (length >= _inlineBytes) break;
    }
    if (length < _inlineBytes) {
      try {
        return (
          json: utf8.decode(_encode(report, _inlineBytes, indent: '  ')),
          split: false,
        );
      } on _ReviewLimitExceeded {
        // Multibyte text and JSON escaping can grow beyond the inline limit.
      }
    }
    final file = File('$path.bin')..createSync(exclusive: true);
    try {
      final index = <String, dynamic>{};
      final handle = file.openSync(mode: FileMode.writeOnlyAppend);
      var offset = 0;
      try {
        for (final e in snapshots.entries) {
          final snapshot = e.value as Map;
          final bytes = _encode(snapshot, maxRecordBytes);
          if (bytes.length > _maxTotalBytes - offset) {
            throw const _ReviewLimitExceeded();
          }
          final hash = snapshot['baseHtmlSha256'];
          if (!validDigest(hash)) {
            throw const FormatException('Missing chapter identity.');
          }
          index[e.key as String] = {
            'offset': offset,
            'length': bytes.length,
            'sha256': sha256.convert(bytes).toString(),
            'baseHtmlSha256': hash,
            'blocks': (snapshot['translations'] as Map).length,
          };
          handle.writeFromSync(bytes);
          offset += bytes.length;
        }
        handle.flushSync();
      } finally {
        handle.closeSync();
      }
      final indexed = <String, dynamic>{
        ...report,
        'version': 3,
        'rendering': {...rendering, 'chapters': index},
      };
      validateIndex(path, index);
      return (json: _encodeIndex(indexed), split: true);
    } catch (_) {
      _discardUnpublished(file);
      rethrow;
    }
  }

  static void validateIndex(String path, Map<dynamic, dynamic> chapters) {
    var end = 0;
    if (chapters.isEmpty) throw const FormatException('Empty review index.');
    for (final entry in chapters.entries) {
      final item = entry.value;
      if (entry.key is! String ||
          item is! Map ||
          item['offset'] is! int ||
          item['offset'] != end ||
          item['length'] is! int ||
          item['blocks'] is! int ||
          (item['blocks'] as int) < 0 ||
          !validDigest(item['baseHtmlSha256']) ||
          !validDigest(item['sha256'])) {
        throw const FormatException('Invalid review index.');
      }
      final length = item['length'] as int;
      if (length <= 0 ||
          length > maxRecordBytes ||
          length > _maxTotalBytes - end) {
        throw const FormatException('Invalid review record length.');
      }
      end += length;
    }
    final file = File('$path.bin');
    if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        file.lengthSync() != end) {
      throw const FormatException('Missing or incomplete review chapter file.');
    }
  }

  /// Always run off the UI isolate. A chapter may change after opening the
  /// overview, so verify again at the point of use.
  static Map<dynamic, dynamic> readChapter(
    Map<dynamic, dynamic> report,
    Map<dynamic, dynamic> descriptor,
  ) {
    if (report['version'] != 3) return descriptor;
    if (report is! OpenedReview) {
      throw const FormatException('Open the review index first.');
    }
    final path = report.indexPath;
    final offset = descriptor['offset'], length = descriptor['length'];
    if (offset is! int ||
        offset < 0 ||
        length is! int ||
        length <= 0 ||
        length > maxRecordBytes ||
        offset > _maxTotalBytes - length ||
        FileSystemEntity.typeSync('$path.bin', followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FormatException('Invalid review chapter reference.');
    }
    final handle = File('$path.bin').openSync();
    try {
      handle.setPositionSync(offset);
      final bytes = handle.readSync(length);
      if (bytes.length != length ||
          sha256.convert(bytes).toString() != descriptor['sha256']) {
        throw const FormatException('Review chapter file changed.');
      }
      final snapshot = jsonDecode(utf8.decode(bytes));
      if (snapshot is! Map ||
          snapshot['baseHtmlSha256'] != descriptor['baseHtmlSha256'] ||
          snapshot['translations'] is! Map ||
          (snapshot['translations'] as Map).length != descriptor['blocks']) {
        throw const FormatException('Review chapter identity changed.');
      }
      return snapshot;
    } finally {
      handle.closeSync();
    }
  }
}

class _ReviewLimitExceeded extends FormatException {
  const _ReviewLimitExceeded() : super('Review record exceeds the size limit.');
}

class _LimitedReviewBytes implements Sink<List<int>> {
  _LimitedReviewBytes(this.limit);
  final int limit;
  final bytes = BytesBuilder(copy: false);
  @override
  void add(List<int> data) {
    if (data.length > limit - bytes.length) throw const _ReviewLimitExceeded();
    bytes.add(data);
  }

  @override
  void close() {}
}
