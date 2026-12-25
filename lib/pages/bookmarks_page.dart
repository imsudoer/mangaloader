import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/desktop/desktop_widgets.dart';
import 'package:mangaloader/l10n/strings/bookmarks_strings.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/services/reader_bookmarks.dart';
import 'package:mangaloader/services/update_checker.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/widgets/glass_scrollbar.dart';
import 'package:mangaloader/widgets/skeleton.dart';
import 'package:mangaloader/widgets/empty_state.dart';

/// A bookmark paired with the title metadata the list needs to render it.
class BookmarkedEntry {
  const BookmarkedEntry({
    required this.bookmark,
    required this.title,
    required this.coverUrl,
  });

  final ReaderBookmark bookmark;
  final String title;
  final String coverUrl;
}

final bookmarksProvider =
    StateNotifierProvider.autoDispose<BookmarksNotifier, AsyncValue<List<BookmarkedEntry>>>(
  (ref) => BookmarksNotifier(),
);

class BookmarksNotifier extends StateNotifier<AsyncValue<List<BookmarkedEntry>>> {
  BookmarksNotifier() : super(const AsyncValue.loading()) {
    load();
  }

  Future<void> load() async {
    try {
      final entries = await _loadEntries();
      if (!mounted) return;
      state = AsyncValue.data(entries);
    } catch (error, stack) {
      if (!mounted) return;
      state = AsyncValue.error(error, stack);
    }
  }

  Future<void> remove(BookmarkedEntry entry) async {
    final current = state.valueOrNull ?? const <BookmarkedEntry>[];
    state = AsyncValue.data([
      for (final item in current)
        if (item.bookmark.id != entry.bookmark.id) item,
    ]);
    await ReaderBookmarkService.remove(entry.bookmark);
  }

  Future<void> restore(BookmarkedEntry entry) async {
    await ReaderBookmarkService.toggle(entry.bookmark);
    await load();
  }

  Future<List<BookmarkedEntry>> _loadEntries() async {
    final bookmarks = await ReaderBookmarkService.all();
    if (bookmarks.isEmpty) return const [];

    var libraryById = <int, LibraryEntry>{};
    try {
      final library = await rust_storage.getAllLibraryManga();
      libraryById = {
        for (final entry in library) entry.mangaId.toInt(): entry,
      };
    } catch (error) {
      debugPrint('Unable to read library for bookmarks: $error');
    }

    final cachedBySlug = <String, MangaDetails?>{};
    final entries = <BookmarkedEntry>[];
    for (final bookmark in bookmarks) {
      final libraryEntry = libraryById[bookmark.mangaId];
      String title;
      String coverUrl;
      if (libraryEntry != null) {
        title = libraryEntry.rusName.isNotEmpty
            ? libraryEntry.rusName
            : libraryEntry.name;
        coverUrl = libraryEntry.coverUrl;
      } else {
        MangaDetails? details;
        if (bookmark.slugUrl.isNotEmpty) {
          if (cachedBySlug.containsKey(bookmark.slugUrl)) {
            details = cachedBySlug[bookmark.slugUrl];
          } else {
            try {
              details = await rust_storage.getCachedManga(
                slugUrl: bookmark.slugUrl,
              );
            } catch (error) {
              debugPrint('Unable to read cached manga for bookmark: $error');
            }
            cachedBySlug[bookmark.slugUrl] = details;
          }
        }
        final rusName = details?.rusName ?? '';
        final name = details?.name ?? '';
        title = rusName.isNotEmpty
            ? rusName
            : (name.isNotEmpty ? name : bookmark.slugUrl);
        coverUrl = details?.coverUrl ?? '';
      }

      if (isRuStoreBuild &&
          (ContentFilter.isBlockedText(title) ||
              ContentFilter.isBlockedText(bookmark.slugUrl))) {
        continue;
      }
      entries.add(
        BookmarkedEntry(
          bookmark: bookmark,
          title: title,
          coverUrl: coverUrl,
        ),
      );
    }
    return entries;
  }
}

class BookmarksPage extends ConsumerStatefulWidget {
  const BookmarksPage({super.key});

  @override
  ConsumerState<BookmarksPage> createState() => _BookmarksPageState();
}

class _BookmarksPageState extends ConsumerState<BookmarksPage> {
  @override
  Widget build(BuildContext context) {
    final s = BookmarksStrings.of(context);
    final bookmarksAsync = ref.watch(bookmarksProvider);

    if (isDesktopPlatform) {
      ref.listen<int>(desktopRefreshProvider, (_, __) {
        ref.read(bookmarksProvider.notifier).load();
      });
    }

    return Scaffold(
      appBar: AppBar(title: Text(s.title)),
      body: bookmarksAsync.when(
        data: (entries) => entries.isEmpty
            ? _buildEmpty(context, s)
            : isDesktopPlatform
                ? _buildDesktopList(context, s, entries)
                : _buildMobileList(context, s, entries),
        loading: () => const DesktopWidthLimit(
          maxWidth: DesktopLayout.tableMaxWidth,
          child: SkeletonList(),
        ),
        error: (error, _) => _buildError(context, s, error),
      ),
    );
  }

