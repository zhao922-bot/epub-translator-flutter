import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../../shared/localization/app_strings.dart';
import '../../application/translation_dashboard_controller.dart';
import '../../../../shared/localization/batch_action_strings.dart';

final revealBatchProvider = StateProvider<int>((ref) => 0);

/// Confirmation itself never starts the queue, even when credentials are set.
Future<bool> confirmBatchImport(
  BuildContext context, {
  required List<BatchFile> files,
  required AppStrings strings,
  String? draftSummary,
}) async {
  final zh = strings.isChinese;
  final ready = files.where((f) => f.status == BatchFileStatus.ready).length;
  final duplicate = files
      .where((f) => f.status == BatchFileStatus.duplicate)
      .length;
  final unavailable = files.length - ready - duplicate;
  final description = BatchActionStrings(
    zh,
  ).importSummary(files.length, ready, duplicate, unavailable);
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            draftSummary == null
                ? (BatchActionStrings(zh).addToQueue)
                : (BatchActionStrings(zh).reviewDraftAction),
          ),
          content: SizedBox(
            width: 480,
            child: ListView(
              shrinkWrap: true,
              children: [
                Text(
                  description,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                if (draftSummary != null) Text(draftSummary),
                const SizedBox(height: 6),
                Text(BatchActionStrings(zh).importHint),
                for (final f in files)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      f.status == BatchFileStatus.ready
                          ? Icons.check_circle_outline
                          : Icons.info_outline,
                    ),
                    title: Text(
                      f.input.isEmpty ? '—' : path.basename(f.input),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(switch (f.status) {
                          BatchFileStatus.ready => BatchActionStrings(zh).ready,
                          BatchFileStatus.duplicate => BatchActionStrings(
                            zh,
                          ).duplicate,
                          BatchFileStatus.unsupported => BatchActionStrings(
                            zh,
                          ).invalidEpub,
                          BatchFileStatus.unavailable => BatchActionStrings(
                            zh,
                          ).unavailable,
                        }),
                        if (f.input.isNotEmpty)
                          Text(
                            path.dirname(f.input),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('cancel-batch-import'),
              onPressed: () => Navigator.pop(context, false),
              child: Text(strings.dialogCancel),
            ),
            FilledButton(
              key: const ValueKey('confirm-batch-import'),
              onPressed: ready == 0 ? null : () => Navigator.pop(context, true),
              child: Text(BatchActionStrings(zh).addBooks(ready)),
            ),
          ],
        ),
      ) ??
      false;
}
