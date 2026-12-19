import 'package:flutter/material.dart';

import '../../../../shared/localization/app_strings.dart';
import '../preview_strings.dart';

/// Indexes are in reading order. Normal browsing can also leave the cursor
/// between two flagged chapters or blocks.
class WarningNavigation extends StatelessWidget {
  const WarningNavigation({
    super.key,
    required this.strings,
    required this.indices,
    required this.current,
    required this.onSelect,
    this.blocks = false,
    this.onOpenBlock,
  });

  final AppStrings strings;
  final List<int> indices;
  final int current;
  final ValueChanged<int> onSelect;
  final bool blocks;
  final VoidCallback? onOpenBlock;

  @override
  Widget build(BuildContext context) {
    final position = indices.indexOf(current);
    final previous = indices.lastIndexWhere((index) => index < current);
    final next = indices.indexWhere((index) => index > current);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IconButton(
          tooltip: strings.previousWarning,
          onPressed: previous < 0 ? null : () => onSelect(indices[previous]),
          icon: const Icon(Icons.chevron_left),
        ),
        Semantics(
          liveRegion: true,
          child: Text(
            strings.warningPosition(
              position < 0 ? null : position + 1,
              indices.length,
              blocks: blocks,
            ),
          ),
        ),
        IconButton(
          tooltip: strings.nextWarning,
          onPressed: next < 0 ? null : () => onSelect(indices[next]),
          icon: const Icon(Icons.chevron_right),
        ),
        if (onOpenBlock != null)
          TextButton.icon(
            onPressed: onOpenBlock,
            icon: const Icon(Icons.find_in_page_outlined),
            label: Text(strings.openWarningBlock),
          ),
      ],
    );
  }
}
