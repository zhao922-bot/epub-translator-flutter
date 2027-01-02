import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../application/api_profile.dart';
import '../../application/api_profile_service.dart';
import '../../application/settings_controller.dart';
import 'api_profiles_strings.dart';
import 'settings_strings.dart';

export '../../application/api_profile_service.dart'
    show apiProfileStoreProvider;

class ApiProfilesDialog extends ConsumerStatefulWidget {
  const ApiProfilesDialog({super.key});

  @override
  ConsumerState<ApiProfilesDialog> createState() => _ApiProfilesDialogState();
}

class _ApiProfilesDialogState extends ConsumerState<ApiProfilesDialog> {
  late final _store = ref.read(apiProfileStoreProvider);
  late Future<Map<String, ApiProfile?>> _profiles;
  bool _busy = false;
  bool _prompting = false;
  ApiProfileError? _error;
  ({String id, bool ok})? _tested;

  @override
  void initState() {
    super.initState();
    _profiles = _store.list();
  }

  bool _canEdit({bool requiresSettings = true}) =>
      mounted &&
      !ref.read(translationDashboardProvider).isRunActive &&
      (!requiresSettings ||
          ref.read(settingsProvider.notifier).canTestConnection);

  Future<void> _perform(
    Future<void> Function() action, {
    bool requiresSettings = true,
  }) async {
    if (_busy || !_canEdit(requiresSettings: requiresSettings)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      _error = error is ApiProfileError ? error : ApiProfileError.unavailable;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (ModalRoute.of(context)?.isCurrent == true) {
            _profiles = _store.list();
          }
        });
      }
    }
  }

  String _summary(AppStrings strings, ApiProfile profile) {
    final stream = strings.apiProfileStreamLabel(profile.streaming);
    final custom = profile.parameters;
    final effort =
        profile.effort == ModelReasoningEffort.custom && custom != null
        ? '${custom.field.wireLabel} = ${custom.value}'
        : strings.reasoningEffortLabel(profile.effort);
    final provider = profile.provider == ApiProviderSelection.custom
        ? strings.apiProfileCustomProvider
        : 'DeepSeek';
    return '$provider · ${profile.endpoint}\n${profile.model} · $stream\n${strings.modelReasoningEffort} · $effort\n'
        '${strings.thinkingMode} · ${strings.thinkingModeLabel(profile.thinking)}\n'
        '${strings.apiProfileOutputLimit} · ${profile.maxOutputTokens} tokens';
  }

  Future<void> _save(
    AppStrings strings, {
    String? replace,
    String? copyId,
    ApiProfile? copy,
    ApiProfile? previous,
  }) async {
    if (_busy || _prompting || !_canEdit()) return;
    final current = ref.read(settingsProvider);
    final active = current.apiProviderSelection == ApiProviderSelection.custom
        ? SettingsSecretSlot.custom
        : SettingsSecretSlot.deepSeek;
    if (copy == null &&
        ref.read(settingsProvider.notifier).secretReadFailed(active)) {
      setState(() => _error = ApiProfileError.unavailable);
      return;
    }
    final preview = copy ?? ApiProfile.preview(current);
    if (preview == null) {
      setState(() => _error = ApiProfileError.invalid);
      return;
    }
    final form = GlobalKey<FormState>();
    var name = previous?.name ?? '';
    setState(() {
      _prompting = true;
      _error = null;
    });
    String? result;
    try {
      result = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(
            copy != null
                ? strings.copyProfileLabel
                : previous == null
                ? strings.apiProfileSaveCurrentTitle
                : strings.apiProfileUpdateTitle(previous.name),
          ),
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  copy == null
                      ? strings.apiProfileSaveHelp
                      : strings.copyProfileHelp,
                ),
                const SizedBox(height: 12),
                Text(_summary(strings, preview)),
                const SizedBox(height: 16),
                TextFormField(
                  autofocus: true,
                  maxLength: 64,
                  initialValue: name,
                  decoration: InputDecoration(
                    labelText: strings.apiProfileNameLabel,
                  ),
                  onChanged: (value) => name = value.trim(),
                  validator: (_) => ApiProfile.validName(name)
                      ? null
                      : strings.apiProfileInvalidName,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(strings.apiProfileCancel),
            ),
            FilledButton(
              onPressed: () {
                if (form.currentState!.validate()) Navigator.pop(ctx, name);
              },
              child: Text(
                previous == null
                    ? strings.apiProfileSave
                    : strings.apiProfileReplace,
              ),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _prompting = false);
      }
    }
    if (result == null || !_canEdit()) return;
    await _perform(() async {
      if (!identical(current, ref.read(settingsProvider))) {
        throw ApiProfileError.changed;
      }
      final source = copy == null
          ? current
          : await _store.resolve(copyId!, copy, current);
      if (!_canEdit() || !identical(current, ref.read(settingsProvider))) {
        throw ApiProfileError.changed;
      }
      await _store.save(result!, source, replace: replace);
    });
  }

  Future<void> _test(AppStrings strings, String id, ApiProfile profile) async {
    if (_busy || _prompting || !_canEdit()) return;
    final current = ref.read(settingsProvider);
    setState(() {
      _prompting = true;
      _tested = null;
    });
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(strings.testProfileLabel),
          content: Text(
            '${_summary(strings, profile)}\n\n${strings.testProfileHelp}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(strings.apiProfileCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(strings.testProfileLabel),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _prompting = false);
    }
    if (confirmed != true || !_canEdit()) return;
    await _perform(() async {
      final cfg = await _store.resolve(id, profile, current);
      if (!_canEdit() || !identical(current, ref.read(settingsProvider))) {
        throw ApiProfileError.changed;
      }
      final tester = ConnectionTestController(
        ref.read(translationRepositoryProvider),
      );
      try {
        final passed = await tester.runOnce(cfg);
        if (mounted) _tested = (id: id, ok: passed);
      } finally {
        tester.dispose();
      }
    });
  }

  Future<void> _confirm(
    AppStrings strings,
    String id,
    ApiProfile? profile, {
    required bool delete,
  }) async {
    if (_busy || _prompting || !_canEdit(requiresSettings: !delete)) return;
    final current = ref.read(settingsProvider);
    final name = profile?.name ?? strings.apiProfileUnreadable;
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
            delete
                ? strings.apiProfileDeleteTitle(name)
                : strings.apiProfileSwitchTitle(name),
          ),
          content: Text(
            delete
                ? strings.apiProfileDeleteBody
                : '${_summary(strings, profile!)}\n\n${strings.apiProfileSwitchBody}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(strings.apiProfileCancel),
            ),
            FilledButton(
              key: const ValueKey('confirm-api-profile'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                delete
                    ? strings.apiProfileDelete
                    : strings.apiProfileConfirmSwitch,
              ),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _prompting = false);
      }
    }
    if (confirmed != true || !_canEdit(requiresSettings: !delete)) return;
    await _perform(() async {
      if (delete) {
        await _store.delete(id);
        return;
      }
      await ref
          .read(settingsProvider.notifier)
          .switchApiProfile(
            profiles: _store,
            id: id,
            confirmed: profile!,
            approvedCurrent: current,
            canCommit: _canEdit,
          );
      if (mounted) Navigator.pop(context);
    }, requiresSettings: !delete);
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final current = ApiProfile.preview(ref.watch(settingsProvider));
    final active = ref.watch(
      translationDashboardProvider.select((value) => value.isRunActive),
    );
    final canEditSettings = ref.watch(
      settingsProvider.select(
        (_) => ref.read(settingsProvider.notifier).canTestConnection,
      ),
    );
    final canSaveOrSwitch = !_busy && !_prompting && !active && canEditSettings;
    final canDeleteLocal = !_busy && !_prompting && !active;
    final showReloadSettings =
        _error == ApiProfileError.reload || !canEditSettings;
    return PopScope(
      canPop: !_busy && !_prompting,
      child: AlertDialog(
        title: Text(strings.apiProfilesTitle),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: FutureBuilder(
            future: _profiles,
            builder: (context, snapshot) {
              final items = snapshot.data;
              final error = snapshot.hasError
                  ? ApiProfileError.unavailable
                  : _error;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(strings.apiProfilesHelp),
                  const SizedBox(height: 12),
                  if (error != null)
                    Text(
                      strings.apiProfileErrorMessage(error),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if (showReloadSettings)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: const ValueKey('reload-api-profile-settings'),
                        onPressed: !_busy && !_prompting && !active
                            ? () => _perform(() async {
                                final ok = await ref
                                    .read(settingsProvider.notifier)
                                    .reloadSettings();
                                if (!ok) throw ApiProfileError.reload;
                              }, requiresSettings: false)
                            : null,
                        icon: const Icon(Icons.refresh, size: 18),
                        label: Text(strings.apiProfilesReloadSettings),
                      ),
                    ),
                  if (_busy ||
                      snapshot.connectionState == ConnectionState.waiting)
                    const LinearProgressIndicator(),
                  if (items != null)
                    for (final entry in items.entries) ...[
                      const Divider(),
                      if (entry.value case final profile?) ...[
                        if (profile.matches(current))
                          Text(
                            strings.activeProfileLabel,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        if (_tested?.id == entry.key)
                          Text(
                            _tested!.ok
                                ? strings.profileConnected
                                : strings.profileFailed,
                          ),
                        Text(
                          profile.name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(
                          '${profile.model}\n${profile.endpoint}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ] else
                        Text(strings.apiProfileReadFailed),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (entry.value != null) ...[
                            IconButton(
                              tooltip: strings.testProfileLabel,
                              icon: const Icon(Icons.network_check),
                              onPressed: canSaveOrSwitch
                                  ? () =>
                                        _test(strings, entry.key, entry.value!)
                                  : null,
                            ),
                            IconButton(
                              tooltip: strings.copyProfileLabel,
                              icon: const Icon(Icons.copy_outlined),
                              onPressed: canSaveOrSwitch
                                  ? () => _save(
                                      strings,
                                      copyId: entry.key,
                                      copy: entry.value,
                                    )
                                  : null,
                            ),
                            FilledButton.tonal(
                              onPressed: canSaveOrSwitch
                                  ? () => _confirm(
                                      strings,
                                      entry.key,
                                      entry.value,
                                      delete: false,
                                    )
                                  : null,
                              child: Text(strings.apiProfileSwitchAction),
                            ),
                            TextButton(
                              onPressed: canSaveOrSwitch
                                  ? () => _save(
                                      strings,
                                      replace: entry.key,
                                      previous: entry.value,
                                    )
                                  : null,
                              child: Text(strings.apiProfileUpdateFromCurrent),
                            ),
                          ],
                          IconButton(
                            tooltip: strings.apiProfileDeleteTooltip,
                            icon: const Icon(Icons.delete_outline),
                            onPressed: canDeleteLocal
                                ? () => _confirm(
                                    strings,
                                    entry.key,
                                    entry.value,
                                    delete: true,
                                  )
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
                : () => Navigator.pop(context),
            child: Text(strings.apiProfilesClose),
          ),
          FilledButton.icon(
            onPressed: canSaveOrSwitch ? () => _save(strings) : null,
            icon: const Icon(Icons.add),
            label: Text(strings.apiProfilesSaveCurrentButton),
          ),
        ],
      ),
    );
  }
}
