import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/book_budget_strings.dart';
import '../../application/dashboard_error_messages.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../application/translation_preflight_service.dart';
import '../../domain/models/inspected_chapter.dart';
import '../../domain/models/translation_token_usage.dart';
import 'reported_cost.dart';

export '../../application/translation_preflight_service.dart'
    show trialTranslatorProvider;

final trialRevisionProvider = StateProvider<int>((ref) => 0);

// A dismissed route can finish closing the budget ledger after its widget is
// disposed. Refresh cache estimates as long as the provider scope still lives.
final _trialFinishedProvider = Provider<void Function()>((ref) {
  var disposed = false;
  ref.onDispose(() => disposed = true);
  return () {
    if (!disposed) ref.read(trialRevisionProvider.notifier).state++;
  };
});

extension _TrialStrings on AppStrings {
  String get trial => isChinese ? '试译' : 'Trial translation';
  String get chooseRange => isChinese ? '自选试译范围' : 'Choose trial range';
  String get charges => isChinese
      ? '试译会将片段发送给 API 服务商，可能产生费用，计入本书预算。不会导出 EPUB。'
      : 'Trial excerpts go to your API provider. Charges may apply and count toward the book budget. No EPUB is exported.';
}

bool _sameSelection(
  TranslationDashboardState original,
  TranslationDashboardState current,
) =>
    !current.isRunActive &&
    current.inputPath == original.inputPath &&
    current.inspectedChapters == original.inspectedChapters &&
    current.config == original.config &&
    current.styleProfile == original.styleProfile &&
    !current.requiresStyleProfileConfirmation &&
    current.job?.isBudgetPaused != true;

