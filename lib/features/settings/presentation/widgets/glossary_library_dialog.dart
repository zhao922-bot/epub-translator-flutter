import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../application/glossary_library_service.dart';
import '../../application/settings_controller.dart';
import 'glossary_library_strings.dart';

export '../../application/glossary_library_service.dart'
    show glossaryLibraryStoreProvider;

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
  String? _error, _exported;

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
      mounted && !ref.read(translationDashboardProvider).isRunActive;

  Future<void> _perform(
    Future<void> Function() action,
    AppStrings strings,
  ) async {
    if (_busy || _prompting || !_canEdit()) return;
    setState(() {
      _busy = true;
      _exported = null;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        _error = error is FormatException
            ? strings.glossaryBadFile
            : strings.glossaryLibraryErrorMessage(error);
      }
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

  Future<void> _importFile(AppStrings strings) async {
    ImportedGlossary? item;
    await _perform(() async {
      item = await ref.read(glossaryFilesProvider).pick();
    }, strings);
    if (item case final doc?) {
      if (_canEdit()) {
        await _editLibrary(
          strings,
          initialContent: doc.content,
          initialName: doc.name,
        );
      }
    }
  }

  Future<void> _editLibrary(
    AppStrings strings, {
    GlossaryLibrary? existing,
    String initialContent = '',
    String? initialName,
  }) async {
    if (_busy || _prompting || !_canEdit()) return;
    final form = GlobalKey<FormState>();
    var name = existing?.name ?? initialName ?? '';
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
            initialName != null
                ? strings.importLibraryTitle
                : existing != null
                ? strings.glossaryLibraryEditTitle
                : initialContent.trim().isNotEmpty
                ? strings.glossaryLibrarySaveCurrentTitle
                : strings.glossaryLibraryNewTitle,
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
                      labelText: strings.glossaryLibraryNameLabel,
                    ),
                    onChanged: (value) => name = value,
                    validator: (value) => GlossaryLibrary.validName(value ?? '')
                        ? null
                        : strings.glossaryLibraryInvalidName,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('glossary-library-content-input'),
                    initialValue: content,
                    maxLines: 8,
                    decoration: InputDecoration(
                      labelText: strings.glossaryLibraryTermsAndRulesLabel,
                      hintText: strings.lockedGlossaryHint,
                      alignLabelWithHint: true,
                    ),
                    onChanged: (value) => content = value,
                    validator: (value) =>
                        GlossaryLibrary.validContent(value ?? '')
                        ? null
                        : strings.glossaryLibraryInvalidContent,
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(strings.glossaryLibraryCancel),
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
              child: Text(strings.glossaryLibrarySave),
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
    }, strings);
  }

  Future<void> _deleteLibrary(
    AppStrings strings,
    GlossaryLibrary library,
  ) async {
    if (_busy || _prompting || !_canEdit()) return;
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
          title: Text(strings.glossaryLibraryDeleteTitle(library.name)),
          content: Text(strings.glossaryLibraryDeleteBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(strings.glossaryLibraryCancel),
            ),
            FilledButton(
              key: const ValueKey('glossary-library-delete-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(strings.glossaryLibraryDelete),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _prompting = false);
    }
    if (confirmed != true || !_canEdit()) return;
    await _perform(() => _store.delete(library.id), strings);
  }

  Future<void> _applyLibrary(
    AppStrings strings,
    GlossaryLibrary library,
  ) async {
    if (_busy || _prompting || !_canEdit()) return;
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
            title: Text(strings.glossaryLibraryApplyTitle(library.name)),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.glossaryLibraryMergeSummary(
                      added: preview.addedEntries,
                      unchanged: preview.unchangedEntries,
                      conflicts: preview.conflicts.length,
                      addedNotes: preview.addedNotes,
                    ),
                  ),
                  if (preview.conflicts.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      strings.glossaryLibraryConflictsHeader,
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
                        strings.glossaryLibraryMoreConflicts(
                          preview.conflicts.length - 5,
                        ),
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
                        labelText: strings.glossaryLibraryApplyModeLabel,
                      ),
                      items: [
                        DropdownMenuItem(
                          value: GlossaryMergeMode.mergeKeepCurrent,
                          child: Text(strings.glossaryLibraryMergeKeepCurrent),
                        ),
                        DropdownMenuItem(
                          value: GlossaryMergeMode.mergePreferIncoming,
                          child: Text(
                            strings.glossaryLibraryMergePreferIncoming,
                          ),
                        ),
                        DropdownMenuItem(
                          value: GlossaryMergeMode.replace,
                          child: Text(strings.glossaryLibraryReplaceAll),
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
                child: Text(strings.glossaryLibraryCancel),
              ),
              FilledButton(
                key: const ValueKey('glossary-library-apply-confirm'),
                onPressed: () => Navigator.pop(ctx, mode),
                child: Text(strings.glossaryLibraryApplyConfirm),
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
        _error = strings.glossaryLibraryChangedDuringApply;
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
      _exported = null;
      _error = null;
    });
    var applied = false;
    try {
      applied = await widget.onApplyGlossary(merged);
      if (!applied && mounted) {
        _error = strings.glossaryLibrarySaveActiveFailed;
      }
    } catch (_) {
      if (mounted) {
        _error = strings.glossaryLibrarySaveActiveFailed;
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (applied && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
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
        title: Text(strings.glossaryLibrariesTitle),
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
                  ? strings.glossaryLibraryErrorMessage(snapshot.error!)
                  : _error;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(strings.glossaryLibrariesHelp),
                  Text(
                    strings.glossaryFormats,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (_exported case final file?)
                    SelectableText(strings.glossarySavedAt(file)),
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
                        label: Text(strings.glossaryLibrarySaveCurrentButton),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('glossary-import'),
                        onPressed: enabled ? () => _importFile(strings) : null,
                        icon: const Icon(Icons.file_open_outlined, size: 18),
                        label: Text(strings.glossaryPick),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('glossary-library-new'),
                        onPressed: enabled ? () => _editLibrary(strings) : null,
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(strings.glossaryLibraryNewButton),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('glossary-library-search'),
                    controller: _search,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      labelText: strings.glossaryLibrarySearchLabel,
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
                          ? strings.glossaryLibrariesEmpty
                          : strings.glossaryLibrariesNoMatches,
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
                        strings.glossaryLibraryCounts(
                          library.entryCount,
                          library.noteCount,
                        ),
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
                            child: Text(strings.glossaryLibraryApplyAction),
                          ),
                          TextButton(
                            onPressed: enabled
                                ? () => _editLibrary(strings, existing: library)
                                : null,
                            child: Text(strings.glossaryLibraryEditAction),
                          ),
                          PopupMenuButton<GlossaryFormat>(
                            tooltip: strings.glossaryWrite,
                            enabled: enabled,
                            icon: const Icon(Icons.file_download_outlined),
                            onSelected: (format) => _perform(() async {
                              _exported = await ref
                                  .read(glossaryFilesProvider)
                                  .save(library, format);
                            }, strings),
                            itemBuilder: (_) => [
                              for (final f in GlossaryFormat.values)
                                PopupMenuItem(
                                  value: f,
                                  child: Text(f.name.toUpperCase()),
                                ),
                            ],
                          ),
                          IconButton(
                            tooltip: strings.glossaryLibraryDeleteTooltip,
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
            child: Text(strings.glossaryLibrariesClose),
          ),
        ],
      ),
    );
  }
}
