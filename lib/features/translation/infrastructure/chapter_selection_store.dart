import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../../../shared/io/atomic_file_writer.dart';
import '../../../shared/platform/platform_utils.dart';
import '../domain/models/inspected_chapter.dart';

enum ChapterDraftStatus { none, restored, changed, saveFailed }

typedef ChapterDraft = ({ChapterDraftStatus status, Set<String>? selection});

/// Store only numeric indices plus hashes of the book, its location and the
/// ordered chapter paths. A position alone is never enough to restore a draft.
class ChapterSelectionStore {
  ChapterSelectionStore({this.fileProvider});
  final Future<File> Function()? fileProvider;
  static const _maxBooks = 32;
  static const _maxBytes = 1024 * 1024;
  static final _digest = RegExp(r'^[0-9a-f]{64}$');
  static const ChapterDraft _none = (
    status: ChapterDraftStatus.none,
    selection: null,
  );
  static const ChapterDraft _changed = (
    status: ChapterDraftStatus.changed,
    selection: null,
  );
  Future<void> _tail = Future.value();
  Future<void> get flushed => _tail;
  Future<File> _file() async => fileProvider != null
      ? await fileProvider!()
      : File(
          path.join(
            await PlatformUtils.appDocumentsDirectory(),
            'chapter_selections.json',
          ),
        );

  static String _hash(String text) =>
      sha256.convert(utf8.encode(text)).toString();
  static ({String book, String location, String chapters})? _key(
    List<InspectedChapter> chapters,
  ) {
    final source = chapters.firstOrNull?.sourceIdentity;
    if (source == null ||
        source.inputPath.isEmpty ||
        !_digest.hasMatch(source.sha256) ||
        chapters.any((c) => c.sourceIdentity?.sha256 != source.sha256)) {
      return null;
    }
    final normalized = path.normalize(path.absolute(source.inputPath));
    return (
      book: source.sha256,
      location: _hash(
        Platform.isWindows ? normalized.toLowerCase() : normalized,
      ),
      chapters: _hash(jsonEncode(chapters.map((c) => c.path).toList())),
    );
  }

  Future<List<Map<String, dynamic>>> _read(File file) async {
    if (!await file.exists() || await file.length() > _maxBytes) return [];
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is List) {
        return data.whereType<Map<String, dynamic>>().take(_maxBooks).toList();
      }
    } on FormatException {
      // A damaged optional preference must not prevent opening the book.
    }
    return [];
  }

  Future<ChapterDraft> lookup(List<InspectedChapter> chapters) async {
    final key = _key(chapters);
    if (key == null) return _none;
    try {
      await flushed;
      final list = await _read(await _file());
      final item = list.where((e) => e['book'] == key.book).firstOrNull;
      if (item == null) {
        return list.any((e) => e['location'] == key.location)
            ? _changed
            : _none;
      }
      final selected = item['selected'];
      if (item['chapters'] != key.chapters || selected is! List) {
        return _changed;
      }
      final paths = <String>{};
      for (final index in selected) {
        if (index is! int ||
            index < 0 ||
            index >= chapters.length ||
            !paths.add(chapters[index].path)) {
          return _changed;
        }
      }
      return (status: ChapterDraftStatus.restored, selection: paths);
    } catch (_) {
      return _none;
    }
  }

  Future<bool> remember(List<InspectedChapter> chapters, {bool reset = false}) {
    final key = _key(chapters);
    if (key == null) return Future.value(true);
    final indices = [
      for (final (i, ch) in chapters.indexed)
        if (ch.includeInTranslation) i,
    ];
    final saved = _tail.then((_) async {
      try {
        final file = await _file();
        final list = await _read(file);
        list.removeWhere(
          (e) => e['book'] == key.book || e['location'] == key.location,
        );
        if (!reset) {
          list.insert(0, {
            'book': key.book,
            'location': key.location,
            'chapters': key.chapters,
            'selected': indices,
          });
        }
        if (list.length > _maxBooks) list.removeLast();
        var json = jsonEncode(list);
        while (json.length > _maxBytes && list.length > 1) {
          list.removeLast();
          json = jsonEncode(list);
        }
        if (json.length > _maxBytes) return false;
        await file.parent.create(recursive: true);
        await writeFileAtomically(file, json);
        return true;
      } catch (_) {
        return false;
      }
    });
    _tail = saved.then((_) {});
    return saved;
  }
}