class TrialTranslationButton extends ConsumerWidget {
  const TrialTranslationButton({super.key, this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(translationDashboardProvider);
    if (state.isRunActive ||
        state.inputPath.isEmpty ||
        state.requiresStyleProfileConfirmation ||
        state.job?.isBudgetPaused == true ||
        state.config.apiBaseUrl.trim().isEmpty ||
        state.config.apiKey.trim().isEmpty ||
        state.config.model.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    final quick = TrialRange.firstThree(state.inspectedChapters);
    if (quick.isEmpty) return const SizedBox.shrink();
    final count = quick.fold<int>(0, (n, range) => n + range.count);
    final s = ref.watch(appStringsProvider);
    final zh = s.isChinese;

    Future<void> open({required bool custom}) async {
      FocusScope.of(context).unfocus();
      // Let an edited path commit on blur before capturing a paid request.
      await WidgetsBinding.instance.endOfFrame;
      bool ready() =>
          context.mounted &&
          ModalRoute.of(context)?.isCurrent != false &&
          _sameSelection(state, ref.read(translationDashboardProvider));
      if (!context.mounted || !ready()) return;
      TrialRange? range;
      if (custom) {
        range = await showDialog<TrialRange>(
          context: context,
          builder: (_) => _RangePicker(
            chapters: state.inspectedChapters
                .where((c) => c.blocks.isNotEmpty)
                .toList(),
            strings: s,
          ),
        );
        if (range == null || !context.mounted || !ready()) return;
      }
      final proceed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _TrialDialog(snapshot: state, range: range, strings: s),
      );
      if (proceed == true && ready()) {
        await ref
            .read(translationDashboardProvider.notifier)
            .startTranslation();
      }
    }

    final quickLabel = zh
        ? '试译前 $count 块'
        : 'Try first $count ${count == 1 ? 'block' : 'blocks'}';
    final quickAction = OutlinedButton(
      key: const ValueKey('workbench-trial'),
      onPressed: () => open(custom: false),
      child: Text(
        compact && !zh && MediaQuery.textScalerOf(context).scale(1) >= 1.5
            ? 'Try $count'
            : quickLabel,
        semanticsLabel: quickLabel,
      ),
    );
    if (compact) {
      return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          quickAction,
          IconButton(
            tooltip: s.chooseRange,
            onPressed: () => open(custom: true),
            icon: const Icon(Icons.tune_rounded, size: 18),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            quickAction,
            TextButton(
              onPressed: () => open(custom: true),
              child: Text(s.chooseRange),
            ),
          ],
        ),
        Text(s.charges, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

class _RangePicker extends StatefulWidget {
  const _RangePicker({required this.chapters, required this.strings});
  final List<InspectedChapter> chapters;
  final AppStrings strings;

  @override
  State<_RangePicker> createState() => _RangePickerState();
}

class _RangePickerState extends State<_RangePicker> {
  late InspectedChapter chapter = widget.chapters.firstWhere(
    (c) => c.includeInTranslation,
  );
  final first = TextEditingController(text: '1');
  late final last = TextEditingController(
    text: chapter.blocks.length.clamp(1, 3).toString(),
  );

  @override
  void dispose() {
    first.dispose();
    last.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    final zh = s.isChinese;
    final start = int.tryParse(first.text) ?? 0;
    final end = int.tryParse(last.text) ?? 0;
    final length = chapter.blocks.length;
    final valid = start >= 1 && end >= start && end <= length;
    Widget field(TextEditingController editor, String label) => Expanded(
      child: TextField(
        controller: editor,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(labelText: label),
        onChanged: (_) => setState(() {}),
      ),
    );
    return AlertDialog(
      scrollable: true,
      title: Text(s.chooseRange),
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<InspectedChapter>(
              initialValue: chapter,
              decoration: InputDecoration(labelText: zh ? '章节' : 'Chapter'),
              isExpanded: true,
              items: [
                for (final c in widget.chapters)
                  DropdownMenuItem(
                    value: c,
                    child: Text(
                      c.title.isEmpty ? c.path : c.title,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  chapter = value;
                  first.text = '1';
                  last.text = chapter.blocks.length.clamp(1, 3).toString();
                });
              },
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                field(first, zh ? '起始块' : 'First block'),
                const SizedBox(width: 12),
                field(last, zh ? '结束块' : 'Last block'),
              ],
            ),
            TextButton(
              onPressed: () => setState(() {
                first.text = '1';
                last.text = '$length';
              }),
              child: Text(zh ? '整章（$length 块）' : 'Whole chapter ($length)'),
            ),
            if (!valid)
              Text(
                zh
                    ? '请输入 1–$length 之间的有效范围。'
                    : 'Enter an ordered range from 1 to $length.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Text(s.charges, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancelRun),
        ),
        FilledButton(
          onPressed: valid
              ? () => Navigator.pop(
                  context,
                  TrialRange(
                    chapterPath: chapter.path,
                    first: start,
                    last: end,
                  ),
                )
              : null,
          child: Text(
            valid
                ? (zh
                      ? '试译 ${end - start + 1} 块'
                      : 'Run trial (${end - start + 1})')
                : s.trial,
          ),
        ),
      ],
    );
  }
}

class _TrialDialog extends ConsumerStatefulWidget {
  const _TrialDialog({
    required this.snapshot,
    required this.range,
    required this.strings,
  });
  final TranslationDashboardState snapshot;
  final TrialRange? range;
  final AppStrings strings;

  @override
  ConsumerState<_TrialDialog> createState() => _TrialDialogState();
}

class _TrialDialogState extends ConsumerState<_TrialDialog> {
  final token = CancelToken();
  int completed = 0;
  int total = 0;
  TrialResult? result;
  String? error;
  bool get running => result == null && error == null;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  @override
  void dispose() {
    if (running) token.cancel();
    super.dispose();
  }

  void _cancel() {
    if (!token.isCancelled && running) setState(() => token.cancel());
  }

  Future<void> _run() async {
    final snapshot = widget.snapshot;
    final s = widget.strings;
    final notify = ref.read(_trialFinishedProvider);
    try {
      if (!_sameSelection(snapshot, ref.read(translationDashboardProvider))) {
        token.cancel();
        return;
      }
      final preview = await ref.read(trialTranslatorProvider)(
        inputPath: snapshot.inputPath,
        config: snapshot.config,
        chapters: snapshot.inspectedChapters,
        confirmedStyleProfile: snapshot.styleProfileConfirmed
            ? snapshot.styleProfile
            : null,
        range: widget.range,
        cancelToken: token,
        onProgress: (done, count) {
          if (mounted && !token.isCancelled) {
            setState(() {
              completed = done;
              total = count;
            });
          }
        },
      );
      if (mounted) setState(() => result = preview);
    } catch (failure) {
      if (!mounted || token.isCancelled) return;
      final detail = switch (failure) {
        TranslationBudgetPausedException() =>
          '${s.budgetPaused}. ${s.adjustBookBudget}',
        TranslationBudgetAccountingException() =>
          s.isChinese
              ? '无法读取或记录本书用量，请稍后重试。'
              : 'Cannot access book usage. Please try again later.',
        _ => DashboardErrorMessages.redactErrorText(
          failure,
          runApiKey: snapshot.config.apiKey,
          currentApiKey: ref.read(translationDashboardProvider).config.apiKey,
        ),
      };
      setState(() => error = detail);
    } finally {
      // Pop only after the transport has stopped and released the budget lock.
      // Even a synchronous cancellation must wait until the route is built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        notify();
        if (mounted && token.isCancelled) {
          if (ModalRoute.of(context)?.isCurrent == true) {
            Navigator.pop(context);
          } else {
            // A new route may have opened while cancelling. Never pop it.
            setState(() => error = s.isChinese ? '试译已取消。' : 'Trial cancelled.');
          }
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    final zh = s.isChinese;
    final preview = result;
    final price = widget.snapshot.config.pricing;
    final usage = TranslationTokenUsage(preview?.apiUsage ?? const {});
    final current = ref.watch(translationDashboardProvider);
    final matches = _sameSelection(widget.snapshot, current);
    ref.listen(translationDashboardProvider, (_, next) {
      if (!_sameSelection(widget.snapshot, next)) _cancel();
    });
    final close = MaterialLocalizations.of(context).closeButtonLabel;
    return PopScope(
      canPop: !running,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: AlertDialog(
        title: Text(s.trial),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        content: SizedBox(
          width: 640,
          child: preview == null
              ? SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (error != null)
                        SelectableText(error!)
                      else ...[
                        LinearProgressIndicator(
                          value: completed == 0 ? null : completed / total,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          token.isCancelled
                              ? (zh ? '正在取消…' : 'Cancelling…')
                              : '$completed / $total',
                        ),
                      ],
                    ],
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zh
                          ? '命中缓存 ${preview.cached} 块 · 本次约 ${usage.accountedTokens} Token'
                          : '${preview.cached} cached · ~${usage.accountedTokens} tokens this trial',
                    ),
                    if (price != null)
                      ReportedCost(price: price, usage: usage, zh: zh),
                    if (preview.cacheWriteFailed)
                      Text(
                        zh
                            ? '部分译文未能缓存，继续翻译可能再次计费。'
                            : 'Some translations could not be cached and may be billed again.',
                      ),
                    const Divider(),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: preview.pairs.length,
                        separatorBuilder: (_, _) => const Divider(height: 28),
                        itemBuilder: (context, index) =>
                            _pair(context, preview.pairs[index]),
                      ),
                    ),
                  ],
                ),
        ),
        actions: [
          if (running)
            TextButton(
              onPressed: token.isCancelled ? null : _cancel,
              child: Text(s.cancelRun),
            )
          else
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(close),
            ),
          if (preview != null && matches)
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(zh ? '继续翻译已选章节' : 'Continue with selected chapters'),
            ),
        ],
      ),
    );
  }

  Widget _pair(BuildContext context, TrialPair pair) {
    final s = widget.strings;
    final theme = Theme.of(context);
    final label = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.primary,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${pair.chapter} · #${pair.number}',
          style: theme.textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        Text(s.sourcePreview, style: label),
        SelectableText(pair.source),
        const SizedBox(height: 8),
        Text(s.translatedPreview, style: label),
        SelectableText(pair.translation),
        if (pair.degraded || pair.unreviewed)
          Text(
            pair.degraded
                ? (s.isChinese
                      ? '译文未通过检查，可能保留了原文。'
                      : 'Translation failed validation. Source text may remain.')
                : (s.isChinese ? '语义复核未完成。' : 'Semantic review incomplete.'),
            style: TextStyle(color: theme.colorScheme.error),
          ),
      ],
    );
  }
}
