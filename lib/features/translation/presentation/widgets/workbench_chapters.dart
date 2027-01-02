import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../preview/domain/models/preview_chapter.dart';
import '../../../preview/presentation/widgets/chapter_checklist.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../domain/models/chapter_selection_preset.dart';
import '../../domain/models/inspected_chapter.dart';
import '../../../../shared/localization/workbench_action_strings.dart';

/// A sheet owns its edits until confirmation. The wide, always-visible
/// checklist edits the active selection directly and refreshes the estimate.
Future<void> chooseBookChapters(
  BuildContext context,
  WidgetRef ref,
  AppStrings strings,
) async {
  final state = ref.read(translationDashboardProvider);
  final original = state.inspectedChapters;
  if (original.isEmpty || state.isRunActive) return;
  final selection = await showModalBottomSheet<Set<String>>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .9,
        child: WorkbenchChapters(chapters: original, strings: strings),
      ),
    ),
  );
  if (selection != null &&
      context.mounted &&
      identical(
        original,
        ref.read(translationDashboardProvider).inspectedChapters,
      )) {
    ref
        .read(translationDashboardProvider.notifier)
        .selectChapterPaths(selection);
  }
}

class WorkbenchChapters extends StatefulWidget {
  const WorkbenchChapters({
    super.key,
    required this.chapters,
    required this.strings,
    this.onChanged,
  });
  final List<InspectedChapter> chapters;
  final AppStrings strings;
  final ValueChanged<Set<String>>? onChanged;

  @override
  State<WorkbenchChapters> createState() => _WorkbenchChaptersState();
}

class _WorkbenchChaptersState extends State<WorkbenchChapters> {
  bool _warningsOnly = false;
  Set<String>? _draft;

  void _update(Set<String> selection) {
    if (widget.onChanged case final onChanged?) {
      onChanged(selection);
    } else {
      setState(() => _draft = selection);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final items = widget.chapters;
    final selection =
        _draft ??
        {
          for (final ch in items)
            if (ch.includeInTranslation) ch.path,
        };
    final count = selection.length;
    final sheet = widget.onChanged == null;
    void toggle(String path, bool include) {
      final next = {...selection};
      if (include) {
        next.add(path);
      } else {
        next.remove(path);
      }
      _update(next);
    }

    final list = ChapterChecklist(
      // Only use metadata. Opening the checklist should not decode or retain
      // the text of a second copy of a large book.
      chapters: [
        for (final ch in items)
          PreviewChapter(
            path: ch.path,
            title: ch.title,
            body: '',
            category: ch.categoryLabel,
            recommendedForTranslation: ch.recommendedForTranslation,
            includeInTranslation: selection.contains(ch.path),
            blockCount: ch.blocks.length,
            translatedBlockCount: 0,
            degradedBlockCount: ch.degradedBlockCount,
            reviewWarningBlockCount: ch.reviewWarningBlockCount,
          ),
      ],
      selectedIndex: -1,
      selectedBlocks: items
          .where((c) => selection.contains(c.path))
          .fold<int>(0, (sum, ch) => sum + ch.blocks.length),
      strings: strings,
      enabled: true,
      warningsOnly: _warningsOnly,
      onWarningsOnlyChanged: (value) => setState(() => _warningsOnly = value),
      onSelect: (i) {
        final ch = items[i];
        if (ch.blocks.isNotEmpty) toggle(ch.path, !selection.contains(ch.path));
      },
      onToggle: toggle,
      onReset: () => _update({
        for (final ch in items)
          if (ch.recommendedForTranslation && ch.blocks.isNotEmpty) ch.path,
      }),
      onPreset: (preset) => _update({
        for (final ch in preset.apply(items))
          if (ch.includeInTranslation) ch.path,
      }),
    );
    if (!sheet) return PrimaryScrollController.none(child: list);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: [
            Expanded(child: list),
            const Divider(),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Flexible(
                    child: TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(strings.dialogCancel),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(context, selection),
                      child: Text(
                        WorkbenchActionStrings(
                          strings.isChinese,
                        ).confirmChapters(count),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
