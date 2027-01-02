import '../../../translation/domain/models/translation_job.dart';
import '../../../translation/domain/models/translation_token_usage.dart';

class JobSummary {
  const JobSummary({
    required this.id,
    required this.title,
    required this.status,
    required this.progressLabel,
    required this.outputPath,
    required this.errorMessage,
    required this.isActive,
    required this.canOpenOutput,
    required this.canRetry,
    this.inputPath = '',
    this.outputDirectory = '',
    this.retryBlocked = false,
    this.canResume = false,
    this.isInspection = false,
    this.phaseLabel = '',
    this.degradedBlockCount = 0,
    Map<String, Object> apiUsage = const {},
    this.qualityReportPath,
    this.elapsedMilliseconds = 0,
  }) : _usageRecord = apiUsage;

  final Map<String, Object> _usageRecord;
  ApiUsage get apiUsage => ApiUsage(_usageRecord);
  final String? qualityReportPath;
  final int elapsedMilliseconds;
  final String id;
  final String title;
  final TranslationJobStatus status;
  final String progressLabel;
  final String inputPath;
  final String outputDirectory;
  final String outputPath;
  final String? errorMessage;
  final bool isActive;
  final bool canOpenOutput;
  final bool canRetry;

  /// True while another run is active: the retry button stays tappable but
  /// explains via snackbar instead of silently no-op'ing in the controller.
  final bool retryBlocked;
  final bool canResume;
  final bool isInspection;
  final String phaseLabel;
  final int degradedBlockCount;

  bool get hasWarnings => status == TranslationJobStatus.completedWithWarnings;

  bool matches(String query, TranslationJobStatus? filter) {
    if (filter != null && status != filter) return false;
    String normalize(String text) => text.toLowerCase().replaceAll(r'\', '/');
    final needle = normalize(query.trim());
    return needle.isEmpty ||
        [
          title,
          inputPath,
          outputDirectory,
          outputPath,
          ?qualityReportPath,
        ].any((value) => normalize(value).contains(needle));
  }
}
