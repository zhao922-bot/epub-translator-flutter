import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../application/settings_controller.dart';
import 'settings_copy.dart';

class SettingsReasoningControls extends ConsumerWidget {
  const SettingsReasoningControls({
    super.key,
    required this.enabled,
    this.commitPendingApiFields,
  });

  final bool enabled;
  final Future<bool> Function()? commitPendingApiFields;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(
      settingsProvider.select(
        (c) => (
          c.apiProviderSelection,
          c.apiBaseUrl,
          c.model,
          c.reasoningEffort,
          c.thinkingMode,
          c.customReasoning,
          c.modelReasoning,
          c.tokenSavingMode,
        ),
      ),
    );
    final config = ref.read(settingsProvider);
    final controller = ref.read(settingsProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    final capabilities = config.capabilities;
    final custom = config.customReasoning;
    final matching = custom != null && capabilities.acceptsSavedCustom;
    final current = config.reasoningEffort;
    final namedLevel =
        matching &&
        custom.field == capabilities.effortField &&
        capabilities.additionalEfforts.contains(custom.value);
    final efforts = [
      ModelReasoningEffort.automatic,
      ModelReasoningEffort.providerDefault,
      ...ModelReasoningEffort.wireValues.where(
        capabilities.supportedEfforts.contains,
      ),
      if (matching && !namedLevel) ModelReasoningEffort.custom,
    ];
    final ready =
        enabled &&
        config.apiBaseUrl.trim().isNotEmpty &&
        config.model.trim().isNotEmpty;
    final hasLevels =
        capabilities.supportedEfforts.isNotEmpty ||
        capabilities.additionalEfforts.isNotEmpty;
    final onlySwitch =
        capabilities.supportsThinkingSwitch &&
        !hasLevels &&
        current != ModelReasoningEffort.custom;
    final showMode =
        onlySwitch ||
        (capabilities.supportsThinkingSwitch &&
            current != ModelReasoningEffort.providerDefault &&
            (current != ModelReasoningEffort.custom ||
                (matching && custom.field == capabilities.effortField)));
    final off =
        showMode &&
        current != ModelReasoningEffort.providerDefault &&
        config.thinkingMode == ModelThinkingMode.disabled;
    final routerBudget = capabilities.supportsRouterBudget;
    final options = strings.reasoningOptions(
      capabilities,
      info: config.advertisedEfforts,
    );
    final configurable = options.isEmpty && !config.automaticThinkingDisabled;
    if (!hasLevels &&
        !capabilities.supportsThinkingSwitch &&
        !routerBudget &&
        (capabilities.requiresThinking || config.advertisedEfforts != null)) {
      return Row(
        children: [
          const Icon(Icons.lock_outline_rounded, size: 17),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              capabilities.requiresThinking
                  ? options
                  : strings.isChinese
                  ? '此模型未提供可调的思考档位。'
                  : 'No adjustable reasoning levels for this model.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      );
    }

    String help() {
      if (off && !onlySwitch) return strings.thinkingOffBody;
      if (current == ModelReasoningEffort.providerDefault) {
        return strings.providerDefaultReasoningBody;
      }
      if (current == ModelReasoningEffort.custom && matching && !namedLevel) {
        return '${custom.field.wireLabel} = ${custom.value}';
      }
      if (config.automaticThinkingDisabled) {
        return strings.automaticThinkingOffBody;
      }
      if (configurable) {
        if (capabilities.effectiveReasoningEffort != null) {
          return 'reasoning_effort = ${capabilities.effectiveReasoningEffort}';
        }
        return strings.unverifiedReasoningBody;
      }
      if (current == ModelReasoningEffort.automatic &&
          capabilities.bodyUsesLowerReasoning) {
        return '$options · ${strings.automaticReasoningBody}';
      }
      return onlySwitch ? '' : options;
    }

    final hint = help();

    // Text fields commit on blur or after a debounce. Ignore a stale popup
    // selection if flushing the typed URL or model changed the active route.
    Future<bool> prepare() async {
      FocusManager.instance.primaryFocus?.unfocus();
      if (await commitPendingApiFields?.call() == false || !context.mounted) {
        return false;
      }
      if (!await controller.flushSliderChanges() || !context.mounted) {
        return false;
      }
      return !ref.read(translationDashboardProvider).isRunActive &&
          ref.read(settingsProvider).reasoningRoute == config.reasoningRoute;
    }

    Future<void> configure() async {
      if (!await prepare() || !context.mounted) return;
      final parameters = await showDialog<CustomReasoningParameters>(
        context: context,
        builder: (_) => _CustomReasoningDialog(
          strings: strings,
          baseUrl: config.apiBaseUrl,
          model: config.model,
          existing: matching && (!routerBudget || custom.field.isBudget)
              ? custom
              : null,
          initialField: routerBudget
              ? CustomReasoningField.routerBudget
              : capabilities.effortField,
          budgetOnly: routerBudget,
        ),
      );
      if (context.mounted &&
          parameters != null &&
          !ref.read(translationDashboardProvider).isRunActive) {
        await controller.setCustomReasoning(parameters);
      }
    }

    Future<void> chooseEffort(Object? value) async {
      if (value == null || !await prepare()) return;
      if (value is ModelReasoningEffort) {
        await controller.setReasoningEffort(value);
      } else if (value is String &&
          capabilities.additionalEfforts.contains(value)) {
        final parameters = CustomReasoningParameters.forEndpoint(
          baseUrl: config.apiBaseUrl,
          model: config.model,
          field: capabilities.effortField,
          value: value,
        );
        if (parameters != null) await controller.setCustomReasoning(parameters);
      }
    }

    // A new named level belongs in the same menu as the built-in levels.
    Widget effortMenu<T extends Object>(List<T> choices, T selected) {
      final available = choices.contains(selected);
      return DropdownButtonFormField<T>(
        key: ValueKey((
          'reasoning',
          config.reasoningRoute,
          selected,
          choices.join(','),
        )),
        initialValue: available ? selected : null,
        hint: available
            ? null
            : Text(
                strings.savedReasoningChoice(current),
                overflow: TextOverflow.ellipsis,
              ),
        isExpanded: true,
        decoration: InputDecoration(
          labelText: strings.modelReasoningEffort,
          isDense: true,
          prefixIcon: const Icon(Icons.psychology_outlined),
        ),
        items: [
          for (final choice in choices)
            DropdownMenuItem<T>(
              value: choice,
              child: Text(
                choice is ModelReasoningEffort
                    ? strings.reasoningEffortLabel(choice)
                    : choice.toString(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: ready ? chooseEffort : null,
      );
    }

    final effortPicker = capabilities.additionalEfforts.isEmpty
        ? effortMenu(efforts, current)
        : effortMenu<Object>(
            [...efforts, ...capabilities.additionalEfforts],
            current == ModelReasoningEffort.custom && namedLevel
                ? custom.value
                : current,
          );
    final modePicker = DropdownButtonFormField<ModelThinkingMode>(
      key: ValueKey(('thinking', config.reasoningRoute, config.thinkingMode)),
      initialValue: current == ModelReasoningEffort.providerDefault
          ? ModelThinkingMode.automatic
          : config.thinkingMode,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: strings.thinkingMode,
        prefixIcon: onlySwitch || off
            ? const Icon(Icons.psychology_outlined)
            : null,
        isDense: true,
      ),
      items: [
        for (final mode in ModelThinkingMode.values)
          DropdownMenuItem(
            value: mode,
            child: Text(
              strings.thinkingModeLabel(mode),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: ready
          ? (mode) async {
              if (mode != null && await prepare()) {
                await controller.setThinkingMode(mode);
              }
            }
          : null,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (routerBudget && !hasLevels && !matching)
          const SizedBox.shrink()
        else if (onlySwitch || off)
          modePicker
        else if (!showMode)
          effortPicker
        else
          LayoutBuilder(
            builder: (context, box) {
              if (box.maxWidth >= 510 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 18) {
                return Row(
                  children: [
                    Expanded(flex: 3, child: effortPicker),
                    const SizedBox(width: 10),
                    Expanded(flex: 2, child: modePicker),
                  ],
                );
              }
              return Column(
                children: [
                  modePicker,
                  const SizedBox(height: 12),
                  effortPicker,
                ],
              );
            },
          ),
        if (hint.isNotEmpty) ...[
          const SizedBox(height: 5),
          Text(
            hint,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        if (onlySwitch &&
            config.tokenSavingMode &&
            (capabilities.bodyUsesLowerReasoning ||
                current == ModelReasoningEffort.providerDefault))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: ready
                  ? () async {
                      if (await prepare()) {
                        await controller.setReasoningEffort(
                          current == ModelReasoningEffort.providerDefault
                              ? ModelReasoningEffort.automatic
                              : ModelReasoningEffort.providerDefault,
                        );
                      }
                    }
                  : null,
              child: Text(
                strings.reasoningEffortLabel(
                  current == ModelReasoningEffort.providerDefault
                      ? ModelReasoningEffort.automatic
                      : ModelReasoningEffort.providerDefault,
                ),
              ),
            ),
          ),
        if (configurable || routerBudget)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: routerBudget
                  ? const ValueKey('settings-reasoning-budget')
                  : null,
              onPressed: ready ? configure : null,
              child: Text(
                routerBudget
                    ? strings.reasoningBudget
                    : strings.configureCustomReasoning,
              ),
            ),
          ),
      ],
    );
  }
}

class _CustomReasoningDialog extends StatefulWidget {
  const _CustomReasoningDialog({
    required this.strings,
    required this.baseUrl,
    required this.model,
    this.existing,
    required this.initialField,
    required this.budgetOnly,
  });

  final AppStrings strings;
  final String baseUrl;
  final String model;
  final CustomReasoningParameters? existing;
  final CustomReasoningField initialField;
  final bool budgetOnly;

  @override
  State<_CustomReasoningDialog> createState() => _CustomReasoningDialogState();
}

class _CustomReasoningDialogState extends State<_CustomReasoningDialog> {
  late CustomReasoningField _field =
      widget.existing?.field ?? widget.initialField;
  late String _value =
      widget.existing?.value ??
      (widget.budgetOnly ? '' : ModelReasoningEffort.low.name);

  late bool _manualEffort =
      _field.isEffort &&
      !ModelReasoningEffort.wireValues.any((e) => e.name == _value);

  void _setField(CustomReasoningField field) {
    setState(() {
      _field = field;
      _manualEffort = false;
      _value = field.isEffort
          ? ModelReasoningEffort.low.name
          : field.isBudget
          ? ''
          : ModelThinkingMode.enabled.name;
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final choice = CustomReasoningParameters.forEndpoint(
      baseUrl: widget.baseUrl,
      model: widget.model,
      field: _field,
      value: _value,
    );
    return AlertDialog(
      title: Text(
        widget.budgetOnly
            ? strings.reasoningBudget
            : strings.configureCustomReasoning,
      ),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.budgetOnly)
                Text(
                  strings.isChinese
                      ? '仅为当前模型分配思考 Token。实际预算会为正文输出保留空间。'
                      : 'Set reasoning tokens for this model. The request leaves room for the answer.',
                )
              else ...[
                Text(strings.customReasoningBody(widget.model)),
                const SizedBox(height: 12),
                DropdownButtonFormField<CustomReasoningField>(
                  isExpanded: true,
                  initialValue: _field,
                  decoration: InputDecoration(
                    labelText: strings.reasoningParameter,
                  ),
                  items: [
                    for (final field in CustomReasoningField.values)
                      DropdownMenuItem(
                        value: field,
                        child: Text(field.wireLabel),
                      ),
                  ],
                  onChanged: (field) {
                    if (field != null) _setField(field);
                  },
                ),
              ],
              const SizedBox(height: 12),
              if (_field.isBudget)
                TextFormField(
                  key: ValueKey(_field),
                  initialValue: _value,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: strings.reasoningBudget,
                    helperText: strings.numericRange(1, 32768),
                  ),
                  onChanged: (value) => setState(() => _value = value),
                )
              else
                DropdownButtonFormField<String>(
                  key: ValueKey(_field),
                  isExpanded: true,
                  initialValue: _manualEffort ? '' : _value,
                  decoration: InputDecoration(
                    labelText: strings.reasoningValue,
                  ),
                  items: _field.isEffort
                      ? [
                          for (final effort in ModelReasoningEffort.wireValues)
                            DropdownMenuItem(
                              value: effort.name,
                              child: Text(strings.reasoningEffortLabel(effort)),
                            ),
                          DropdownMenuItem(
                            value: '',
                            child: Text(
                              strings.isChinese ? '其他档位…' : 'Other level…',
                            ),
                          ),
                        ]
                      : [
                          for (final mode in const [
                            ModelThinkingMode.enabled,
                            ModelThinkingMode.disabled,
                          ])
                            DropdownMenuItem(
                              value: mode.name,
                              child: Text(strings.thinkingModeLabel(mode)),
                            ),
                        ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() {
                        _manualEffort = value.isEmpty;
                        _value = value;
                      });
                    }
                  },
                ),
              if (_manualEffort) ...[
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: _value,
                  autocorrect: false,
                  enableSuggestions: false,
                  maxLength: 24,
                  decoration: InputDecoration(
                    labelText: strings.isChinese
                        ? '文档中的档位名称'
                        : 'Documented effort value',
                    helperText: strings.isChinese
                        ? '小写英文开头，可含数字、连字符和下划线。'
                        : 'Use lowercase letters, digits, hyphens or underscores.',
                    helperMaxLines: 3,
                  ),
                  onChanged: (value) => setState(() => _value = value),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.cancelRun),
        ),
        FilledButton(
          onPressed: choice == null
              ? null
              : () => Navigator.of(context).pop(choice),
          child: Text(strings.applyCustomReasoning),
        ),
      ],
    );
  }
}
