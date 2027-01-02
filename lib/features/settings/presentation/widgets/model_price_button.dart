import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/domain/models/model_pricing.dart';
import '../../application/settings_controller.dart';
import '../../../../shared/localization/model_setup_strings.dart';

class ModelPriceButton extends ConsumerWidget {
  const ModelPriceButton({super.key, required this.enabled});
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = ref.watch(appStringsProvider).isChinese;
    final config = ref.watch(settingsProvider);
    final price = config.pricing;
    final label = ModelSetupStrings(zh).prices;
    return TextButton.icon(
      icon: const Icon(Icons.payments_outlined),
      label: Text(
        price == null
            ? label
            : '$label · ${price.currency} ${price.input} / ${price.output}',
      ),
      onPressed:
          !enabled ||
              config.model.trim().isEmpty ||
              config.apiBaseUrl.trim().isEmpty
          ? null
          : () => editCurrentModelPrice(context, ref),
    );
  }
}

/// Shared by API settings and the workbench so editing prices never loses the
/// selection or changes the model that the estimate belongs to.
Future<void> editCurrentModelPrice(BuildContext context, WidgetRef ref) async {
  final zh = ref.read(appStringsProvider).isChinese;
  final config = ref.read(settingsProvider);
  final price = config.pricing;
  if (config.model.trim().isEmpty || config.apiBaseUrl.trim().isEmpty) return;
  final result = await showDialog<({ModelPricing? price})>(
    context: context,
    builder: (_) => _PriceDialog(zh: zh, model: config.model, initial: price),
  );
  if (result == null || !context.mounted) return;
  final saved = await ref
      .read(settingsProvider.notifier)
      .setModelPrice(config.pricingKey, result.price);
  if (!saved && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ModelSetupStrings(zh).pricesSaveFailed)),
    );
  }
}

class _PriceDialog extends StatefulWidget {
  const _PriceDialog({
    required this.zh,
    required this.model,
    required this.initial,
  });
  final bool zh;
  final String model;
  final ModelPricing? initial;
  @override
  State<_PriceDialog> createState() => _PriceDialogState();
}

class _PriceDialogState extends State<_PriceDialog> {
  final _form = GlobalKey<FormState>();
  late String _currency = widget.initial?.currency ?? 'CNY';
  late final _rates = [
    widget.initial?.input,
    widget.initial?.output,
    widget.initial?.cachedInput,
  ];

  @override
  Widget build(BuildContext context) {
    final zh = widget.zh;
    final labels = ModelSetupStrings(zh).pricesLabels;
    return AlertDialog(
      title: Text(widget.model),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(ModelSetupStrings(zh).pricesHint),
              DropdownButtonFormField<String>(
                initialValue: _currency,
                items: [
                  for (final c in ['CNY', 'USD'])
                    DropdownMenuItem(value: c, child: Text(c)),
                ],
                onChanged: (value) {
                  if (value != null) _currency = value;
                },
              ),
              for (var i = 0; i < 3; i++)
                TextFormField(
                  initialValue: _rates[i]?.toString(),
                  decoration: InputDecoration(labelText: labels[i]),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: (raw) {
                    final value = raw?.trim() ?? '';
                    if (i == 2 && value.isEmpty) return null;
                    final rate = double.tryParse(value);
                    return ModelPricing.validRate(rate)
                        ? null
                        : (ModelSetupStrings(zh).pricesInvalid);
                  },
                  onSaved: (raw) =>
                      _rates[i] = double.tryParse(raw?.trim() ?? ''),
                ),
            ],
          ),
        ),
      ),
      actions: [
        if (widget.initial != null)
          TextButton(
            onPressed: () =>
                Navigator.pop(context, (price: null as ModelPricing?)),
            child: Text(ModelSetupStrings(zh).clearPrices),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(ModelSetupStrings(zh).cancel),
        ),
        FilledButton(
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            _form.currentState!.save();
            Navigator.pop(context, (
              price: ModelPricing(
                currency: _currency,
                input: _rates[0]!,
                output: _rates[1]!,
                cachedInput: _rates[2],
              ),
            ));
          },
          child: Text(ModelSetupStrings(zh).save),
        ),
      ],
    );
  }
}
