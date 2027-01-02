part of 'epub_chapter_translator.dart';

class _ChapterMemory {
  const _ChapterMemory({
    required this.title,
    required this.summary,
    this.path = '',
    this.continuityNotes = const <String>[],
    this.glossary = const <Map<String, String>>[],
  });

  factory _ChapterMemory.fromJson(
    Map<String, Object?> json, {
    bool trustedLocks = false,
  }) {
    return _ChapterMemory(
      title: _BookMemory._stringValue(json['title']),
      summary: _BookMemory._stringValue(json['summary']),
      path: _BookMemory._stringValue(json['path']),
      continuityNotes: _BookMemory._stringList(
        json['continuityNotes'],
        limit: _MemorySampling._memoryListLimit,
      ),
      glossary: _BookMemory._glossaryList(
        json['glossary'],
        trustedLocks: trustedLocks,
      ),
    );
  }

  final String title;
  final String summary;

  /// Source chapter path, recorded so a positional memory snapshot can tell
  /// which chapter an entry belongs to. Optional: older checkpoints omit it.
  final String path;
  final List<String> continuityNotes;
  final List<Map<String, String>> glossary;

  bool get isEmpty =>
      title.trim().isEmpty &&
      summary.trim().isEmpty &&
      continuityNotes.isEmpty &&
      glossary.isEmpty;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (title.trim().isNotEmpty) 'title': title.trim(),
      if (summary.trim().isNotEmpty) 'summary': summary.trim(),
      if (path.trim().isNotEmpty) 'path': path.trim(),
      'continuityNotes': continuityNotes,
      'glossary': glossary,
    };
  }
}
