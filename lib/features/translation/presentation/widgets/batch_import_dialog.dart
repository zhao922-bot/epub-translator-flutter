import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../../shared/localization/app_strings.dart';
import '../../application/translation_dashboard_controller.dart';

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
  final description = zh
      ? '共 ${files.length} 项 · 可加入 $ready · 重复 $duplicate · 不可用 $unavailable'
      : '${files.length} ${files.length == 1 ? 'file' : 'files'} · $ready ready · $duplicate ${duplicate == 1 ? 'duplicate' : 'duplicates'} · $unavailable unavailable';
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            draftSummary == null
                ? (zh ? '加入批量队列' : 'Add to batch queue')
                : (zh ? '检查队列草稿' : 'Review saved queue'),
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
                Text(
                  zh
                      ? '只加入可用的 EPUB，不会自动翻译。'
                      : 'Only available EPUBs will be added. Translation will not start.',
                ),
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
                          BatchFileStatus.ready => zh ? '可加入' : 'Ready to add',
                          BatchFileStatus.duplicate =>
                            zh ? '重复文件' : 'Duplicate',
                          BatchFileStatus.unsupported =>
                            zh ? '不是 EPUB 文件' : 'Not an EPUB',
                          BatchFileStatus.unavailable =>
                            zh ? '文件不可用' : 'File unavailable',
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
              child: Text(zh ? '加入 $ready 本' : 'Add $ready to queue'),
            ),
          ],
        ),
      ) ??
      false;
}
