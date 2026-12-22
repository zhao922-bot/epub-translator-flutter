import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/review_strings.dart';
import '../../domain/models/translation_config.dart';
import '../../infrastructure/translation_review_store.dart';
import 'review_dialogs.dart';
import 'review_models.dart';
import 'review_search.dart';

class ManualReviewSelection {
  ManualReviewSelection(this.edits, this.reviewed);

  final Map<String, String> edits;
  final Set<String> reviewed;
}

class ManualReviewRouteData {
  const ManualReviewRouteData({
    required this.blocks,
    required this.edits,
    required this.reviewed,
    required this.isChinese,
  }) : _prepared = null;

  const ManualReviewRouteData._prepared(
    this._prepared, {
    required this.blocks,
    required this.edits,
    required this.reviewed,
    required this.isChinese,
  });

  static const location = '/review/manual';
  final List<Map<String, String>> blocks;
  final Map<String, String> edits;
  final Set<String> reviewed;
  final bool isChinese;
  final List<ManualReviewBlock>? _prepared;
}

/// Human review is independent of the model's suggestions and coverage.
class TranslationManualReviewPage extends StatefulWidget {
  const TranslationManualReviewPage({
    super.key,
    required this.blocks,
    required this.edits,
    required this.reviewed,
    required this.isChinese,
  }) : _prepared = null;

  TranslationManualReviewPage.fromRoute(ManualReviewRouteData data, {super.key})
    : blocks = data.blocks,
      edits = data.edits,
      reviewed = data.reviewed,
      isChinese = data.isChinese,
      _prepared = data._prepared;

  final List<Map<String, String>> blocks;
  final Map<String, String> edits;
  final Set<String> reviewed;
  final bool isChinese;
  final List<ManualReviewBlock>? _prepared;

  static Future<ManualReviewSelection?> open(
    BuildContext context, {
    required List<Map<String, String>> blocks,
    required Map<String, String> edits,
    required Set<String> reviewed,
    required bool isChinese,
  }) async {
    final initialEdits = Map<String, String>.of(edits);
    final initialReviewed = Set<String>.of(reviewed);
    final prepared = await compute(prepareManualReviewBlocks, (
      blocks: blocks,
      edits: initialEdits,
    ));
    if (!context.mounted) return null;
    final data = ManualReviewRouteData._prepared(
      prepared,
      blocks: blocks,
      edits: initialEdits,
      reviewed: initialReviewed,
      isChinese: isChinese,
    );
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      return router.push<ManualReviewSelection>(
        ManualReviewRouteData.location,
        extra: data,
      );
    }
    return Navigator.of(context).push<ManualReviewSelection>(
      MaterialPageRoute(
        builder: (_) => TranslationManualReviewPage.fromRoute(data),
      ),
    );
  }

  @override
  State<TranslationManualReviewPage> createState() =>
      _TranslationManualReviewPageState();
}

enum _ReviewFilter { all, pending, reviewed, edited }

