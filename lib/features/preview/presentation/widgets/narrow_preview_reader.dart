import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../translation/domain/models/inspected_chapter.dart';
import '../../application/preview_block_reader.dart';
import '../../application/preview_reading_store.dart';
import '../preview_strings.dart';
import 'chapter_preview_content.dart';
import 'preview_passages.dart';
import 'reading_settings.dart';

class NarrowPreviewReader extends StatefulWidget {
  const NarrowPreviewReader({
    super.key,
    required this.book,
    required this.store,
    required this.excerpt,
    required this.chapter,
    required this.index,
    required this.count,
    required this.onSelect,
  });

  final String book;
  final PreviewReadingStore store;
  final ChapterPreviewContent excerpt;
  final InspectedChapter? chapter;
  final int index;
  final int count;
  final ValueChanged<int> onSelect;

  @override
  State<NarrowPreviewReader> createState() => _NarrowPreviewReaderState();
}

class _NarrowPreviewReaderState extends State<NarrowPreviewReader> {
  PreviewBlockReader? _reader;
  Future<PreviewBlockText>? _content;
  int _passage = -1;
  double _drag = 0;
  bool _showExcerpt = false;

  void _load() {
    if (_showExcerpt) return;
    final chapter = widget.chapter;
    if (chapter == null) {
      _reader = null;
      _content = null;
      return;
    }
    final position = widget.store.position(widget.book);
    final passage = position.chapter == widget.index
        ? position.passage.clamp(0, chapter.blocks.length - 1)
        : 0;
    if (_reader?.chapter.blocks != chapter.blocks ||
        _reader?.chapter.sourceIdentity != chapter.sourceIdentity) {
      _reader = PreviewBlockReader(
        chapter,
        () => !mounted || widget.chapter?.blocks != chapter.blocks,
      );
    } else if (_passage == passage) {
      return;
    }
    _passage = passage;
    _content = _reader!.read(passage);
  }

  final _bodyKey = GlobalKey();
  final _scrollController = ScrollController();
  Object? _lastScrollContext;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(NarrowPreviewReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    _load();
  }

  void _go(int passage, [int page = 0]) {
    widget.store.remember(widget.book, (
      chapter: widget.index,
      passage: passage,
      page: page,
    ));
  }

