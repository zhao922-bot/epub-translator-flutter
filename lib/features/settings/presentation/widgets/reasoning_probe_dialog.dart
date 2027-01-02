import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/security/sensitive_text.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/domain/models/chat_api_endpoint.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../application/reasoning_probe.dart';
import '../../application/settings_controller.dart';
import 'reasoning_probe_strings.dart';
import '../../../../shared/localization/probe_dialog_strings.dart';

/// Opening, rebuilding, reading a previous check and retrying a save are all
/// offline. The only path to a paid call is the explicit confirmation below.
class ReasoningProbeDialog extends ConsumerStatefulWidget {
  const ReasoningProbeDialog({super.key, required this.config});
  final TranslationConfig config;

  @override
  ConsumerState<ReasoningProbeDialog> createState() =>
      _ReasoningProbeDialogState();
}

class _ReasoningProbeDialogState extends ConsumerState<ReasoningProbeDialog> {
  late ProbePlan _plan;
  late Set<ProbeChoice> _selected;
  ProbeDialect? _trial;
  ProbeReport? _report;
  CancelToken? _running;
  bool _loading = true, _stale = false, _saving = false, _saveFailed = false;
  bool _readFailed = false,
      _showResult = false,
      _failed = false,
      _clearFailed = false,
      _closed = false;
  int _done = 0;

  @override
  void initState() {
    super.initState();
    _configure(null);
    _readHistory();
  }

  void _configure(ProbeDialect? trial) {
    _trial = trial;
    _plan = ProbePlan.forConfig(widget.config, trial: trial);
    _selected = _plan.defaults.toSet();
  }

  bool get _active => mounted && !_closed && !_stale;
  int get _total => _selected.length * ProbePlan.questions;
  bool get _valid =>
      _selected.length >= 2 && _selected.length <= ProbePlan.maxChoices;

  Future<void> _readHistory() async {
    try {
      final report = await ref
          .read(reasoningProbeStoreProvider)
          .load(widget.config);
      if (!_active) return;
      setState(() {
        _report = report;
        _showResult = report != null;
        _loading = false;
      });
    } on Object {
      if (_active) {
        setState(() {
          _readFailed = true;
          _loading = false;
        });
      }
    }
  }