class _TranslationManualReviewPageState
    extends State<TranslationManualReviewPage> {
  final _search = ReviewSearch();
  late final _edits = Map<String, String>.of(widget.edits);
  late final _reviewed = Set<String>.of(widget.reviewed);
  late List<ManualReviewBlock> _blocks;
  late List<ManualReviewBlock> _matches;
  late Set<String> _chapters;
  String _chapter = '';
  _ReviewFilter _filter = _ReviewFilter.all;

  AppStrings get _strings =>
      AppStrings(widget.isChinese ? UiLanguage.chinese : UiLanguage.english);

  @override
  void initState() {
    super.initState();
    _loadBlocks(widget._prepared);
  }

  @override
  void didUpdateWidget(covariant TranslationManualReviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.blocks, widget.blocks)) {
      _loadBlocks();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _loadBlocks([List<ManualReviewBlock>? prepared]) {
    _blocks =
        prepared ??
        prepareManualReviewBlocks((blocks: widget.blocks, edits: _edits));
    _chapters = {
      for (final block in _blocks)
        if (block.chapter.isNotEmpty) block.chapter,
    };
    if (!_chapters.contains(_chapter)) _chapter = '';
    _filterBlocks();
  }

  bool _inScope(ManualReviewBlock block) =>
      (_chapter.isEmpty || block.chapter == _chapter) &&
      (_search.query.isEmpty || block.searchText.contains(_search.query));

  bool _matchesStatus(ManualReviewBlock block) => switch (_filter) {
    _ReviewFilter.all => true,
    _ReviewFilter.pending => !_reviewed.contains(block.key),
    _ReviewFilter.reviewed => _reviewed.contains(block.key),
    _ReviewFilter.edited => _edits.containsKey(block.key),
  };

  void _filterBlocks() {
    _matches =
        _filter == _ReviewFilter.all &&
            _chapter.isEmpty &&
            _search.query.isEmpty
        ? _blocks
        : _blocks
              .where((block) => _inScope(block) && _matchesStatus(block))
              .toList();
  }

  // The saved block can disappear from the filtered list. Use book order
  // and wrap once so an earlier pending paragraph isn't missed.
  ManualReviewBlock? _nextPending(int index) {
    for (var offset = 1; offset < _blocks.length; offset++) {
      final block = _blocks[(index + offset) % _blocks.length];
      if (!_reviewed.contains(block.key) && _inScope(block)) return block;
    }
    return null;
  }

  Widget _preview(ManualReviewBlock block, AppStrings strings) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 180),
      child: SingleChildScrollView(
        primary: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                if (block.chapter.isNotEmpty) block.chapter,
                block.id,
              ].join(' · '),
              style: Theme.of(context).textTheme.labelMedium,
            ),
            SelectableText(block.source),
            if (block.editableText == null) ...[
              const SizedBox(height: 8),
              Text(
                strings.manualReviewCurrent,
                style: Theme.of(context).textTheme.labelMedium,
              ),
              SelectableText(block.text),
            ],
          ],
        ),
      ),
    ),
  );

  Future<void> _edit(ManualReviewBlock block) async {
    final strings = _strings;
    while (mounted) {
      final initial = block.editableText;
      final markup = block.markup;
      final preview = _preview(block, strings);
      var advance = false;
      void onAdvance() => advance = true;
      final result = await showDialog<String>(
        context: context,
        builder: (_) => initial == null
            ? ReviewReplaceDialog(
                markup: markup,
                strings: strings,
                preview: preview,
                onAdvance: onAdvance,
              )
            : ReviewTextDialog(
                initialText: initial,
                strings: strings,
                title: strings.manualReviewEditTitle,
                saveLabel: strings.manualReviewSave,
                maxLines: 8,
                preview: preview,
                onAdvance: onAdvance,
              ),
      );
      if (!mounted || result == null) return;
      final index = _blocks.indexOf(block);
      if (index < 0) return;
      final edit = initial == null
          ? result
          : TranslationReviewStore.editText(markup, result);
      setState(() {
        _edits[block.key] = edit;
        _reviewed.add(block.key);
        block.updateEdit(edit);
        _filterBlocks();
      });
      if (!advance) return;
      final next = _nextPending(index);
      if (next == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.isChinese
                  ? '当前范围内没有待核对段落。'
                  : 'No pending paragraphs in this selection.',
            ),
          ),
        );
        return;
      }
      block = next;
    }
  }

  Widget _filters(AppStrings strings) => Row(
    children: [
      Expanded(
        child: DropdownButton<_ReviewFilter>(
          isExpanded: true,
          value: _filter,
          items: [
            for (final filter in _ReviewFilter.values)
              DropdownMenuItem(
                value: filter,
                child: Text(switch (filter) {
                  _ReviewFilter.all =>
                    strings.isChinese ? '全部段落' : 'All paragraphs',
                  _ReviewFilter.pending => strings.manualReviewPending,
                  _ReviewFilter.reviewed => strings.manualReviewReviewed,
                  _ReviewFilter.edited => strings.manualReviewEdited,
                }, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (value) => setState(() {
            _filter = value!;
            _filterBlocks();
          }),
        ),
      ),
      if (_chapters.isNotEmpty) ...[
        const SizedBox(width: 12),
        Expanded(
          child: DropdownButton<String>(
            isExpanded: true,
            value: _chapter,
            items: [
              DropdownMenuItem(
                value: '',
                child: Text(strings.isChinese ? '全部章节' : 'All chapters'),
              ),
              for (final chapter in _chapters)
                DropdownMenuItem(
                  value: chapter,
                  child: Text(chapter, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (value) => setState(() {
              _chapter = value!;
              _filterBlocks();
            }),
          ),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final strings = _strings;
    return PopScope<ManualReviewSelection>(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, ManualReviewSelection? result) {
        if (didPop) return;
        Navigator.of(
          context,
        ).pop(ManualReviewSelection(Map.of(_edits), Set.of(_reviewed)));
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(strings.manualReviewTitle),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(
                context,
                ManualReviewSelection(Map.of(_edits), Set.of(_reviewed)),
              ),
              child: Tooltip(
                message: strings.isChinese
                    ? '返回复核页后，点击本地导出生成新的译本。'
                    : 'Export locally on the review page to create a new edition.',
                child: Text(strings.manualReviewKeepChoices),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(strings.manualReviewHelp),
                  const SizedBox(height: 12),
                  TextField(
                    decoration: InputDecoration(
                      labelText: strings.manualReviewSearch,
                      prefixIcon: const Icon(Icons.search),
                    ),
                    onChanged: (value) =>
                        _search.update(value, () => setState(_filterBlocks)),
                  ),
                  _filters(strings),
                  Text(
                    strings.manualReviewCounts(
                      _matches.length,
                      _reviewed.length,
                      _edits.length,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _matches.isEmpty
                  ? Center(child: Text(strings.reviewNoSearchMatches))
                  : ListView.builder(
                      key: ValueKey((_filter, _chapter, _search.query)),
                      itemCount: _matches.length,
                      itemBuilder: (context, index) =>
                          _paragraph(_matches[index], strings),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _paragraph(ManualReviewBlock block, AppStrings strings) {
    final key = block.key;
    final edited = _edits.containsKey(key);
    final reviewed = _reviewed.contains(key);
    final status = edited
        ? strings.manualReviewEdited
        : reviewed
        ? strings.manualReviewReviewed
        : strings.manualReviewPending;
    return Card(
      key: ValueKey(key),
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: ExpansionTile(
        key: ValueKey(key),
        title: Text(block.source, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text('${block.id} · $status'),
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  strings.sourcePreview,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                SelectableText(block.source),
                const SizedBox(height: 12),
                Text(
                  strings.manualReviewCurrent,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                SelectableText(block.text),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(strings.manualReviewConfirmParagraph),
                  value: reviewed,
                  onChanged: (value) => setState(() {
                    if (value == true) {
                      _reviewed.add(key);
                    } else {
                      _reviewed.remove(key);
                    }
                    _filterBlocks();
                  }),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: () => _edit(block),
                      icon: const Icon(Icons.edit_outlined),
                      label: Text(strings.manualReviewEditParagraph),
                    ),
                    if (edited)
                      TextButton(
                        onPressed: () => setState(() {
                          _edits.remove(key);
                          _reviewed.remove(key);
                          block.updateEdit(null);
                          _filterBlocks();
                        }),
                        child: Text(strings.manualReviewUndo),
                      ),
                  ],
                ),
                if (block.editableText == null)
                  Text(strings.manualReviewInlineHelp),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
