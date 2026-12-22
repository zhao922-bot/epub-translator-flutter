import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../application/settings_controller.dart';
import '../../infrastructure/glossary_library_store.dart';

final glossaryLibraryStoreProvider = Provider((ref) => GlossaryLibraryStore());

class GlossaryLibraryDialog extends ConsumerStatefulWidget {
  const GlossaryLibraryDialog({
    super.key,
    required this.initialGlossary,
    required this.onApplyGlossary,
  });

  final String initialGlossary;
  final Future<bool> Function(String) onApplyGlossary;

  @override
  ConsumerState<GlossaryLibraryDialog> createState() =>
      _GlossaryLibraryDialogState();
}

class _GlossaryLibraryDialogState extends ConsumerState<GlossaryLibraryDialog> {
  late final _store = ref.read(glossaryLibraryStoreProvider);
  late Future<List<GlossaryLibrary>> _libraries;
  final _search = TextEditingController();
  bool _busy = false;
  bool _prompting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _libraries = _store.list();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _canEdit() =>
      mounted &&
      !ref.read(translationDashboardProvider).isRunActive &&
      ref.read(settingsProvider.notifier).canTestConnection;

  String _errorMessage(bool zh, Object error) => switch (error) {
    GlossaryLibraryError.invalid =>
      zh
          ? '请检查术语库名称（1–64 字符）和内容（非空，不超过 100000 字符），或已达到 100 个上限。'
          : 'Check the library name (1–64 chars) and content (non-empty, max 100,000 chars), or the 100-library limit.',
    GlossaryLibraryError.duplicate =>
      zh
          ? '该术语库名称已存在，请换一个名称或编辑已有术语库。'
          : 'A library with that name already exists. Choose another name or edit it.',
    GlossaryLibraryError.notFound =>
      zh ? '未找到该术语库，可能已被删除。' : 'Library not found. It may have been deleted.',
    _ =>
      zh
          ? '无法读写术语库文件，请检查本机存储后重试。'
          : 'Could not read or write the glossary library file. Check local storage and try again.',
  };