  Future<void> _save() async {
    if (!_active || _saving || _report == null) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await ref.read(reasoningProbeStoreProvider).save(widget.config, _report!);
      if (_active) setState(() => _readFailed = false);
    } on Object {
      if (_active) setState(() => _saveFailed = true);
    } finally {
      if (_active) setState(() => _saving = false);
    }
  }

  Future<void> _clear(AppStrings s) async {
    if (!_active || _saving || _report == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(ProbeDialogStrings(s.isChinese).clearProbeTitle),
        content: Text(ProbeDialogStrings(s.isChinese).clearProbeHint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          FilledButton(
            key: const ValueKey('probe-clear-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(ProbeDialogStrings(s.isChinese).clear),
          ),
        ],
      ),
    );
    if (confirmed != true || !_active) return;
    setState(() {
      _saving = true;
      _clearFailed = false;
    });
    try {
      await ref.read(reasoningProbeStoreProvider).clear(widget.config);
      if (_active) {
        setState(() {
          _report = null;
          _showResult = false;
        });
      }
    } on Object {
      if (_active) setState(() => _clearFailed = true);
    } finally {
      if (_active) setState(() => _saving = false);
    }
  }

  void _invalidate() {
    if (!_active) return;
    _running?.cancel();
    setState(() {
      _stale = true;
      _running = null;
    });
  }

  bool _matches(TranslationConfig current) =>
      current.sameModelConnection(widget.config) &&
      current.modelReasoning == widget.config.modelReasoning &&
      current.customReasoning == widget.config.customReasoning;

  Future<void> _confirm() async {
    if (!_active ||
        _loading ||
        _saving ||
        _showResult ||
        _running != null ||
        !_valid) {
      return;
    }
    if (!_matches(ref.read(settingsProvider)) ||
        ref.read(translationDashboardProvider).isRunActive ||
        ref.read(connectionTestProvider).isLoading ||
        !ref.read(settingsProvider.notifier).canTestConnection) {
      _invalidate();
      return;
    }
    final token = CancelToken();
    setState(() {
      _running = token;
      _done = 0;
      _failed = false;
      _clearFailed = false;
    });
    try {
      final report = await ref
          .read(reasoningProbeClientProvider)
          .run(
            _plan,
            selected: _selected,
            cancelToken: token,
            onProgress: (count, _) {
              if (_active && !token.isCancelled) setState(() => _done = count);
            },
          );
      if (!_active || token.isCancelled || report == null) return;
      if (!_matches(ref.read(settingsProvider)) ||
          ref.read(translationDashboardProvider).isRunActive) {
        _invalidate();
        return;
      }
      setState(() {
        _report = report;
        _showResult = true;
        _running = null;
      });
      await _save();
    } on Object {
      if (_active && !token.isCancelled) setState(() => _failed = true);
    } finally {
      if (_active && identical(_running, token)) {
        setState(() => _running = null);
      }
    }
  }

  void _stop() {
    _closed = true;
    _running?.cancel();
  }

  void _close() {
    _stop();
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStringsProvider);
    ref.listen(settingsProvider, (_, config) {
      if (!_matches(config)) _invalidate();
    });
    ref.listen(
      translationDashboardProvider.select((state) => state.isRunActive),
      (_, active) {
        if (active) _invalidate();
      },
    );
    ref.listen(connectionTestProvider.select((state) => state.isLoading), (
      _,
      active,
    ) {
      if (active) _invalidate();
    });
    final theme = Theme.of(context);
    final uri = normalizedChatApiBaseUri(widget.config.apiBaseUrl);
    final problem = validateProbeInput(widget.config);
    final where = problem == ProbeInputProblem.address ? '' : uri?.origin ?? '';
    final target = SensitiveText.redact(
      [
        where,
        widget.config.model.trim(),
      ].where((v) => v.isNotEmpty).join('  ·  '),
      configuredApiKey: widget.config.apiKey,
    );
    final running = _running != null;
    final setup = !_stale && !_loading && !running && !_showResult;
    final confirm = setup && problem == null && _plan.choices.isNotEmpty;
    return PopScope<void>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _stop();
      },
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540, maxHeight: 745),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.probeTitle,
                        style: theme.textTheme.titleLarge,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('probe-close'),
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                      onPressed: _close,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                if (target.isNotEmpty)
                  Text(
                    target,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    key: ValueKey((_stale, _loading, running, _showResult)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_stale)
                          Text(s.probeStale)
                        else if (_loading)
                          const LinearProgressIndicator()
                        else if (running) ...[
                          Text(
                            ProbeDialogStrings(
                              s.isChinese,
                            ).probeProgress(_done, _total),
                          ),
                          const SizedBox(height: 10),
                          LinearProgressIndicator(value: _done / _total),
                          const SizedBox(height: 12),
                          Text(ProbeDialogStrings(s.isChinese).probeStopHint),
                        ] else if (_showResult) ...[
                          _ProbeResult(report: _report!),
                          if (_saving) const LinearProgressIndicator(),
                          if (_saveFailed) ...[
                            Text(
                              ProbeDialogStrings(s.isChinese).probeSaveFailed,
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                            TextButton(
                              key: const ValueKey('probe-save'),
                              onPressed: _save,
                              child: Text(
                                ProbeDialogStrings(s.isChinese).retrySave,
                              ),
                            ),
                          ],
                        ] else ...[
                          if (_readFailed)
                            Text(
                              ProbeDialogStrings(s.isChinese).probeReadFailed,
                            ),
                          if (_failed)
                            Text(
                              ProbeDialogStrings(s.isChinese).probeIncomplete,
                            ),
                          if (problem != null)
                            Text(s.probeInputProblem(problem))
                          else
                            ..._setup(context, s),
                          if (_report != null)
                            TextButton(
                              onPressed: () =>
                                  setState(() => _showResult = true),
                              child: Text(
                                ProbeDialogStrings(s.isChinese).previousResult,
                              ),
                            ),
                        ],
                        if (running) ...[
                          const SizedBox(height: 14),
                          OutlinedButton(
                            key: const ValueKey('probe-cancel'),
                            onPressed: _close,
                            child: Text(
                              ProbeDialogStrings(s.isChinese).stopProbe,
                            ),
                          ),
                        ] else if (!_stale && _showResult) ...[
                          const SizedBox(height: 12),
                          OutlinedButton(
                            key: const ValueKey('probe-again'),
                            onPressed: _saving
                                ? null
                                : () => setState(() => _showResult = false),
                            child: Text(
                              ProbeDialogStrings(
                                s.isChinese,
                              ).chooseProbeSettings,
                            ),
                          ),

                          if (!_saveFailed)
                            TextButton(
                              key: const ValueKey('probe-clear'),
                              onPressed: _saving ? null : () => _clear(s),
                              child: Text(
                                ProbeDialogStrings(s.isChinese).clearResult,
                              ),
                            ),
                          if (_clearFailed)
                            Text(
                              ProbeDialogStrings(s.isChinese).probeClearFailed,
                            ),
                        ] else if (confirm) ...[
                          if (uri?.scheme == 'http' &&
                              widget.config.apiKey.isNotEmpty &&
                              !const {
                                'localhost',
                                '127.0.0.1',
                                '::1',
                              }.contains(uri?.host))
                            Text(
                              ProbeDialogStrings(s.isChinese).insecureProbe,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.error,
                              ),
                            ),
                          const SizedBox(height: 10),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest
                                  .withValues(alpha: .55),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Text(
                                _valid
                                    ? s.probeCost(_total)
                                    : (ProbeDialogStrings(
                                        s.isChinese,
                                      ).selectOptions),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurface,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          FilledButton(
                            key: const ValueKey('probe-confirm'),
                            onPressed: _valid ? _confirm : null,
                            child: Text(
                              ProbeDialogStrings(s.isChinese).confirmProbe,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _setup(BuildContext context, AppStrings s) {
    final theme = Theme.of(context);
    if (!_plan.allowTrial && _plan.choices.isEmpty) {
      return [Text(s.probeLocked)];
    }
    return [
      Text(s.probeDescription),
      if (_plan.allowTrial) ...[
        const SizedBox(height: 12),
        Text(s.probeUnlisted),
        const SizedBox(height: 12),
        DropdownButtonFormField<ProbeDialect>(
          initialValue: _trial,
          isExpanded: true,
          decoration: InputDecoration(
            isDense: true,
            labelText: ProbeDialogStrings(s.isChinese).probeFields,
          ),
          items: [
            for (final trial in ProbeDialect.values)
              DropdownMenuItem(
                value: trial,
                child: Text(
                  s.probeDialect(trial),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (trial) => setState(() => _configure(trial)),
        ),
      ],
      if (_plan.choices.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(
          ProbeDialogStrings(s.isChinese).compareSettings,
          style: theme.textTheme.titleSmall,
        ),
        if (_plan.choices.length > ProbePlan.maxChoices)
          Text(
            ProbeDialogStrings(s.isChinese).swapSetting,
            style: theme.textTheme.bodySmall,
          ),
        const SizedBox(height: 6),
        for (final choice in _plan.choices)
          CheckboxListTile(
            key: ValueKey(
              choice.field == null
                  ? 'probe-provider-default'
                  : 'probe-choice-${choice.value}',
            ),
            value: _selected.contains(choice),
            onChanged:
                _selected.contains(choice) ||
                    _selected.length < ProbePlan.maxChoices
                ? (checked) => setState(() {
                    if (checked == true) {
                      _selected.add(choice);
                    } else {
                      _selected.remove(choice);
                    }
                  })
                : null,
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(
              s.probeChoice(choice),
              style: theme.textTheme.bodyMedium,
            ),
            subtitle: Text(
              choice.wire.isEmpty
                  ? (ProbeDialogStrings(s.isChinese).omitReasoning)
                  : choice.wire,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    ];
  }
}

class _ProbeResult extends ConsumerWidget {
  const _ProbeResult({required this.report});
  final ProbeReport report;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final palette = theme.colorScheme;
    final date = report.at.toLocal().toString().split('.').first;
    final n = report.requestCount;
    Widget badge(ProbeStatus status) {
      final (icon, color) = switch (status) {
        ProbeStatus.verified => (Icons.check_circle_outline, palette.primary),
        ProbeStatus.rejected => (Icons.block_rounded, palette.error),
        ProbeStatus.suspected => (
          Icons.warning_amber_rounded,
          palette.tertiary,
        ),
        ProbeStatus.unknown => (
          Icons.help_outline_rounded,
          palette.onSurfaceVariant,
        ),
      };
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              s.probeStatus(status),
              style: theme.textTheme.labelLarge?.copyWith(color: color),
            ),
          ),
        ],
      );
    }

    String comparison(ProbeCheck check) => [
      s.probeChoice(check.first.choice),
      if (check.second != null) s.probeChoice(check.second!.choice),
    ].join(' / ');
    final explanations = <(ProbeStatus, String), List<String>>{};
    for (final check in report.checks) {
      explanations
          .putIfAbsent((check.status, s.probeExplanation(check)), () => [])
          .add(comparison(check));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          runSpacing: 5,
          spacing: 10,
          children: [
            badge(report.status),
            Text(
              ProbeDialogStrings(s.isChinese).previousCheck(date, n),
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
        const SizedBox(height: 14),
        DecoratedBox(
          decoration: BoxDecoration(
            color: palette.surfaceContainerLow,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  ProbeDialogStrings(s.isChinese).reasoningByTask,
                  style: theme.textTheme.titleSmall,
                ),
                for (final row in report.rows) ...[
                  const Divider(height: 18),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Text(s.probeChoice(row.choice)),
                      Text(
                        [
                          for (var i = 0; i < ProbePlan.questions; i++)
                            row.samples
                                    .elementAtOrNull(i)
                                    ?.tokens
                                    ?.toString() ??
                                '—',
                        ].join(' / '),
                        style: theme.textTheme.titleSmall,
                      ),
                    ],
                  ),
                  if (row.choice.wire.isNotEmpty)
                    Text(
                      row.choice.wire,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: palette.onSurfaceVariant,
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        for (final entry in explanations.entries) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                entry.value.join(ProbeDialogStrings(s.isChinese).separator),
                style: theme.textTheme.titleSmall,
              ),
              badge(entry.key.$1),
            ],
          ),
          const SizedBox(height: 3),
          Text(entry.key.$2, style: theme.textTheme.bodyMedium),
        ],
        const SizedBox(height: 14),
        Text(s.probeScope, style: theme.textTheme.bodySmall),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(
            ProbeDialogStrings(s.isChinese).evaluation,
            style: theme.textTheme.labelLarge,
          ),
          children: [Text(s.probeThresholds, style: theme.textTheme.bodySmall)],
        ),
      ],
    );
  }
}
