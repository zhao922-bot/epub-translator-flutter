import 'package:flutter/material.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../application/preview_reading_store.dart';
import '../preview_strings.dart';

class ReadingSettings extends StatelessWidget {
  const ReadingSettings({
    super.key,
    required this.strings,
    required this.store,
    required this.hasTranslation,
  });

  final AppStrings strings;
  final PreviewReadingStore store;
  final bool hasTranslation;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    strings.readingSettings,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const CloseButton(),
              ],
            ),
            if (hasTranslation)
              Wrap(
                spacing: 8,
                children: [
                  for (final mode in ReadingMode.values)
                    ChoiceChip(
                      label: Text(switch (mode) {
                        ReadingMode.source => strings.sourcePreview,
                        ReadingMode.translation => strings.translatedPreview,
                        ReadingMode.bilingual => strings.bilingualOutput,
                      }),
                      selected: store.mode == mode,
                      onSelected: (_) => store.configure(mode: mode),
                    ),
                ],
              )
            else
              Text(strings.noTranslationYet),
            const SizedBox(height: 16),
            _slider(
              strings.readingFontSize,
              store.fontSize,
              28,
              (size) => store.configure(fontSize: size),
            ),
            _slider(
              strings.readingLineHeight,
              store.lineHeight,
              24,
              (height) => store.configure(lineHeight: height),
              factor: 10,
            ),
          ],
        ),
      ),
    ),
  );

  Widget _slider(
    String label,
    int value,
    int max,
    ValueChanged<int> onChanged, {
    int factor = 1,
  }) {
    String display(double v) =>
        (v / factor).toStringAsFixed(factor == 1 ? 0 : 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$label  ${display(value.toDouble())}'),
        Semantics(
          label: label,
          child: Slider(
            value: value.toDouble(),
            min: 12,
            max: max.toDouble(),
            divisions: max - 12,
            semanticFormatterCallback: display,
            onChanged: (v) => onChanged(v.round()),
          ),
        ),
      ],
    );
  }
}
