class JobResumeState {
  const JobResumeState({
    required this.jobKey,
    required this.inputFingerprint,
    required this.inputPath,
    required this.outputPath,
    required this.status,
    required this.completedFiles,
    required this.totalFiles,
    required this.completedBlocks,
    required this.totalBlocks,
    required this.cachedBlocks,
    required this.resumedBlocks,
    required this.currentChapter,
    required this.updatedAtIso8601,
  });

  final String jobKey;
  final String inputFingerprint;
  final String inputPath;
  final String outputPath;
  final String status;
  final int completedFiles;
  final int totalFiles;
  final int completedBlocks;
  final int totalBlocks;
  final int cachedBlocks;
  final int resumedBlocks;
  final String currentChapter;
  final String updatedAtIso8601;

  /// Only a compatible, internally consistent checkpoint can supply a hint.
  /// The block cache is still verified independently before anything is reused.
  bool matchesRun({
    required String key,
    required String fingerprint,
    required int files,
    required int blocks,
  }) =>
      jobKey == key &&
      inputFingerprint == fingerprint &&
      totalFiles == files &&
      totalBlocks == blocks &&
      completedFiles <= files &&
      completedBlocks <= blocks &&
      cachedBlocks <= completedBlocks &&
      resumedBlocks <= cachedBlocks;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'version': 1,
      'jobKey': jobKey,
      'inputFingerprint': inputFingerprint,
      'inputPath': inputPath,
      'outputPath': outputPath,
      'status': status,
      'completedFiles': completedFiles,
      'totalFiles': totalFiles,
      'completedBlocks': completedBlocks,
      'totalBlocks': totalBlocks,
      'cachedBlocks': cachedBlocks,
      'resumedBlocks': resumedBlocks,
      'currentChapter': currentChapter,
      'updatedAtIso8601': updatedAtIso8601,
    };
  }

  factory JobResumeState.fromJson(Map<String, dynamic> json) {
    final Object? version = json['version'];
    if (version != null && version != 1) {
      // Unknown schema: fail loudly so the caller falls back to scanning the
      // block caches instead of silently resuming from misparsed data.
      throw FormatException('Unsupported JobResumeState version: $version');
    }
    return JobResumeState(
      jobKey: _readString(json['jobKey']),
      inputFingerprint: _readString(json['inputFingerprint']),
      inputPath: _readString(json['inputPath']),
      outputPath: _readString(json['outputPath']),
      status: _readString(json['status'], fallback: 'running'),
      completedFiles: _readNonNegativeInt(json['completedFiles']),
      totalFiles: _readNonNegativeInt(json['totalFiles']),
      completedBlocks: _readNonNegativeInt(json['completedBlocks']),
      totalBlocks: _readNonNegativeInt(json['totalBlocks']),
      cachedBlocks: _readNonNegativeInt(json['cachedBlocks']),
      resumedBlocks: _readNonNegativeInt(json['resumedBlocks']),
      currentChapter: _readString(json['currentChapter']),
      updatedAtIso8601: _readString(json['updatedAtIso8601']),
    );
  }

  static String _readString(Object? value, {String fallback = ''}) {
    return value is String ? value : fallback;
  }

  static int _readNonNegativeInt(Object? value) {
    final num? parsed = switch (value) {
      num value => value,
      String value => num.tryParse(value.trim()),
      _ => null,
    };
    if (parsed == null || !parsed.isFinite || parsed < 0) {
      return 0;
    }
    return parsed.round();
  }
}
