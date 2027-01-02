import 'package:flutter/material.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../application/translation_dashboard_controller.dart';
import 'batch_import_dialog.dart';
import '../../../../shared/localization/batch_action_strings.dart';

class BatchDraftControls extends StatelessWidget {
  const BatchDraftControls({
    super.key,
    required this.queue,
    required this.strings,
    required this.idle,
  });

  final BatchQueue queue;
  final AppStrings strings;
  final bool idle;

  Future<void> _review(BuildContext context) async {
    final review = await queue.reviewDraft();
    if (!context.mounted || review == null) return;
    final zh = strings.isChinese;
    final draft = review.draft;
    String limit(int n) => n > 0 ? '$n' : (BatchActionStrings(zh).unlimited);
    final folder = review.output.isEmpty
        ? (BatchActionStrings(zh).automatic)
        : review.output;
    final summary = [
      if (review.modelChanged) BatchActionStrings(zh).endpointChanged,
      if (!review.apiReady) BatchActionStrings(zh).setupApi,
      if (review.outputChanged) BatchActionStrings(zh).outputChanged,
      BatchActionStrings(zh).currentOutput(folder),
      if (!review.outputAvailable) BatchActionStrings(zh).folderUnavailable,
      if (review.bookLimitChanged) BatchActionStrings(zh).bookLimitChanged,
      BatchActionStrings(
        zh,
      ).limits(limit(review.bookLimit), limit(draft.limit)),
      BatchActionStrings(zh).lastUsage(draft.spent),
      if (draft.limit > 0 && draft.spent >= draft.limit)
        BatchActionStrings(zh).exhausted,
      BatchActionStrings(zh).draftOmissions,
    ].join('\n');
    final restore = await confirmBatchImport(
      context,
      files: review.files,
      strings: strings,
      draftSummary: summary,
    );
    if (!context.mounted || !restore) return;
    if (!queue.restoreDraft(review)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(BatchActionStrings(zh).draftChanged)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = strings.isChinese;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (queue.draftError)
          Text(
            BatchActionStrings(zh).draftReadFailed,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (queue.hasDraft || queue.draftError && !queue.keepingDraft)
          Wrap(
            spacing: 6,
            children: [
              if (queue.hasDraft && queue.entries.isEmpty)
                OutlinedButton(
                  key: const ValueKey('review-batch-draft'),
                  onPressed: idle ? () => _review(context) : null,
                  child: Text(BatchActionStrings(zh).reviewDraft),
                ),
              if (queue.hasDraft && queue.entries.isNotEmpty)
                Text(BatchActionStrings(zh).restoreDraft),
              TextButton(
                onPressed: idle ? () => queue.keepDraft(false) : null,
                child: Text(BatchActionStrings(zh).removeDraft),
              ),
            ],
          )
        else if (queue.current != null)
          SwitchListTile(
            key: const ValueKey('keep-batch-draft'),
            contentPadding: EdgeInsets.zero,
            title: Text(BatchActionStrings(zh).keepQueue),
            subtitle: Text(BatchActionStrings(zh).keepQueueHint),
            value: queue.keepingDraft,
            onChanged: idle ? queue.keepDraft : null,
          ),
      ],
    );
  }
}
