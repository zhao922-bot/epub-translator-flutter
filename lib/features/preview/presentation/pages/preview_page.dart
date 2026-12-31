import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/widgets/page_scaffold.dart';
import '../../../translation/application/translation_dashboard_controller.dart';
import '../../../translation/domain/models/inspected_chapter.dart';
import '../../application/preview_provider.dart';
import '../../application/preview_reading_store.dart';
import '../preview_strings.dart';
import '../widgets/chapter_block_dialog.dart';
import '../widgets/chapter_checklist.dart';
import '../widgets/chapter_preview_content.dart';
import '../widgets/narrow_preview_reader.dart';
import '../widgets/warning_navigation.dart';

class PreviewPage extends ConsumerStatefulWidget {
  const PreviewPage({super.key});

  @override
  ConsumerState<PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends ConsumerState<PreviewPage> {
  final _readerScaffold = GlobalKey<ScaffoldState>();
  bool _warningRoute = false;
  bool _warningsOnly = false;
  bool _pendingWarning = false;
  bool _openFlaggedBlock = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final query = GoRouter.maybeOf(context) == null
        ? const <String, String>{}
        : GoRouterState.of(context).uri.queryParameters;
    final warningRoute = query['warnings'] == '1';
    final focusBlock = warningRoute && query['focus'] == 'block';
    if (warningRoute == _warningRoute && focusBlock == _openFlaggedBlock) {
      return;
    }
    _openFlaggedBlock = focusBlock;
    _warningRoute = warningRoute;
    _pendingWarning = warningRoute;
    _warningsOnly = warningRoute;
  }

  // Match real block IDs in reading order. Stale or missing IDs leave the
  // reader at the warning chapter instead of pointing at unrelated text.
  List<int> _warningIndices(InspectedChapter chapter) {
    if (chapter.warningBlockIds.isEmpty) return const [];
    final ids = chapter.warningBlockIds.toSet();
    return [
      for (var i = 0; i < chapter.blocks.length; i++)
        if (ids.contains(chapter.blocks[i].id)) i,
    ];
  }