  void _swipe(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (_drag.abs() < 48 && velocity.abs() < 450) return;
    final direction = (_drag.abs() >= 48 ? _drag : velocity).sign.toInt();
    final next = widget.index - direction;
    if (next >= 0 && next < widget.count) widget.onSelect(next);
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.excerpt.strings;
    final chapter = widget.excerpt.chapter;
    final store = widget.store;
    final reading = widget.chapter != null && !_showExcerpt;
    final count = widget.chapter?.blocks.length ?? 0;
    final position = store.position(widget.book);
    final requestedPage =
        position.chapter == widget.index && position.passage == _passage
        ? position.page
        : 0;
    final scrollContext = (reading, _passage, requestedPage);
    if (_lastScrollContext != null && _lastScrollContext != scrollContext) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          _scrollController.jumpTo(0);
        }
      });
    }
    _lastScrollContext = scrollContext;
    final header = Row(
      children: [
        Expanded(
          child: Tooltip(
            message: strings.chapterChecklist,
            child: TextButton(
              onPressed: Scaffold.of(context).openDrawer,
              style: TextButton.styleFrom(
                alignment: AlignmentDirectional.centerStart,
                padding: EdgeInsets.zero,
              ),
              child: Row(
                children: [
                  const Icon(Icons.list_rounded),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Semantics(
                      liveRegion: true,
                      header: true,
                      child: Text(
                        chapter.title.isEmpty
                            ? strings.chapterChecklist
                            : chapter.title,
                        style: Theme.of(context).textTheme.titleMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (widget.chapter != null)
          IconButton(
            tooltip: reading ? strings.searchExcerpt : strings.readChapter,
            icon: Icon(reading ? Icons.search : Icons.menu_book_outlined),
            onPressed: () => setState(() {
              _showExcerpt = !_showExcerpt;
              _load();
            }),
          ),
        IconButton(
          tooltip: strings.readingSettings,
          icon: const Icon(Icons.text_fields),
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (_) => ReadingSettings(
              store: store,
              strings: strings,
              hasTranslation:
                  chapter.translatedBlockCount > 0 ||
                  (chapter.translatedBody?.trim().isNotEmpty ?? false),
            ),
          ),
        ),
      ],
    );
    final navigation = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IconButton(
          tooltip: strings.previousChapter,
          onPressed: widget.index > 0
              ? () => widget.onSelect(widget.index - 1)
              : null,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        if (reading && count > 1)
          IconButton(
            tooltip: strings.previousPassage,
            onPressed: _passage > 0 ? () => _go(_passage - 1) : null,
            icon: const Icon(Icons.chevron_left),
          ),
        Semantics(
          liveRegion: true,
          child: Text(
            reading && count > 1
                ? strings.passagePosition(_passage + 1, count)
                : '${strings.chapterLabel} ${widget.index + 1} / ${widget.count}',
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
        if (reading && count > 1)
          IconButton(
            tooltip: strings.nextPassage,
            onPressed: _passage + 1 < count ? () => _go(_passage + 1) : null,
            icon: const Icon(Icons.chevron_right),
          ),
        IconButton(
          tooltip: strings.nextChapter,
          onPressed: widget.index + 1 < widget.count
              ? () => widget.onSelect(widget.index + 1)
              : null,
          icon: const Icon(Icons.skip_next_rounded),
        ),
      ],
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      excludeFromSemantics: true,
      onHorizontalDragStart: (_) => _drag = 0,
      onHorizontalDragUpdate: (details) => _drag += details.delta.dx,
      onHorizontalDragEnd: _swipe,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Keep the toolbar reachable even with a keyboard, large text or a short window.
          final scale = math.max(
            1.0,
            MediaQuery.textScalerOf(context).scale(16) / 16,
          );
          final pinned =
              constraints.maxHeight >= 220 * scale &&
              constraints.maxWidth >= 300 * scale;
          final body = SingleChildScrollView(
            key: _bodyKey,
            controller: _scrollController,
            padding: const EdgeInsets.only(bottom: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!pinned) ...[header, navigation],
                if (reading) ...[
                  ?widget.excerpt.warningNavigation,
                  const SizedBox(height: 12),
                  FutureBuilder<PreviewBlockText>(
                    future: _content,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const LinearProgressIndicator();
                      }
                      final text = snapshot.data;
                      if (text == null) {
                        return Column(
                          children: [
                            Text(strings.previewBlockLoadFailed),
                            TextButton(
                              onPressed: () => setState(
                                () => _content = _reader!.read(_passage),
                              ),
                              child: Text(strings.retryJob),
                            ),
                          ],
                        );
                      }
                      return _passages(text, requestedPage);
                    },
                  ),
                ] else
                  widget.excerpt,
              ],
            ),
          );
          if (!pinned) return body;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              navigation,
              const Divider(height: 1),
              Expanded(child: body),
            ],
          );
        },
      ),
    );
  }

  Widget _passages(PreviewBlockText text, int requestedPage) {
    final strings = widget.excerpt.strings;
    final store = widget.store;
    final mode = readingModeFor(store.mode, text.source, text.translation);
    final length = switch (mode) {
      ReadingMode.source => text.source.length,
      ReadingMode.translation => text.translation.length,
      ReadingMode.bilingual => math.max(
        text.source.length,
        text.translation.length,
      ),
    };
    final last = math.max(0, length - 1) ~/ previewPageSize;
    final page = requestedPage.clamp(0, last);
    final source = previewPageText(text.source, page);
    final translation = previewPageText(text.translation, page);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (last > 0)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.center,
            children: [
              IconButton(
                tooltip: strings.previousBlockPage,
                onPressed: page > 0 ? () => _go(_passage, page - 1) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Semantics(
                liveRegion: true,
                child: Text(strings.chapterBlockPage(page + 1)),
              ),
              IconButton(
                tooltip: strings.nextBlockPage,
                onPressed: page < last ? () => _go(_passage, page + 1) : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        PreviewPassages(
          strings: strings,
          source: source,
          translation: translation,
          parallel: false,
          pattern: null,
          sourcePlaceholder: strings.previewSourceUnavailable,
          mode: mode == ReadingMode.bilingual
              ? readingModeFor(mode, source, translation)
              : mode,
          fontSize: store.fontSize.toDouble(),
          lineHeight: store.lineHeight / 10,
        ),
      ],
    );
  }
}
