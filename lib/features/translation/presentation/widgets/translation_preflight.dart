import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../domain/models/inspected_chapter.dart';
import '../../domain/models/translation_config.dart';
import '../../domain/models/translation_style_profile.dart';
import '../../domain/models/translation_token_usage.dart';
import '../../infrastructure/epub/epub_chapter_translator.dart';
import '../../infrastructure/translation_cache_store.dart';
import 'reported_cost.dart';
import 'trial_translation_button.dart';

final cacheCheckProvider = Provider((ref) => countReusableBlocks);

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
          active: s.isRunActive,
          job: s.job,
        ),
      ),
    );
    final work = data.estimate;
    if (work == null || !work.hasSelection) return const SizedBox.shrink();
    final price = data.config.pricing;
    final cost = price?.estimate(work);
    final usage = TranslationTokenUsage(
      data.job?.apiUsage ?? const {},
    ).cumulative;
    final done = data.job?.hasExportableEpub ?? false;
    final revision = ref.watch(trialRevisionProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (cost != null && work.bookTokensHigh > 0 && !done)
          Text(
            zh
                ? '按当前模型单价粗估 ${price!.amount(cost.low)} – ${price.amount(cost.high)}（未扣除预检查命中）'
                : 'Rough cost at current rates ${price!.amount(cost.low)} – ${price.amount(cost.high)} excluding projected cache savings',
          ),
        if (price != null) ReportedCost(price: price, usage: usage, zh: zh),
        if (price == null &&
            !data.active &&
            !done &&
            GoRouter.maybeOf(context) != null)
          TextButton.icon(
            onPressed: () => context.go('/settings'),
            icon: const Icon(Icons.payments_outlined, size: 18),
            label: Text(
              zh ? '设置模型单价以估算费用' : 'Set model prices to estimate cost',
            ),
          ),
        if (!data.active && !data.pending)
          _CacheCheck(
            key: _ScanKey((
              data.path,
              data.config,
              data.chapters,
              data.style,
              revision,
            )),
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
    required this.chapters,
    required this.config,
    required this.style,
  });
  final String inputPath;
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
        _hits = hits;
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          onPressed: _loading ? null : _scan,
          icon: const Icon(Icons.manage_search, size: 18),
          label: Text(
            _loading
                ? (zh ? '正在检查缓存…' : 'Checking cache…')
                : (zh ? '预检查缓存（仅本地）' : 'Check local cache'),
          ),
        ),
        if (_failed)
          Text(
            zh
                ? '无法核实缓存。请确认原书可读，重新检查书籍后再试。'
                : 'Cache check failed. Make sure the original is readable and inspect it again.',
          ),
        if (hits != null)
          Text(
            zh
                ? '预计可复用 $hits / $_total 块，剩余 ${_total - hits} 块。实际复用以运行时校验为准，复核等步骤仍可能使用 API。'
                : 'Estimated reuse $hits / $_total blocks, ${_total - hits} remaining. Rechecked at run time. Review and other steps may still use the API.',
          ),
      ],
    );
  }
}
