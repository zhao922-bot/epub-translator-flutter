import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/review_strings.dart';
import '../../../../shared/platform/platform_utils.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/infrastructure/edition_opener.dart';
import '../../../translation/infrastructure/edition_store.dart';

class EditionsButton extends ConsumerWidget {
  const EditionsButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    return TextButton.icon(
      icon: const Icon(Icons.library_books_outlined, size: 18),
      label: Text(strings.isChinese ? '译本' : 'Editions'),
      onPressed: () {
        final container = ProviderScope.containerOf(context, listen: false);
        showDialog<void>(
          context: context,
          builder: (_) => EditionsDialog(
            strings: strings,
            load: () {
              final state = container.read(translationDashboardProvider);
              return const EditionStore().load([
                ?state.job,
                ...state.jobHistory,
              ]);
            },
          ),
        );
      },
    );
  }
}

class EditionsDialog extends StatefulWidget {
  const EditionsDialog({super.key, required this.strings, required this.load});

  final AppStrings strings;
  final Future<List<Edition>> Function() load;

  @override
  State<EditionsDialog> createState() => _EditionsDialogState();
}

class _EditionsDialogState extends State<EditionsDialog> {
  late Future<List<Edition>> _load = widget.load();
  final _searchController = TextEditingController();
  String _query = '';
  bool get zh => widget.strings.isChinese;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
    child: SizedBox(
      width: 680,
      height: 640,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    zh ? '译本' : 'Editions',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: zh ? '刷新' : 'Refresh',
                  onPressed: () {
                    setState(() {
                      _load = widget.load();
                    });
                  },
                  icon: const Icon(Icons.refresh),
                ),
                const CloseButton(),
              ],
            ),
          ),
          Expanded(
            child: FutureBuilder(
              future: _load,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: Text(
                      zh
                          ? '无法读取译本。请刷新重试。'
                          : 'Could not load editions. Refresh to retry.',
                    ),
                  );
                }
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                final records = snapshot.requireData;
                if (records.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        zh
                            ? '翻译完成或本地导出后，译本会显示在这里。'
                            : 'Completed translations and local exports will appear here.',
                      ),
                    ),
                  );
                }
                final groups = <String, List<Edition>>{};
                for (final record in records) {
                  if (_query.isEmpty ||
                      record.sourcePath.toLowerCase().contains(_query) ||
                      record.outputPath.toLowerCase().contains(_query)) {
                    (groups[record.sourceKey] ??= []).add(record);
                  }
                }
                final rows = [for (final group in groups.values) ...group];
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextField(
                        controller: _searchController,
                        decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.search),
                          hintText: zh
                              ? '搜索原书或译本路径'
                              : 'Search source or edition paths',
                          suffixIcon: _query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: zh ? '清除搜索' : 'Clear search',
                                  icon: const Icon(Icons.clear),
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() => _query = '');
                                  },
                                ),
                        ),
                        onChanged: (text) =>
                            setState(() => _query = text.trim().toLowerCase()),
                      ),
                    ),
                    Expanded(
                      child: rows.isEmpty
                          ? Center(
                              child: Text(
                                zh ? '没有匹配的译本' : 'No matching editions',
                              ),
                            )
                          : ListView.builder(
                              key: ValueKey(_query),
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                              itemCount: rows.length,
                              itemBuilder: (context, index) {
                                final edition = rows[index];
                                final group = groups[edition.sourceKey]!;
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (edition == group.first) ...[
                                      const SizedBox(height: 16),
                                      Text(
                                        '${path.basename(edition.sourcePath)} · ${group.length}',
                                        style: Theme.of(
                                          context,
                                        ).textTheme.titleMedium,
                                      ),
                                      SelectableText(
                                        path.dirname(edition.sourcePath),
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                      const SizedBox(height: 6),
                                    ],
                                    _EditionCard(
                                      key: ObjectKey(edition),
                                      edition: edition,
                                      strings: widget.strings,
                                    ),
                                  ],
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}

class _EditionCard extends StatefulWidget {
  const _EditionCard({super.key, required this.edition, required this.strings});
  final Edition edition;
  final AppStrings strings;

  @override
  State<_EditionCard> createState() => _EditionCardState();
}

class _EditionCardState extends State<_EditionCard> {
  late Future<EditionStatus> _status = widget.edition.status();
  bool _opening = false, _failed = false;

  Future<void> _open() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _failed = false;
    });
    try {
      final status = await widget.edition.status(verify: true);
      if (!mounted) return;
      if (status == EditionStatus.present ||
          status == EditionStatus.unverified) {
        await openEditionFile(widget.edition.outputPath);
      } else {
        _status = Future.value(status);
      }
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.edition;
    final s = widget.strings;
    final zh = s.isChinese;
    final theme = Theme.of(context);
    final title = [
      if (e.legacy)
        zh ? '历史任务 · 版式未知' : 'Job history · Unknown format'
      else ...[
        e.bilingual! ? s.reviewBilingual : s.translatedOnly,
        ?e.language,
        if (!e.localExport)
          zh ? '初译版' : 'Initial translation'
        else if (e.edited > 0)
          zh ? '人工修改版' : 'Manually edited'
        else if (e.reviewed > 0 || e.accepted > 0)
          zh ? '复核版' : 'Review export'
        else
          zh ? '本地导出' : 'Local export',
      ],
    ].join(' · ');
    final details = [
      if (e.created != null) e.created.toString().substring(0, 16),
      if (e.accepted > 0)
        zh ? '采纳 ${e.accepted} 条建议' : '${e.accepted} suggestions accepted',
      if (e.edited > 0) zh ? '人工修改 ${e.edited} 段' : '${e.edited} edited',
      if (e.reviewed > 0)
        zh ? '人工核对 ${e.reviewed} 段' : '${e.reviewed} manually checked',
    ].join(' · ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleSmall),
            if (details.isNotEmpty)
              Text(details, style: theme.textTheme.bodySmall),
            const SizedBox(height: 6),
            SelectableText(e.outputPath, style: theme.textTheme.bodySmall),
            FutureBuilder(
              future: _status,
              builder: (context, snapshot) {
                final status = snapshot.data;
                final warning = switch (status) {
                  EditionStatus.missing =>
                    zh ? '文件已移动或丢失' : 'File moved or missing',
                  EditionStatus.changed =>
                    zh ? '文件已被覆盖或修改' : 'File replaced or modified',
                  EditionStatus.unavailable =>
                    zh ? '文件不可用' : 'File unavailable',
                  EditionStatus.unverified =>
                    zh
                        ? '无法核实当前文件是否为当时的译本。'
                        : 'The current file may differ from the original export.',
                  _ => null,
                };
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (warning != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(
                          warning,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ),
                    if (_failed)
                      Text(
                        s.reviewOpenFailed,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    if (status == EditionStatus.present ||
                        status == EditionStatus.unverified)
                      TextButton.icon(
                        onPressed: _opening ? null : _open,
                        icon: Icon(
                          PlatformUtils.isAndroid
                              ? Icons.share_outlined
                              : Icons.open_in_new,
                          size: 18,
                        ),
                        label: Text(
                          _opening
                              ? (zh ? '正在核对文件…' : 'Checking file…')
                              : PlatformUtils.isAndroid
                              ? s.shareChooserTitle
                              : s.openEpub,
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