  Future<void> _perform(Future<void> Function() action, bool zh) async {
    if (_busy || _prompting || !_canEdit()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) _error = _errorMessage(zh, error);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (ModalRoute.of(context)?.isCurrent == true) {
            _libraries = _store.list();
          }
        });
      }
    }
  }

  Future<void> _editLibrary(
    AppStrings strings, {
    GlossaryLibrary? existing,
    String initialContent = '',
  }) async {
    if (_busy || _prompting || !_canEdit()) return;
    final zh = strings.isChinese;
    final form = GlobalKey<FormState>();
    var name = existing?.name ?? '';
    var content = existing?.content ?? initialContent;
    setState(() {
      _prompting = true;
      _error = null;
    });
    ({String name, String content})? result;
    try {
      result = await showDialog<({String name, String content})>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(
            existing != null
                ? (zh ? '编辑术语库' : 'Edit library')
                : initialContent.trim().isNotEmpty
                ? (zh ? '保存当前术语为库' : 'Save current glossary')
                : (zh ? '新建术语库' : 'New glossary library'),
          ),
          content: SizedBox(
            width: 440,
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    key: const ValueKey('glossary-library-name-input'),
                    autofocus: true,
                    maxLength: 64,
                    initialValue: name,
                    decoration: InputDecoration(
                      labelText: zh ? '术语库名称' : 'Library name',
                    ),
                    onChanged: (value) => name = value,
                    validator: (value) => GlossaryLibrary.validName(value ?? '')
                        ? null
                        : (zh ? '请输入有效名称' : 'Enter a valid name'),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('glossary-library-content-input'),
                    initialValue: content,
                    maxLines: 8,
                    decoration: InputDecoration(
                      labelText: zh ? '术语与规则' : 'Terms and rules',
                      hintText: strings.lockedGlossaryHint,
                      alignLabelWithHint: true,
                    ),
                    onChanged: (value) => content = value,
                    validator: (value) =>
                        GlossaryLibrary.validContent(value ?? '')
                        ? null
                        : (zh
                              ? '术语内容不能为空且不能超过 100000 字符'
                              : 'Content must be non-empty and under 100,000 characters'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(zh ? '取消' : 'Cancel'),
            ),
            FilledButton(
              key: const ValueKey('glossary-library-save-confirm'),
              onPressed: () {
                if (form.currentState!.validate()) {
                  Navigator.pop(ctx, (
                    name: name.trim(),
                    content: content.trim(),
                  ));
                }
              },
              child: Text(zh ? '保存' : 'Save'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _prompting = false);
    }
    if (result == null || !_canEdit()) return;
    await _perform(() async {
      await _store.save(
        name: result!.name,
        content: result.content,
        id: existing?.id,
      );
    }, zh);
  }

  Future<void> _deleteLibrary(
    AppStrings strings,
    GlossaryLibrary library,
  ) async {
    if (_busy || _prompting || !_canEdit()) return;
    final zh = strings.isChinese;
    setState(() {
      _prompting = true;
      _error = null;
    });
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(
            zh ? '删除“${library.name}”？' : 'Delete “${library.name}”?',
          ),
          content: Text(
            zh
                ? '仅删除此术语库副本，当前设置中的锁定术语不变。'
                : 'Deletes only this saved library. Your active locked glossary stays unchanged.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(zh ? '取消' : 'Cancel'),
            ),
            FilledButton(
              key: const ValueKey('glossary-library-delete-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(zh ? '删除' : 'Delete'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _prompting = false);
    }
    if (confirmed != true || !_canEdit()) return;
    await _perform(() => _store.delete(library.id), zh);
  }

  Future<void> _applyLibrary(
    AppStrings strings,
    GlossaryLibrary library,
  ) async {
    if (_busy || _prompting || !_canEdit()) return;
    final zh = strings.isChinese;
    final currentGlossary = ref.read(settingsProvider).lockedGlossary;
    final hasCurrent = currentGlossary.trim().isNotEmpty;
    final preview = analyzeGlossaryMerge(
      current: currentGlossary,
      incoming: library.content,
    );
    var mode = hasCurrent
        ? GlossaryMergeMode.mergeKeepCurrent
        : GlossaryMergeMode.replace;
    setState(() {
      _prompting = true;
      _error = null;
    });
    GlossaryMergeMode? chosenMode;
    try {
      chosenMode = await showDialog<GlossaryMergeMode>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            scrollable: true,
            title: Text(
              zh ? '应用“${library.name}”？' : 'Apply “${library.name}”?',
            ),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zh
                        ? '新增 ${preview.addedEntries} 条术语，未变 ${preview.unchangedEntries} 条，冲突 ${preview.conflicts.length} 条，新增说明 ${preview.addedNotes} 条。'
                        : '${preview.addedEntries} new, ${preview.unchangedEntries} unchanged, ${preview.conflicts.length} conflicting, ${preview.addedNotes} new notes.',
                  ),
                  if (preview.conflicts.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      zh ? '冲突预览：' : 'Conflicts:',
                      style: Theme.of(ctx).textTheme.labelLarge,
                    ),
                    const SizedBox(height: 4),
                    for (final conflict in preview.conflicts.take(5))
                      Text(
                        '• ${conflict.source}: ${conflict.currentTarget} → ${conflict.incomingTarget}',
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    if (preview.conflicts.length > 5)
                      Text(
                        zh
                            ? '……另有 ${preview.conflicts.length - 5} 条冲突'
                            : '…and ${preview.conflicts.length - 5} more conflicts',
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                  ],
                  if (hasCurrent) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<GlossaryMergeMode>(
                      key: const ValueKey('glossary-merge-mode'),
                      initialValue: mode,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: zh ? '应用方式' : 'Apply mode',
                      ),
                      items: [
                        DropdownMenuItem(
                          value: GlossaryMergeMode.mergeKeepCurrent,
                          child: Text(
                            zh ? '合并（冲突时保留当前）' : 'Merge (keep current)',
                          ),
                        ),
                        DropdownMenuItem(
                          value: GlossaryMergeMode.mergePreferIncoming,
                          child: Text(
                            zh ? '合并（冲突时使用术语库）' : 'Merge (prefer library)',
                          ),
                        ),
                        DropdownMenuItem(
                          value: GlossaryMergeMode.replace,
                          child: Text(
                            zh ? '完全替换为术语库' : 'Replace current glossary',
                          ),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setDialogState(() => mode = value);
                        }
                      },
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(zh ? '取消' : 'Cancel'),
              ),
              FilledButton(
                key: const ValueKey('glossary-library-apply-confirm'),
                onPressed: () => Navigator.pop(ctx, mode),
                child: Text(zh ? '确认应用' : 'Apply'),
              ),
            ],
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _prompting = false);
    }
    if (chosenMode == null || !_canEdit()) return;
    if (ref.read(settingsProvider).lockedGlossary != currentGlossary) {
      setState(() {
        _error = zh
            ? '当前锁定术语已发生变化，请重新确认后再应用。'
            : 'The active locked glossary changed. Review and confirm again.';
      });
      return;
    }
    final merged = mergeLockedGlossary(
      current: currentGlossary,
      incoming: library.content,
      mode: chosenMode,
    );
    setState(() {
      _busy = true;
      _error = null;
    });
    var applied = false;
    try {
      applied = await widget.onApplyGlossary(merged);
      if (!applied && mounted) {
        _error = zh
            ? '无法保存锁定术语，请重试。'
            : 'Could not save the locked glossary. Please try again.';
      }
    } catch (_) {
      if (mounted) {
        _error = zh
            ? '无法保存锁定术语，请重试。'
            : 'Could not save the locked glossary. Please try again.';
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (applied && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final zh = strings.isChinese;
    final active = ref.watch(
      translationDashboardProvider.select((value) => value.isRunActive),
    );
    final currentGlossary = ref.watch(
      settingsProvider.select((value) => value.lockedGlossary),
    );
    final enabled = !_busy && !_prompting && !active;
    final query = _search.text.trim().toLowerCase();

    return PopScope(
      canPop: !_busy && !_prompting,
      child: AlertDialog(
        title: Text(zh ? '跨书术语库' : 'Glossary libraries'),
        scrollable: true,
        content: SizedBox(
          width: 480,
          child: FutureBuilder<List<GlossaryLibrary>>(
            future: _libraries,
            builder: (context, snapshot) {
              final all = snapshot.data;
              final filtered = all
                  ?.where(
                    (item) =>
                        query.isEmpty ||
                        item.name.toLowerCase().contains(query) ||
                        item.content.toLowerCase().contains(query),
                  )
                  .toList(growable: false);
              final error = snapshot.hasError
                  ? _errorMessage(zh, snapshot.error!)
                  : _error;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    zh
                        ? '保存常用译名与规则，按需合并或替换到当前锁定术语。'
                        : 'Save reusable terms and rules, then merge or replace your active locked glossary.',
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        key: const ValueKey('glossary-library-save-current'),
                        onPressed: enabled && currentGlossary.trim().isNotEmpty
                            ? () => _editLibrary(
                                strings,
                                initialContent: currentGlossary,
                              )
                            : null,
                        icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                        label: Text(zh ? '保存当前术语为库' : 'Save current'),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('glossary-library-new'),
                        onPressed: enabled ? () => _editLibrary(strings) : null,
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(zh ? '新建术语库' : 'New library'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('glossary-library-search'),
                    controller: _search,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      labelText: zh ? '搜索名称或术语' : 'Search name or terms',
                      isDense: true,
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  if (_busy ||
                      snapshot.connectionState == ConnectionState.waiting) ...[
                    const SizedBox(height: 8),
                    const LinearProgressIndicator(),
                  ],
                  if (filtered != null && filtered.isEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      all!.isEmpty
                          ? (zh
                                ? '暂无已保存的术语库。'
                                : 'No saved glossary libraries yet.')
                          : (zh
                                ? '没有匹配的术语库。'
                                : 'No matching glossary libraries.'),
                    ),
                  ],
                  if (filtered != null)
                    for (final library in filtered) ...[
                      const Divider(),
                      Text(
                        library.name,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        zh
                            ? '${library.entryCount} 条术语 · ${library.noteCount} 条说明'
                            : '${library.entryCount} terms · ${library.noteCount} notes',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        library.content,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      Wrap(
                        spacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilledButton.tonal(
                            onPressed: enabled
                                ? () => _applyLibrary(strings, library)
                                : null,
                            child: Text(zh ? '应用' : 'Apply'),
                          ),
                          TextButton(
                            onPressed: enabled
                                ? () => _editLibrary(strings, existing: library)
                                : null,
                            child: Text(zh ? '编辑' : 'Edit'),
                          ),
                          IconButton(
                            tooltip: zh ? '删除术语库' : 'Delete library',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: enabled
                                ? () => _deleteLibrary(strings, library)
                                : null,
                          ),
                        ],
                      ),
                    ],
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy || _prompting
                ? null
                : () => Navigator.pop(context, false),
            child: Text(zh ? '关闭' : 'Close'),
          ),
        ],
      ),
    );
  }
}
