import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../settings/presentation/widgets/model_price_button.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../application/translation_preflight_service.dart';
import '../../domain/models/inspected_chapter.dart';
import '../../domain/models/translation_config.dart';
import '../../domain/models/translation_run_estimate.dart';
import '../../domain/models/translation_style_profile.dart';
import '../../domain/models/translation_token_usage.dart';
import 'reported_cost.dart';
import 'trial_translation_button.dart';
import '../../../../shared/localization/translation_progress_strings.dart';

export '../../application/translation_preflight_service.dart'
    show cacheCheckProvider;

class TranslationPreflight extends ConsumerWidget {
  const TranslationPreflight({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = ref.watch(appStringsProvider).isChinese;
    final data = ref.watch(
      translationDashboardProvider.select(
        (s) => (
          path: s.inputPath,
          chapters: s.inspectedChapters,
          config: s.config,
          estimate: s.runEstimate,
          style: s.config.styleProfileEnabled && s.styleProfileConfirmed
              ? s.styleProfile
              : null,
          pending: s.requiresStyleProfileConfirmation,
          resume: s.resumePreparation,
          active: s.isRunActive,
          job: s.job,
        ),
      ),
    );
    final estimate = data.estimate;
    if (estimate == null || !estimate.hasSelection) {
      return const SizedBox.shrink();
    }
    // A finished job has no remaining tokens. Use the selected scope for
    // the next run without reparsing the book or assuming a cache hit.
    final work = !data.active && estimate.completedBlocks > 0
        ? estimate.withProgress(
            completedBlocks: 0,
            totalBlocks: estimate.totalBlocks,
            maxOutputTokens: data.config.maxOutputTokens,
            tokenSavingMode: data.config.tokenSavingMode,
            styleEnabled: data.config.styleProfileEnabled,
            reviewEnabled: data.config.semanticQualityCheck,
            reviewBudget: data.config.maxSemanticReviewTokens,
          )
        : estimate;
    final price = data.config.pricing;
    final cost = price?.estimate(work);
    final usage = TranslationTokenUsage(
      data.job?.apiUsage ?? const {},
    ).cumulative;
    final compact = MediaQuery.textScalerOf(context).scale(1) >= 1.5;
    final revision = ref.watch(trialRevisionProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (cost != null && work.bookTokensHigh > 0)
          Text(
            TranslationProgressStrings(
              zh,
            ).estimate(price!.range(cost.low, cost.high), compact),
            style: compact ? Theme.of(context).textTheme.bodySmall : null,
          ),
        if (price != null) ReportedCost(price: price, usage: usage, zh: zh),
        if (price == null && !data.active)
          TextButton.icon(
            onPressed: () {
              if (data.config.model.trim().isEmpty ||
                  data.config.apiBaseUrl.trim().isEmpty) {
                GoRouter.maybeOf(context)?.push('/settings');
                return;
              }
              editCurrentModelPrice(context, ref);
            },
            icon: const Icon(Icons.payments_outlined, size: 18),
            label: Text(TranslationProgressStrings(zh).setPrices),
          ),
        if (!data.active && !data.pending)
          _CacheCheck(
            key: _ScanKey((
              data.path,
              data.config,
              data.chapters,
              data.style,
              revision,
              data.resume,
            )),
            work: work,
            autoCheck: data.resume == ResumePreparation.sameSelection,
            inputPath: data.path,
            chapters: data.chapters,
            config: data.config,
            style: data.style,
          ),
      ],
    );
  }
}

// Keep paths and potentially large book contents out of widget diagnostics.
class _ScanKey extends ValueKey<Record> {
  const _ScanKey(super.value);

  @override
  String toString() => '[local cache scan]';
}

class _CacheCheck extends ConsumerStatefulWidget {
  const _CacheCheck({
    super.key,
    required this.inputPath,
    required this.autoCheck,
    required this.work,
    required this.chapters,
    required this.config,
    required this.style,
  });
  final String inputPath;
  final bool autoCheck;
  final TranslationRunEstimate work;
  final List<InspectedChapter> chapters;
  final TranslationConfig config;
  final TranslationStyleProfile? style;
  @override
  ConsumerState<_CacheCheck> createState() => _CacheCheckState();
}

class _CacheCheckState extends ConsumerState<_CacheCheck> {
  bool _loading = false, _failed = false;
  int? _hits;
  int _total = 0;

  @override
  void initState() {
    super.initState();
    if (widget.autoCheck) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hits == null) _scan();
      });
    }
  }

  Future<void> _scan() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
      _hits = null;
    });
    try {
      final selected = widget.chapters
          .where((c) => c.includeInTranslation)
          .toList();
      final total = selected.fold<int>(
        0,
        (count, c) => count + c.blocks.length,
      );
      final hits = await ref.read(cacheCheckProvider)(
        cacheStore: ref.read(translationCacheStoreProvider),
        inputPath: widget.inputPath,
        chapters: selected,
        config: widget.config,
        confirmedStyleProfile: widget.style,
      );
      if (!mounted) return;
      setState(() {
        _hits = hits.clamp(0, total);
        _total = total;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = ref.watch(appStringsProvider).isChinese;
    final hits = _hits;
    final cfg = widget.config;
    final price = cfg.pricing;
    final net =
        hits == null ||
            price == null ||
            _total == 0 ||
            _total != widget.work.totalBlocks
        ? null
        : price.estimate(
            widget.work.withProgress(
              completedBlocks: hits,
              totalBlocks: _total,
              maxOutputTokens: cfg.maxOutputTokens,
              tokenSavingMode: cfg.tokenSavingMode,
              styleEnabled: cfg.styleProfileEnabled,
              reviewEnabled: cfg.semanticQualityCheck,
              reviewBudget: cfg.maxSemanticReviewTokens,
              reserveFullAuxiliary: true,
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          onPressed: _loading ? null : _scan,
          icon: const Icon(Icons.manage_search, size: 18),
          label: Text(
            _loading
                ? (TranslationProgressStrings(zh).checkingCache)
                : (TranslationProgressStrings(zh).checkCacheAction),
          ),
        ),
        if (_failed) Text(TranslationProgressStrings(zh).cacheError),
        if (hits != null)
          Text(
            TranslationProgressStrings(
              zh,
            ).estimatedReuse(hits, _total, _total - hits),
          ),
        if (net != null && price != null)
          Text(
            TranslationProgressStrings(
              zh,
            ).netCost(price.range(net.low, net.high)),
            key: const ValueKey('cache-adjusted-cost'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
        if (hits != null && hits < _total && widget.autoCheck)
          Text(TranslationProgressStrings(zh).cacheStale),
      ],
    );
  }
}
