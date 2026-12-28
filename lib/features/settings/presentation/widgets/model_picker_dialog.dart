import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../application/settings_controller.dart';
import '../../infrastructure/model_catalog.dart';
import 'settings_copy.dart';

/// A one-shot query for the connection the user actually confirmed. Closing
/// the picker cancels the request and discards its in-memory model list.
class ModelPickerDialog extends ConsumerStatefulWidget {
  const ModelPickerDialog({super.key, required this.config});
  final TranslationConfig config;

  @override
  ConsumerState<ModelPickerDialog> createState() => _ModelPickerDialogState();
}

class _ModelPickerDialogState extends ConsumerState<ModelPickerDialog> {
  final _search = TextEditingController();
  CancelToken? _token;
  List<AvailableModel>? _models;
  ModelCatalogError? _error;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _token?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    _token?.cancel();
    final token = _token = CancelToken();
    if (_error != null) setState(() => _error = null);
    try {
      final models = await ref
          .read(modelCatalogProvider)
          .fetch(widget.config, cancelToken: token);
      if (!mounted || token.isCancelled) return;
      setState(() => _models = models);
    } catch (error) {
      if (!mounted || token.isCancelled) return;
      setState(
        () => _error = error is ModelCatalogError
            ? error
            : ModelCatalogError.network,
      );
    }
  }

  // A result stays stale if the user changes credentials and then switches
  // back while the dialog is open. Never retry using the old connection.
  bool _stale = false;

  void _invalidate() {
    if (_stale || !mounted) return;
    _token?.cancel();
    setState(() => _stale = true);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStringsProvider);
    ref.listen(settingsProvider, (_, config) {
      if (!config.sameModelConnection(widget.config)) _invalidate();
    });
    ref.listen(
      translationDashboardProvider.select((state) => state.isRunActive),
      (_, active) {
        if (active) _invalidate();
      },
    );
    final models = _models;
    final results = _query.isEmpty
        ? models
        : models?.where((m) => m.id.toLowerCase().contains(_query)).toList();
    final showSearch = results != null && !_stale;
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 540),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: LayoutBuilder(
            builder: (context, box) {
              final compact =
                  box.maxHeight < 300 ||
                  MediaQuery.textScalerOf(context).scale(14) > 22;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: compact && showSearch
                            ? _searchBox(s)
                            : Text(
                                s.isChinese ? '选择模型' : 'Choose a model',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                      ),
                      IconButton(
                        key: const ValueKey('settings-close-models'),
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).closeButtonTooltip,
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (!showSearch)
                    Flexible(child: SingleChildScrollView(child: _status(s)))
                  else ...[
                    if (!compact) ...[
                      _searchBox(s),
                      const SizedBox(height: 10),
                      Text(
                        s.isChinese
                            ? '共 ${results.length} 个模型，部分可能不支持对话。'
                            : '${results.length} results. Some models may not support chat.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                    Flexible(
                      child: results.isEmpty
                          ? SingleChildScrollView(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Text(
                                s.isChinese ? '没有匹配的模型' : 'No matching models',
                                textAlign: TextAlign.center,
                              ),
                            )
                          : ListView.builder(
                              key: ValueKey(_query),
                              // Keep large catalogs lazy and short lists compact.
                              shrinkWrap: results.length <= 6,
                              itemCount: results.length,
                              itemBuilder: (context, index) =>
                                  _row(s, results[index]),
                            ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _searchBox(AppStrings s) {
    return TextField(
      key: const ValueKey('settings-model-search'),
      controller: _search,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.url,
      onChanged: (value) => setState(() => _query = value.trim().toLowerCase()),
      decoration: InputDecoration(
        hintText: s.isChinese ? '搜索模型 ID' : 'Search model IDs',
        isDense: true,
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: MaterialLocalizations.of(context).clearButtonTooltip,
                icon: const Icon(Icons.clear_rounded),
                onPressed: () {
                  _search.clear();
                  setState(() => _query = '');
                },
              ),
      ),
    );
  }

  Widget _status(AppStrings s) {
    if (_stale) {
      return Text(
        s.isChinese
            ? '设置或任务状态已变化，请关闭后重新获取。'
            : 'Settings or task status changed. Close this list and fetch again.',
      );
    }
    final error = _error;
    if (error == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Center(
          child: CircularProgressIndicator(semanticsLabel: s.fetchModels),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.info_outline_rounded,
          color: Theme.of(context).colorScheme.primary,
        ),
        const SizedBox(height: 12),
        Text(s.catalogError(error), textAlign: TextAlign.center),
        const SizedBox(height: 8),
        Text(
          s.isChinese
              ? '也可以关闭此窗口，手动填写模型 ID。'
              : 'You can close this window and enter a model ID manually.',
          style: Theme.of(context).textTheme.bodySmall,
          textAlign: TextAlign.center,
        ),
        if (!const {
          ModelCatalogError.address,
          ModelCatalogError.missingKey,
          ModelCatalogError.credentials,
          ModelCatalogError.denied,
          ModelCatalogError.unsupported,
          ModelCatalogError.proxy,
        }.contains(error))
          TextButton.icon(
            onPressed: _fetch,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(s.retryJob),
          ),
      ],
    );
  }

  Widget _row(AppStrings s, AvailableModel model) {
    final theme = Theme.of(context);
    final selected = model.id == widget.config.model;
    final caps = ModelCapabilityProfile.resolve(
      apiBaseUrl: widget.config.apiBaseUrl,
      model: model.id,
      reasoningEffort: ModelReasoningEffort.automatic,
      advertised: model.effortInfo,
    );
    final detail = s.reasoningOptions(caps, info: model.effortInfo);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      selected: selected,
      selectedTileColor: theme.colorScheme.secondaryContainer,
      selectedColor: theme.colorScheme.onSecondaryContainer,
      title: Text(model.id, style: theme.textTheme.bodyLarge),
      subtitle: detail.isEmpty ? null : Text(detail),
      trailing: selected ? const Icon(Icons.check_rounded) : null,
      onTap: () => Navigator.of(context).pop(model),
    );
  }
}
