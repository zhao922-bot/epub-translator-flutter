import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../application/api_profile.dart';
import '../../application/settings_controller.dart';
import '../../infrastructure/api_profile_store.dart';
import '../../infrastructure/settings_store.dart';
import 'settings_copy.dart';

final apiProfileStoreProvider = Provider((ref) => ApiProfileStore());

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
    final zh = strings.isChinese;
    final stream = profile.streaming
        ? (zh ? '流式' : 'Streaming')
        : (zh ? '非流式' : 'Buffered');
    final custom = profile.parameters;
    final effort =
        profile.effort == ModelReasoningEffort.custom && custom != null
        ? '${custom.field.wireLabel} = ${custom.value}'
        : strings.reasoningEffortLabel(profile.effort);
    final provider = profile.provider == ApiProviderSelection.custom
        ? (zh ? '自定义' : 'Custom')
        : 'DeepSeek';
    return '$provider · ${profile.endpoint}\n${profile.model} · $stream\n${strings.modelReasoningEffort} · $effort\n'
        '${strings.thinkingMode} · ${strings.thinkingModeLabel(profile.thinking)}\n'
        '${zh ? '单次输出上限' : 'Output limit'} · ${profile.maxOutputTokens} tokens';
  }

  Future<void> _save(
    AppStrings strings, {
    String? replace,
    ApiProfile? previous,
  }) async {
    if (_busy || _prompting || !_canEdit()) return;
    final current = ref.read(settingsProvider);
    final active = current.apiProviderSelection == ApiProviderSelection.custom
        ? SettingsSecretSlot.custom
        : SettingsSecretSlot.deepSeek;
    if (ref.read(settingsProvider.notifier).secretReadFailed(active)) {
      setState(() => _error = ApiProfileError.unavailable);
      return;
    }
    final preview = ApiProfile.preview(current);
    if (preview == null) {
      setState(() => _error = ApiProfileError.invalid);
      return;
    }
    final zh = strings.isChinese;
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
            previous == null
                ? (zh ? '保存当前配置' : 'Save current settings')
                : (zh ? '更新“${previous.name}”' : 'Update “${previous.name}”'),
          ),
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  zh
                      ? '保存以下设置和当前 API 密钥。密钥仅保存在本机安全存储中。'
                      : 'Save these settings and the current API key. The key stays in secure storage on this device.',
                ),
                const SizedBox(height: 12),
                Text(_summary(strings, preview)),
                const SizedBox(height: 16),
                TextFormField(
                  autofocus: true,
                  maxLength: 64,
                  initialValue: name,
                  decoration: InputDecoration(
                    labelText: zh ? '配置名称' : 'Profile name',
                  ),
                  onChanged: (value) => name = value.trim(),
                  validator: (_) => ApiProfile.validName(name)
                      ? null
                      : (zh ? '请输入有效名称' : 'Enter a valid name'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(zh ? '取消' : 'Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (form.currentState!.validate()) Navigator.pop(ctx, name);
              },
              child: Text(
                previous == null
                    ? (zh ? '保存' : 'Save')
                    : (zh ? '覆盖' : 'Replace'),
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
      await _store.save(result!, current, replace: replace);
    });
  }

  Future<void> _confirm(
    AppStrings strings,
    String id,
    ApiProfile? profile, {
    required bool delete,
  }) async {
    if (_busy || _prompting || !_canEdit(requiresSettings: !delete)) return;
    final zh = strings.isChinese;
    final current = ref.read(settingsProvider);
    final name = profile?.name ?? (zh ? '无法读取的配置' : 'Unreadable profile');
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
                ? (zh ? '删除“$name”？' : 'Delete “$name”?')
                : (zh ? '切换到“$name”？' : 'Switch to “$name”?'),
          ),
          content: Text(
            delete
                ? (zh
                      ? '删除此配置及其密钥副本。当前 API 设置不变。'
                      : 'Delete this profile and its saved key. Current API settings will stay in place.')
                : '${_summary(strings, profile!)}\n\n${zh ? '将替换当前 API 设置。后续请求会将此配置的密钥发送到上面的接口。' : 'This replaces the current API settings. Future requests will send this profile’s key to the endpoint above.'}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(zh ? '取消' : 'Cancel'),
            ),
            FilledButton(
              key: const ValueKey('confirm-api-profile'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                delete
                    ? (zh ? '删除' : 'Delete')
                    : (zh ? '确认切换' : 'Confirm switch'),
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

  String _message(bool zh, ApiProfileError error) => switch (error) {
    ApiProfileError.invalid =>
      zh
          ? '请检查配置名称、接口地址、模型和 API 密钥。'
          : 'Check the profile name, endpoint, model and API key.',
    ApiProfileError.duplicate =>
      zh
          ? '该名称已存在。请换个名称或更新已有配置。'
          : 'Name already in use. Choose another or update the existing profile.',
    ApiProfileError.changed =>
      zh
          ? '配置或设置已更改，请重新加载并确认。'
          : 'The profile or settings changed. Reload and confirm again.',
    ApiProfileError.unavailable =>
      zh
          ? '无法读写配置，请检查本机安全存储并重试。'
          : 'Could not access the profile. Check secure storage and try again.',
    ApiProfileError.reload =>
      zh
          ? '已写入配置，但无法确认当前设置。请重新加载设置后再使用。'
          : 'The profile was written. Reload settings to verify the active connection before use.',
    ApiProfileError.cleanup =>
      zh
          ? '配置列表已更新，但无法移除旧密钥副本。'
          : 'The list was updated, but the old key could not be removed.',
  };

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final zh = strings.isChinese;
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
        title: Text(zh ? '模型配置' : 'Model profiles'),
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
                  Text(
                    zh
                        ? '在 API 设置中编辑参数，再保存为新配置或更新已有配置。'
                        : 'Edit the API settings first, then save them as a new profile or update an existing one.',
                  ),
                  const SizedBox(height: 12),
                  if (error != null)
                    Text(
                      _message(zh, error),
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
                        label: Text(zh ? '重新加载设置' : 'Reload settings'),
                      ),
                    ),
                  if (_busy ||
                      snapshot.connectionState == ConnectionState.waiting)
                    const LinearProgressIndicator(),
                  if (items != null)
                    for (final entry in items.entries) ...[
                      const Divider(),
                      if (entry.value case final profile?) ...[
                        Text(
                          profile.name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(
                          '${profile.model}\n${profile.endpoint}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ] else
                        Text(zh ? '配置读取失败' : 'Unreadable profile'),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (entry.value != null) ...[
                            FilledButton.tonal(
                              onPressed: canSaveOrSwitch
                                  ? () => _confirm(
                                      strings,
                                      entry.key,
                                      entry.value,
                                      delete: false,
                                    )
                                  : null,
                              child: Text(zh ? '切换' : 'Switch'),
                            ),
                            TextButton(
                              onPressed: canSaveOrSwitch
                                  ? () => _save(
                                      strings,
                                      replace: entry.key,
                                      previous: entry.value,
                                    )
                                  : null,
                              child: Text(
                                zh ? '用当前设置更新' : 'Update from current',
                              ),
                            ),
                          ],
                          IconButton(
                            tooltip: zh ? '删除配置' : 'Delete profile',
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
            child: Text(zh ? '关闭' : 'Close'),
          ),
          FilledButton.icon(
            onPressed: canSaveOrSwitch ? () => _save(strings) : null,
            icon: const Icon(Icons.add),
            label: Text(zh ? '保存当前配置' : 'Save current'),
          ),
        ],
      ),
    );
  }
}