  bool _showFlaggedBlocks(AppStrings strings, {int? start, String query = ''}) {
    final book = ref.read(previewBookKeyProvider);
    final chapters = ref.read(previewChaptersProvider);
    final inspected = ref.read(translationDashboardProvider).inspectedChapters;
    final groups = <({int index, int offset, List<int> flags})>[];
    var total = 0;
    for (var i = 0; i < chapters.length && i < inspected.length; i++) {
      if (!chapters[i].hasWarnings || inspected[i].path != chapters[i].path) {
        continue;
      }
      final flags = _warningIndices(inspected[i]);
      if (flags.isEmpty) continue;
      groups.add((index: i, offset: total, flags: flags));
      total += flags.length;
    }
    if (groups.isEmpty) return false;
    var active = start == null ? 0 : groups.indexWhere((g) => g.index == start);
    if (active < 0) return false;
    var backwards = false;
    _select(groups[active].index);
    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, updateDialog) {
          void move(int delta) {
            if (!mounted || book != ref.read(previewBookKeyProvider)) {
              Navigator.of(dialogContext).pop();
              return;
            }
            updateDialog(() {
              active += delta;
              backwards = delta < 0;
            });
            _select(groups[active].index);
          }

          final group = groups[active];
          return ChapterBlockDialog(
            key: ValueKey(group.index),
            chapter: inspected[group.index],
            strings: strings,
            initialQuery: query,
            warningIndices: group.flags,
            focusWarning: true,
            startAtLastWarning: backwards,
            linkedWarnings: (
              offset: group.offset,
              total: total,
              previousChapter: active > 0 ? () => move(-1) : null,
              nextChapter: active + 1 < groups.length ? () => move(1) : null,
            ),
          );
        },
      ),
    );
    return true;
  }

  void _select(int index) {
    _pendingWarning = false;
    _readerScaffold.currentState?.closeDrawer();
    final book = ref.read(previewBookKeyProvider);
    ref.read(previewReadingProvider).remember(book, (
      chapter: index,
      passage: 0,
      page: 0,
    ));
    ref.read(previewSelectedIndexProvider.notifier).state = index;
  }

  @override
  void initState() {
    super.initState();
    ref.listenManual(previewSelectionProvider, (_, selection) {
      if (selection.index == selection.safeIndex) return;
      // Route entry can notify during widget mounting. Recheck after mounting
      // so an intervening chapter update or selection wins.
      Future.microtask(() {
        if (!mounted) return;
        final current = ref.read(previewSelectionProvider);
        if (current.index != current.safeIndex) {
          ref.read(previewSelectedIndexProvider.notifier).state =
              current.safeIndex;
        }
      });
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) {
    final chapters = ref.watch(previewChaptersProvider);
    final selection = ref.watch(previewSelectionProvider);
    // The preview only needs the inspected chapters (for the excerpt) and
    // the run-active flag (to disable the checklist); watching the whole
    // dashboard state would rebuild this page on every log tick.
    final previewState = ref.watch(
      translationDashboardProvider.select(
        (s) => (
          inspectedChapters: s.inspectedChapters,
          isRunActive: s.isRunActive,
          hasInput: s.inputPath.trim().isNotEmpty,
        ),
      ),
    );
    final controller = ref.read(translationDashboardProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    // Recovery runs off the UI isolate and can fail (e.g. the isolate is
    // killed); surface the failure with a retry entry instead of silently
    // projecting empty excerpts / "no translation yet".
    final recovery = ref.watch(previewRecoveryProvider);
    final empty = previewState.inspectedChapters.isEmpty || chapters.isEmpty;
    final warnings = [
      for (var i = 0; i < chapters.length; i++)
        if (chapters[i].hasWarnings) i,
    ];
    // A direct link can arrive before the book. Apply it once, then leave
    // user navigation alone when asynchronous excerpt recovery completes.
    final focusFirst = _pendingWarning && !empty && warnings.isNotEmpty;
    final safeIndex = focusFirst ? warnings.first : selection.safeIndex;
    if (focusFirst) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_pendingWarning) return;
        final current = ref.read(previewChaptersProvider);
        final first = current.indexWhere((chapter) => chapter.hasWarnings);
        if (first < 0) return;
        if (!_openFlaggedBlock ||
            ModalRoute.of(context)?.isCurrent == false ||
            !_showFlaggedBlocks(strings)) {
          _select(first);
        }
      });
    }
    final book = ref.watch(previewBookKeyProvider);
    final windowWidth = MediaQuery.sizeOf(context).width;
    final headerTextScale = MediaQuery.textScalerOf(context).scale(1);
    final sidebarWidth = windowWidth >= 760 ? 72.0 : 0.0;
    final contentAreaWidth = windowWidth - sidebarWidth;
    final horizontalPadding = contentAreaWidth < 600 ? 32.0 : 64.0;
    // The navigation bar already identifies this tab. On short screens keep
    // the action in the initial viewport, also with a large system font.
    final compact = empty
        ? MediaQuery.sizeOf(context).height < 240 + 104 * headerTextScale
        : (contentAreaWidth - horizontalPadding) < 800 * headerTextScale;
    final returnToBook = previewState.hasInput || previewState.isRunActive;
    return PageScaffold(
      title: compact ? '' : strings.previewTitle,
      subtitle: compact ? '' : strings.previewSubtitle,
      scrollBody: false,
      child: empty
          ? LayoutBuilder(
              builder: (context, box) {
                final short = compact || box.maxHeight < 240;
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: box.maxHeight),
                    child: Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: short ? 8 : 20,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!short) ...[
                              Icon(
                                Icons.auto_stories_outlined,
                                size: 38,
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(height: 18),
                            ],
                            Text(
                              returnToBook
                                  ? strings.pendingPreview
                                  : strings.noPreviewYet,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            SizedBox(height: short ? 10 : 18),
                            FilledButton.icon(
                              onPressed: () async {
                                final current = ref.read(
                                  translationDashboardProvider,
                                );
                                context.go('/');
                                if (!current.isRunActive &&
                                    current.inputPath.trim().isEmpty) {
                                  await controller.pickInputPath();
                                }
                              },
                              icon: Icon(
                                returnToBook
                                    ? Icons.arrow_back
                                    : Icons.upload_file_outlined,
                                size: 18,
                              ),
                              label: Text(
                                returnToBook
                                    ? strings.returnToBook
                                    : strings.chooseEpub,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (recovery.hasError)
                  _PreviewRecoveryErrorBanner(
                    message: strings.previewRecoveryFailed,
                    retryLabel: strings.retryJob,
                    onRetry: () => ref.invalidate(previewRecoveryProvider),
                  ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final selected = chapters[safeIndex];
                      final inspected =
                          safeIndex < previewState.inspectedChapters.length
                          ? previewState.inspectedChapters[safeIndex]
                          : null;
                      final textScale = MediaQuery.textScalerOf(
                        context,
                      ).scale(1);
                      final wide = constraints.maxWidth >= 800 * textScale;
                      final parallel = constraints.maxWidth >= 1040 * textScale;
                      final checklist = ChapterChecklist(
                        chapters: chapters,
                        selectedIndex: safeIndex,
                        strings: strings,
                        enabled: !previewState.isRunActive,
                        selectedBlocks: previewState.inspectedChapters
                            .where((c) => c.includeInTranslation)
                            .fold<int>(0, (sum, c) => sum + c.blocks.length),
                        onClose: wide
                            ? null
                            : () => _readerScaffold.currentState?.closeDrawer(),
                        onSelect: (index) {
                          if (!wide && index == safeIndex) {
                            _readerScaffold.currentState?.closeDrawer();
                            return;
                          }
                          _select(index);
                        },
                        warningsOnly: _warningsOnly && warnings.isNotEmpty,
                        onWarningsOnlyChanged: (value) => setState(() {
                          _pendingWarning = false;
                          _warningsOnly = value;
                        }),
                        onToggle: controller.toggleChapterInclusion,
                        onReset: controller.resetChapterSelection,
                        onPreset: controller.applyChapterSelectionPreset,
                      );
                      final blockChapter =
                          inspected != null &&
                              inspected.path == selected.path &&
                              inspected.blocks.isNotEmpty
                          ? inspected
                          : null;
                      final flaggedBlocks =
                          selected.hasWarnings && blockChapter != null
                          ? _warningIndices(blockChapter)
                          : const <int>[];
                      void browse(String query, {bool focusWarning = false}) {
                        if (blockChapter == null) return;
                        if (focusWarning &&
                            _showFlaggedBlocks(
                              strings,
                              start: safeIndex,
                              query: query,
                            )) {
                          return;
                        }
                        showDialog<void>(
                          context: context,
                          builder: (_) => ChapterBlockDialog(
                            chapter: blockChapter,
                            strings: strings,
                            initialQuery: query,
                            warningIndices: flaggedBlocks,
                            focusWarning: focusWarning,
                          ),
                        );
                      }

                      ChapterPreviewContent excerpt([
                        PreviewReadingStore? reading,
                      ]) => ChapterPreviewContent(
                        reading: reading,
                        chapter: selected,
                        strings: strings,
                        parallel: parallel,
                        warningNavigation:
                            warnings.isNotEmpty &&
                                (_warningsOnly || selected.hasWarnings)
                            ? WarningNavigation(
                                strings: strings,
                                indices: warnings,
                                current: safeIndex,
                                onSelect: _select,
                                onOpenBlock: flaggedBlocks.isEmpty
                                    ? null
                                    : () => browse('', focusWarning: true),
                              )
                            : null,
                        onBrowseBlocks:
                            blockChapter != null &&
                                (selected.hasTruncatedExcerpt ||
                                    selected.hasWarnings &&
                                        flaggedBlocks.isEmpty)
                            ? browse
                            : null,
                      );
                      if (wide) {
                        final detail = SingleChildScrollView(
                          key: ValueKey(selected.path),
                          padding: const EdgeInsets.only(bottom: 28),
                          child: excerpt(),
                        );
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 20),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SizedBox(width: 260, child: checklist),
                              const SizedBox(width: 24),
                              const VerticalDivider(width: 1),
                              const SizedBox(width: 24),
                              Expanded(child: detail),
                            ],
                          ),
                        );
                      }
                      return Scaffold(
                        key: _readerScaffold,
                        resizeToAvoidBottomInset: false,
                        drawerEnableOpenDragGesture: false,
                        drawer: Drawer(
                          semanticLabel: strings.chapterChecklist,
                          child: SafeArea(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: checklist,
                            ),
                          ),
                        ),
                        // Passage and typography changes need not rebuild the checklist.
                        body: Consumer(
                          builder: (context, ref, _) {
                            final reading = ref.watch(previewReadingProvider);
                            return NarrowPreviewReader(
                              key: ValueKey((book, safeIndex, selected.path)),
                              book: book,
                              store: reading,
                              excerpt: excerpt(reading),
                              chapter: blockChapter,
                              index: safeIndex,
                              count: chapters.length,
                              onSelect: _select,
                            );
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}

/// Error banner shown when off-isolate preview recovery failed: the
/// excerpts below may be empty, and the retry button re-runs recovery.
class _PreviewRecoveryErrorBanner extends StatelessWidget {
  const _PreviewRecoveryErrorBanner({
    required this.message,
    required this.retryLabel,
    required this.onRetry,
  });

  final String message;
  final String retryLabel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      color: theme.colorScheme.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(
            Icons.error_outline,
            size: 20,
            color: theme.colorScheme.onErrorContainer,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
          TextButton(onPressed: onRetry, child: Text(retryLabel)),
        ],
      ),
    );
  }
}
