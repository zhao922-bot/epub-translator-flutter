import 'inspected_chapter.dart';
import 'translation_token_usage.dart';
import 'translation_job.dart';

class TranslationRunResult {
  const TranslationRunResult({
    required this.job,
    required this.chapters,
    Map<String, Object> apiUsage = const {},
    this.qualityReportPath,
  }) : _usageRecord = apiUsage;

  final TranslationJob job;
  final List<InspectedChapter> chapters;
  final Map<String, Object> _usageRecord;
  ApiUsage get apiUsage => ApiUsage(_usageRecord);
  final String? qualityReportPath;
}
