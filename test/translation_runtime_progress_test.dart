import 'package:epub_translator_flutter/features/translation/domain/models/model_pricing.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_job.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_run_estimate.dart';
import 'package:epub_translator_flutter/features/translation/presentation/widgets/translation_overview.dart';
import 'package:epub_translator_flutter/shared/localization/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _job = TranslationJob(
  id: 'book',
  inputPath: 'book.epub',
  outputPath: '',
  status: TranslationJobStatus.running,
  phase: TranslationJobPhase.translation,
  currentChapter: 'The crossing',
  completedFiles: 1,
  totalFiles: 4,
  progress: 0.4,
  completedBlocks: 4,
  totalBlocks: 10,
  cachedBlocks: 2,
  cacheScanScannedBlocks: 10,
  cacheScanTotalBlocks: 10,
  elapsedMilliseconds: 65000,
);
const _estimate = TranslationRunEstimate(
  selectedChapters: 4,
  totalBlocks: 10,
  completedBlocks: 4,
  estimatedApiBatches: 5,
  blocksPerMinute: 1.8,
  estimatedRemaining: Duration(minutes: 3, seconds: 15),
);
const _price = ModelPricing(
  currency: 'USD',
  input: 2,
  cachedInput: 1,
  output: 4,
);

Widget _overview(
  TranslationJob job, {
  UiLanguage language = UiLanguage.english,
  bool paused = false,
  TranslationRunEstimate? estimate = _estimate,
  ModelPricing? pricing,
}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: SizedBox(
        width: 320,
        child: TranslationOverview(
          strings: AppStrings(language),
          job: job,
          estimate: estimate,
          pricing: pricing,
          isPaused: paused,
          canTranslate: false,
          onExportPressed: () {},
          onSaveToDownloadsPressed: () {},
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'keeps the actual chapter after a scan and prices only reported run usage',
    (tester) async {
      final job = _job.copyWith(
        apiUsage: const {
          'requests': 2,
          'usageReportedRequests': 1,
          'promptTokens': 1000,
          'cachedPromptTokens': 500,
          'completionTokens': 100,
          'chargedTokensEstimate': 3200,
          'maxBookTokens': 8000,
          'cumulativeUsage': {'promptTokens': 2000, 'completionTokens': 400},
        },
      );
      await tester.pumpWidget(_overview(job, pricing: _price));
      expect(find.text('The crossing'), findsOneWidget);
      expect(find.text('Chapters done: 1/4'), findsOneWidget);
      expect(find.text('Blocks: 4/10'), findsOneWidget);
      expect(find.text('Verified reusable: 2 blocks'), findsOneWidget);
      expect(find.text('Elapsed: 1 min 5 sec'), findsOneWidget);
      expect(find.text('1.8 blocks/min'), findsOneWidget);
      expect(find.text('ETA: 3 min 15 sec'), findsOneWidget);
      expect(
        find.textContaining('USD 0.0019 · some usage unknown'),
        findsOneWidget,
      );
      expect(
        find.textContaining('3200 tokens counted toward budget'),
        findsOneWidget,
      );
      expect(find.textContaining('Budget threshold'), findsOneWidget);
      expect(find.textContaining('Run time'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(_overview(job));
      expect(find.textContaining('USD'), findsNothing);
    },
  );

  testWidgets('waits for a first result without inventing cost or throughput', (
    tester,
  ) async {
    final job = _job.copyWith(
      completedBlocks: 2,
      progress: 0.2,
      apiUsage: const {'requests': 1, 'chargedTokensEstimate': 1200},
    );
    await tester.pumpWidget(
      _overview(
        job,
        language: UiLanguage.chinese,
        estimate: null,
        pricing: _price,
      ),
    );
    expect(find.text('正在等待首批译文…'), findsOneWidget);
    expect(find.text('本次 API：1 次 · 未报告用量'), findsOneWidget);
    expect(find.textContaining('USD'), findsNothing);
    expect(find.textContaining('剩余'), findsNothing);
    expect(find.textContaining('块/分钟'), findsNothing);
    await tester.pump(const Duration(seconds: 30));
    expect(find.textContaining('30 秒未收到进度更新'), findsOneWidget);
    expect(find.text('正在等待首批译文…'), findsNothing);
    expect(find.text('已用时: 1 分钟 35 秒'), findsOneWidget);
  });

  testWidgets('finalizing a translation hides throughput and the block ETA', (
    tester,
  ) async {
    final done = _job.copyWith(
      completedBlocks: 10,
      currentChapter: 'Repacking EPUB',
      progress: 1,
    );
    await tester.pumpWidget(_overview(done));
    expect(find.text('Repacking EPUB'), findsOneWidget);
    expect(find.textContaining('ETA:'), findsNothing);
    expect(find.textContaining('blocks/min'), findsNothing);
    await tester.pumpWidget(
      _overview(done.copyWith(status: TranslationJobStatus.failed)),
    );
    await tester.pump(const Duration(minutes: 1));
    expect(find.textContaining('Waiting'), findsNothing);
    expect(find.textContaining('ETA:'), findsNothing);
  });

  testWidgets('only progress or a new run clears a stale estimate warning', (
    tester,
  ) async {
    await tester.pumpWidget(_overview(_job));
    await tester.pump(const Duration(seconds: 29));
    expect(find.textContaining('Waiting for progress'), findsNothing);
    await tester.pumpWidget(_overview(_job.copyWith()));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('No update for 30 sec'), findsOneWidget);
    expect(find.textContaining('ETA:'), findsNothing);
    expect(find.textContaining('blocks/min'), findsNothing);
    final next = _job.copyWith(completedBlocks: 5, elapsedMilliseconds: 97000);
    await tester.pumpWidget(_overview(next));
    expect(find.textContaining('Waiting for progress'), findsNothing);
    expect(find.text('Elapsed: 1 min 37 sec'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    expect(find.textContaining('Waiting for progress'), findsOneWidget);
    await tester.pumpWidget(_overview(next.copyWith(runStartedAt: 2)));
    expect(find.textContaining('Waiting for progress'), findsNothing);
  });

  testWidgets(
    'manual pause freezes timing, and budget pause keeps its own state',
    (tester) async {
      await tester.pumpWidget(_overview(_job));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(_overview(_job, paused: true));
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('Paused'), findsOneWidget);
      expect(find.text('Elapsed: 1 min 10 sec'), findsOneWidget);
      expect(find.textContaining('ETA:'), findsNothing);
      expect(find.textContaining('Waiting'), findsNothing);
      await tester.pumpWidget(_overview(_job));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Elapsed: 1 min 12 sec'), findsOneWidget);
      expect(find.textContaining('ETA:'), findsOneWidget);
      await tester.pumpWidget(
        _overview(
          _job.copyWith(status: TranslationJobStatus.budgetPaused),
          paused: true,
        ),
      );
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('Paused at token budget'), findsOneWidget);
      expect(find.textContaining('ETA:'), findsNothing);
      expect(find.textContaining('Waiting'), findsNothing);
    },
  );

  testWidgets(
    'cache scan updates keep the checkpoint distinct from completed work',
    (tester) async {
      final scan = _job.copyWith(
        phase: TranslationJobPhase.cacheRestoration,
        cacheScanScannedBlocks: 5,
        resumeCheckpointBlocks: 4,
      );
      await tester.pumpWidget(_overview(scan));
      expect(find.text('Checkpoint to verify: 4/10'), findsOneWidget);
      expect(find.text('Verified reusable: 2 blocks'), findsOneWidget);
      expect(find.textContaining('Blocks:'), findsNothing);
      expect(find.textContaining('ETA:'), findsNothing);
      await tester.pump(const Duration(seconds: 25));
      await tester.pumpWidget(
        _overview(scan.copyWith(cacheScanScannedBlocks: 6)),
      );
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('Cache scan: 6/10'), findsOneWidget);
      expect(find.textContaining('Waiting'), findsNothing);
    },
  );
}
