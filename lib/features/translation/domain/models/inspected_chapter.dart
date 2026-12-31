enum ChapterCategory { content, frontMatter, backMatter, reference, ancillary }

enum BlockWarningReason {
  fallback,
  unreviewed,
  consistency,
  suggestion,
  unchanged,
}

/// Identity of the exact archive bytes used to inspect a chapter.
class EpubSourceIdentity {
  const EpubSourceIdentity({
    required this.inputPath,
    required this.sha256,
    this.reuseFingerprint,
  });

  final String inputPath;
  final String sha256;

  /// Identifies an inspected publication for secondary cache lookups. The
  /// archive [sha256] still guards the source used by the current run.
  final String? reuseFingerprint;
}

class InspectedChapter {
  const InspectedChapter({
    required this.path,
    required this.title,
    required this.body,
    required this.originalHtml,
    required this.blocks,
    required this.category,
    required this.recommendedForTranslation,
    required this.includeInTranslation,
    this.sourceIdentity,
    this.translatedBody,
    this.degradedBlockCount = 0,
    this.reviewWarningBlockCount = 0,
    this.warningBlockIds = const [],
    this.warningReasons = const {},
  });

  final String path;
  final String title;
  final String body;

  /// Translation excerpt; [body] always retains the source excerpt.
  final String? translatedBody;
  final String originalHtml;
  final List<ExtractedBlock> blocks;
  final ChapterCategory category;
  final bool recommendedForTranslation;
  final bool includeInTranslation;
  final EpubSourceIdentity? sourceIdentity;
  final int degradedBlockCount;
  final int reviewWarningBlockCount;
  final List<String> warningBlockIds;
  final Map<String, Set<BlockWarningReason>> warningReasons;

  int get translatedBlockCount => blocks
      .where((ExtractedBlock block) => block.translatedHtml != null)
      .length;

  InspectedChapter copyWith({
    String? path,
    String? title,
    String? body,
    String? translatedBody,
    String? originalHtml,
    List<ExtractedBlock>? blocks,
    ChapterCategory? category,
    bool? recommendedForTranslation,
    bool? includeInTranslation,
    EpubSourceIdentity? sourceIdentity,
    int? degradedBlockCount,
    int? reviewWarningBlockCount,
    List<String>? warningBlockIds,
    Map<String, Set<BlockWarningReason>>? warningReasons,
  }) {
    return InspectedChapter(
      path: path ?? this.path,
      title: title ?? this.title,
      body: body ?? this.body,
      translatedBody: translatedBody ?? this.translatedBody,
      originalHtml: originalHtml ?? this.originalHtml,
      blocks: blocks ?? this.blocks,
      category: category ?? this.category,
      recommendedForTranslation:
          recommendedForTranslation ?? this.recommendedForTranslation,
      includeInTranslation: includeInTranslation ?? this.includeInTranslation,
      sourceIdentity: sourceIdentity ?? this.sourceIdentity,
      degradedBlockCount: degradedBlockCount ?? this.degradedBlockCount,
      warningBlockIds: warningBlockIds ?? this.warningBlockIds,
      warningReasons: warningReasons ?? this.warningReasons,
      reviewWarningBlockCount:
          reviewWarningBlockCount ?? this.reviewWarningBlockCount,
    );
  }

  String get categoryLabel {
    return switch (category) {
      ChapterCategory.content => 'Content',
      ChapterCategory.frontMatter => 'Front matter',
      ChapterCategory.backMatter => 'Back matter',
      ChapterCategory.reference => 'Reference',
      ChapterCategory.ancillary => 'Skip by default',
    };
  }
}

class ExtractedBlock {
  const ExtractedBlock({
    required this.id,
    required this.tagName,
    required this.sourceHtml,
    required this.sourceText,
    this.translatedHtml,
    this.isAuthorSignature = false,
  });

  final String id;
  final String tagName;
  final String sourceHtml;
  final String sourceText;
  final String? translatedHtml;
  final bool isAuthorSignature;

  ExtractedBlock copyWith({
    String? id,
    String? tagName,
    String? sourceHtml,
    String? sourceText,
    String? translatedHtml,
    bool clearTranslatedHtml = false,
    bool? isAuthorSignature,
  }) {
    return ExtractedBlock(
      id: id ?? this.id,
      tagName: tagName ?? this.tagName,
      sourceHtml: sourceHtml ?? this.sourceHtml,
      sourceText: sourceText ?? this.sourceText,
      translatedHtml: clearTranslatedHtml
          ? null
          : translatedHtml ?? this.translatedHtml,
      isAuthorSignature: isAuthorSignature ?? this.isAuthorSignature,
    );
  }
}
