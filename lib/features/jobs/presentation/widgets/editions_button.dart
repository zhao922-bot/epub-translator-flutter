import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/review_strings.dart';
import '../../../../shared/platform/platform_utils.dart';
import '../../../translation/application/edition_service.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import 'editions_strings.dart';

class EditionsButton extends ConsumerWidget {
  const EditionsButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    return TextButton.icon(
      icon: const Icon(Icons.library_books_outlined, size: 18),
      label: Text(strings.editionsTitle),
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

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    return Dialog(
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
                      strings.editionsTitle,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: strings.editionsRefreshTooltip,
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
                    return Center(child: Text(strings.editionsLoadFailed));
                  }
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final records = snapshot.requireData;
                  if (records.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(strings.editionsEmpty),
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
                            hintText: strings.editionsSearchHint,
                            suffixIcon: _query.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: strings.editionsClearSearchTooltip,
                                    icon: const Icon(Icons.clear),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _query = '');
                                    },
                                  ),
                          ),
                          onChanged: (text) => setState(
                            () => _query = text.trim().toLowerCase(),
                          ),
                        ),
                      ),
                      Expanded(
                        child: rows.isEmpty
                            ? Center(child: Text(strings.editionsNoMatches))
                            : ListView.builder(
                                key: ValueKey(_query),
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  4,
                                  16,
                                  16,
                                ),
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
                                        strings: strings,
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
    final theme = Theme.of(context);
    final title = [
      if (e.legacy)
        s.editionLegacyLabel
      else ...[
        e.bilingual! ? s.reviewBilingual : s.translatedOnly,
        ?e.language,
        if (!e.localExport)
          s.editionInitialTranslation
        else if (e.edited > 0)
          s.editionManuallyEdited
        else if (e.reviewed > 0 || e.accepted > 0)
          s.editionReviewExport
        else
          s.editionLocalExport,
      ],
    ].join(' · ');
    final details = [
      if (e.created != null) e.created.toString().substring(0, 16),
      if (e.accepted > 0) s.editionAcceptedCount(e.accepted),
      if (e.edited > 0) s.editionEditedCount(e.edited),
      if (e.reviewed > 0) s.editionReviewedCount(e.reviewed),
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
                final warning = s.editionStatusWarning(status);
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
                              ? s.editionCheckingFile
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