  Widget _buildMobileList(
    BuildContext context,
    BookmarksStrings s,
    List<BookmarkedEntry> entries,
  ) {
    return RefreshIndicator(
      onRefresh: () => ref.read(bookmarksProvider.notifier).load(),
      child: GlassScrollbar(
        child: ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          itemCount: entries.length,
          itemBuilder: (context, index) =>
              _buildMobileCard(context, s, entries[index]),
        ),
      ),
    );
  }

  Widget _buildMobileCard(
    BuildContext context,
    BookmarksStrings s,
    BookmarkedEntry entry,
  ) {
    final bookmark = entry.bookmark;
    final scheme = Theme.of(context).colorScheme;
    return Dismissible(
      key: ValueKey('bookmark_${bookmark.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        margin: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: scheme.error,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(Icons.delete_outline_rounded, color: context.tokens.onAccent),
      ),
      onDismissed: (_) async {
        await _remove(entry);
      },
      child: Card(
        margin: const EdgeInsets.symmetric(vertical: 4),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: context.tokens.border),
        ),
        child: InkWell(
          onTap: () => _openEntry(entry),
          onLongPress: () => _showMobileMenu(entry, s),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                _buildCover(entry.coverUrl, width: 48, height: 68),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _titleFor(entry, s),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _chapterLine(bookmark, s),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: scheme.onSurface.withValues(alpha: 0.8),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: context.tokens.caution.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              s.pageLabel('${bookmark.pageIndex + 1}'),
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: context.tokens.caution,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _formatDate(bookmark.createdAt, s),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: scheme.onSurface.withValues(alpha: 0.45),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurface.withValues(alpha: 0.35),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopList(
    BuildContext context,
    BookmarksStrings s,
    List<BookmarkedEntry> entries,
  ) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: DesktopLayout.tableMaxWidth),
        child: GlassScrollbar(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Card(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(
                    color: context.tokens.borderStrong,
                    width: 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DesktopTableHeader(
                      children: [
                        const SizedBox(width: 52),
                        DesktopTableHeaderCell(label: s.columnTitle, flex: 4),
                        DesktopTableHeaderCell(label: s.columnChapter, flex: 3),
                        DesktopTableHeaderCell(label: s.columnPage, flex: 2),
                        DesktopTableHeaderCell(label: s.columnAdded, flex: 2),
                        const SizedBox(width: 88),
                      ],
                    ),
                    for (var index = 0; index < entries.length; index++)
                      _buildDesktopRow(
                        context,
                        s,
                        entries[index],
                        showDivider: index > 0,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopRow(
    BuildContext context,
    BookmarksStrings s,
    BookmarkedEntry entry, {
    required bool showDivider,
  }) {
    final bookmark = entry.bookmark;
    return DesktopHoverSurface(
      onTap: () => _openEntry(entry),
      onSecondaryTapDown: (details) =>
          _showDesktopMenu(entry, details.globalPosition, s),
      builder: (context, hovered) {
        return Container(
          height: 60,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: hovered
                ? context.tokens.hoverSubtle
                : Colors.transparent,
            border: showDivider
                ? Border(
                    top: BorderSide(color: context.tokens.border, width: 1),
                  )
                : null,
          ),
          child: Row(
            children: [
              _buildCover(entry.coverUrl, width: 38, height: 50),
              const SizedBox(width: 14),
              Expanded(
                flex: 4,
                child: Text(
                  _titleFor(entry, s),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: context.tokens.textPrimary,
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  _chapterLine(bookmark, s),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: context.tokens.textPrimary,
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  s.pageLabel('${bookmark.pageIndex + 1}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: context.tokens.textPrimary,
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  _formatDate(bookmark.createdAt, s),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: context.tokens.textSecondary,
                  ),
                ),
              ),
              SizedBox(
                width: 88,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    IconButton(
                      tooltip: s.openPage,
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.play_arrow_rounded, size: 19),
                      onPressed: () => _openEntry(entry),
                    ),
                    IconButton(
                      tooltip: s.deleteBookmark,
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 17,
                        color: context.tokens.error,
                      ),
                      onPressed: () => _remove(entry),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildEmpty(BuildContext context, BookmarksStrings s) {
    return EmptyState(
      icon: Icons.bookmarks_outlined,
      title: s.emptyTitle,
      message: s.emptySubtitle,
      actionLabel: s.goToLibrary,
      actionIcon: Icons.collections_bookmark_outlined,
      onAction: () => context.go('/library'),
    );
  }

  Widget _buildError(BuildContext context, BookmarksStrings s, Object error) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 56, color: scheme.error),
            const SizedBox(height: 12),
            Text(
              s.errorLoading('$error'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: scheme.onSurface.withValues(alpha: 0.75),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => ref.read(bookmarksProvider.notifier).load(),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(s.retry),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCover(String url, {required double width, required double height}) {
    final placeholder = Container(
      width: width,
      height: height,
      color: context.tokens.border,
      child: Icon(
        Icons.menu_book_rounded,
        size: 15,
        color: context.tokens.textSecondary,
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: url.isEmpty
          ? placeholder
          : CachedNetworkImage(
              imageUrl: url,
              width: width,
              height: height,
              fit: BoxFit.cover,
              placeholder: (_, __) => Container(
                width: width,
                height: height,
                color: context.tokens.border,
              ),
              errorWidget: (_, __, ___) => placeholder,
            ),
    );
  }

  String _titleFor(BookmarkedEntry entry, BookmarksStrings s) {
    if (entry.title.isNotEmpty) return entry.title;
    final chapterTitle = entry.bookmark.chapterTitle;
    return chapterTitle.isNotEmpty ? chapterTitle : s.unknownTitle;
  }

  String _chapterLine(ReaderBookmark bookmark, BookmarksStrings s) {
    final label = s.chapterLabel(bookmark.volume, bookmark.number);
    if (bookmark.chapterTitle.isEmpty || bookmark.chapterTitle == label) {
      return label;
    }
    return '$label · ${bookmark.chapterTitle}';
  }

  String _formatDate(DateTime date, BookmarksStrings s) {
    final local = date.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(local.year, local.month, local.day);
    final diffDays = today.difference(day).inDays;
    final time =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    if (diffDays == 0) return s.todayAt(time);
    if (diffDays == 1) return s.yesterdayAt(time);
    if (diffDays > 1 && diffDays < 7) return s.daysAgo('$diffDays');
    return '${local.day.toString().padLeft(2, '0')}.'
        '${local.month.toString().padLeft(2, '0')}.${local.year}';
  }

  Future<void> _remove(BookmarkedEntry entry) async {
    final s = BookmarksStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await ref.read(bookmarksProvider.notifier).remove(entry);
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(s.bookmarkRemoved),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: s.undo,
          onPressed: () {
            ref.read(bookmarksProvider.notifier).restore(entry);
          },
        ),
      ),
    );
  }

  Future<void> _openEntry(BookmarkedEntry entry) async {
    final bookmark = entry.bookmark;
    if (bookmark.slugUrl.isEmpty) return;
    await context.push(
      '/read/${bookmark.slugUrl}/${bookmark.volume}/${bookmark.number}?page=${bookmark.pageIndex}',
    );
    if (!mounted) return;
    ref.invalidate(bookmarksProvider);
  }

  Future<void> _showMobileMenu(
    BookmarkedEntry entry,
    BookmarksStrings s,
  ) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: context.tokens.surfaceRaised,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.play_arrow_rounded, color: context.tokens.accent),
                title: Text(s.openPage),
                onTap: () => Navigator.pop(ctx, 'read'),
              ),
              ListTile(
                leading: Icon(Icons.open_in_new_rounded, color: context.tokens.textPrimary),
                title: Text(s.openTitle),
                onTap: () => Navigator.pop(ctx, 'details'),
              ),
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: context.tokens.error),
                title: Text(s.deleteBookmark, style: TextStyle(color: context.tokens.error)),
                onTap: () => Navigator.pop(ctx, 'remove'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'read') {
      await _openEntry(entry);
    } else if (action == 'details') {
      await context.push('/manga/${entry.bookmark.slugUrl}');
    } else if (action == 'remove') {
      await _remove(entry);
    }
  }

  Future<void> _showDesktopMenu(
    BookmarkedEntry entry,
    Offset position,
    BookmarksStrings s,
  ) async {
    final action = await showDesktopMenu<String>(
      context: context,
      globalPosition: position,
      items: [
        desktopMenuItem(
          value: 'read',
          icon: Icons.play_arrow_rounded,
          label: s.openPage,
        ),
        desktopMenuItem(
          value: 'details',
          icon: Icons.open_in_new_rounded,
          label: s.openTitle,
        ),
        const PopupMenuDivider(),
        desktopMenuItem(
          value: 'remove',
          icon: Icons.delete_outline_rounded,
          label: s.deleteBookmark,
          destructive: true,
        ),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'read') {
      await _openEntry(entry);
    } else if (action == 'details') {
      await context.push('/manga/${entry.bookmark.slugUrl}');
    } else if (action == 'remove') {
      await _remove(entry);
    }
  }
}
