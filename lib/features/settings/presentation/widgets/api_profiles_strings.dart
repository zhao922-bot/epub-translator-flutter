import '../../../../shared/localization/app_strings.dart';
import '../../application/api_profile_service.dart';

extension ApiProfilesStrings on AppStrings {
  String get activeProfileLabel => isChinese ? '当前使用中' : 'In use';
  String get copyProfileLabel => isChinese ? '复制为新配置' : 'Duplicate profile';
  String get copyProfileHelp => isChinese
      ? '将复制此配置及其密钥，不会切换当前配置。'
      : 'Copy this profile and its key without switching.';
  String get testProfileLabel => isChinese ? '测试连接' : 'Test connection';
  String get testProfileHelp => isChinese
      ? '仅向上方接口发送测试请求，可能产生少量费用。不会切换当前配置。'
      : 'Send a test request to this endpoint without switching. A small charge may apply.';
  String get profileConnected => isChinese ? '连接成功' : 'Connected';
  String get profileFailed => isChinese
      ? '连接失败，请检查地址、模型和密钥。'
      : 'Connection failed. Check the endpoint, model and key.';
  String apiProfileStreamLabel(bool streaming) => streaming
      ? (isChinese ? '流式' : 'Streaming')
      : (isChinese ? '非流式' : 'Buffered');
  String get apiProfileCustomProvider => isChinese ? '自定义' : 'Custom';
  String get apiProfileOutputLimit => isChinese ? '单次输出上限' : 'Output limit';
  String get apiProfileSaveCurrentTitle =>
      isChinese ? '保存当前配置' : 'Save current settings';
  String apiProfileUpdateTitle(String name) =>
      isChinese ? '更新“$name”' : 'Update “$name”';
  String get apiProfileSaveHelp => isChinese
      ? '保存以下设置和当前 API 密钥。密钥仅保存在本机安全存储中。'
      : 'Save these settings and the current API key. The key stays in secure storage on this device.';
  String get apiProfileNameLabel => isChinese ? '配置名称' : 'Profile name';
  String get apiProfileInvalidName =>
      isChinese ? '请输入有效名称' : 'Enter a valid name';
  String get apiProfileCancel => isChinese ? '取消' : 'Cancel';
  String get apiProfileSave => isChinese ? '保存' : 'Save';
  String get apiProfileReplace => isChinese ? '覆盖' : 'Replace';
  String get apiProfileUnreadable =>
      isChinese ? '无法读取的配置' : 'Unreadable profile';
  String apiProfileDeleteTitle(String name) =>
      isChinese ? '删除“$name”？' : 'Delete “$name”?';
  String apiProfileSwitchTitle(String name) =>
      isChinese ? '切换到“$name”？' : 'Switch to “$name”?';
  String get apiProfileDeleteBody => isChinese
      ? '删除此配置及其密钥副本。当前 API 设置不变。'
      : 'Delete this profile and its saved key. Current API settings will stay in place.';
  String get apiProfileSwitchBody => isChinese
      ? '将替换当前 API 设置。后续请求会将此配置的密钥发送到上面的接口。'
      : 'This replaces the current API settings. Future requests will send this profile’s key to the endpoint above.';
  String get apiProfileDelete => isChinese ? '删除' : 'Delete';
  String get apiProfileConfirmSwitch => isChinese ? '确认切换' : 'Confirm switch';
  String get apiProfilesTitle => isChinese ? '模型配置' : 'Model profiles';
  String get apiProfilesHelp => isChinese
      ? '在 API 设置中编辑参数，再保存为新配置或更新已有配置。'
      : 'Edit the API settings first, then save them as a new profile or update an existing one.';
  String get apiProfilesReloadSettings =>
      isChinese ? '重新加载设置' : 'Reload settings';
  String get apiProfileReadFailed =>
      isChinese ? '配置读取失败' : 'Unreadable profile';
  String get apiProfileSwitchAction => isChinese ? '切换' : 'Switch';
  String get apiProfileUpdateFromCurrent =>
      isChinese ? '用当前设置更新' : 'Update from current';
  String get apiProfileDeleteTooltip => isChinese ? '删除配置' : 'Delete profile';
  String get apiProfilesClose => isChinese ? '关闭' : 'Close';
  String get apiProfilesSaveCurrentButton =>
      isChinese ? '保存当前配置' : 'Save current';

  String apiProfileErrorMessage(ApiProfileError error) => switch (error) {
    ApiProfileError.invalid =>
      isChinese
          ? '请检查配置名称、接口地址、模型和 API 密钥。'
          : 'Check the profile name, endpoint, model and API key.',
    ApiProfileError.duplicate =>
      isChinese
          ? '该名称已存在。请换个名称或更新已有配置。'
          : 'Name already in use. Choose another or update the existing profile.',
    ApiProfileError.changed =>
      isChinese
          ? '配置或设置已更改，请重新加载并确认。'
          : 'The profile or settings changed. Reload and confirm again.',
    ApiProfileError.unavailable =>
      isChinese
          ? '无法读写配置，请检查本机安全存储并重试。'
          : 'Could not access the profile. Check secure storage and try again.',
    ApiProfileError.reload =>
      isChinese
          ? '已写入配置，但无法确认当前设置。请重新加载设置后再使用。'
          : 'The profile was written. Reload settings to verify the active connection before use.',
    ApiProfileError.cleanup =>
      isChinese
          ? '配置列表已更新，但无法移除旧密钥副本。'
          : 'The list was updated, but the old key could not be removed.',
  };
}
