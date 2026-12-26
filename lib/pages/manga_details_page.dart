import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart' hide DownloadProgress;
import 'package:window_manager/window_manager.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:share_plus/share_plus.dart';
import 'package:mangaloader/l10n/strings/details_strings.dart';
import 'package:mangaloader/l10n/strings/error_strings.dart';
import 'package:mangaloader/providers/manga_provider.dart';
import 'package:mangaloader/providers/download_provider.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/providers/streak_provider.dart';
import 'package:mangaloader/providers/continue_reading_provider.dart';
import 'package:mangaloader/providers/reading_history_provider.dart';
import 'package:mangaloader/providers/anime_provider.dart';
import 'package:mangaloader/services/anime_search.dart';
import 'package:mangaloader/services/download_queue_service.dart';
import 'package:mangaloader/widgets/download_button.dart';
import 'package:mangaloader/widgets/glass_scrollbar.dart';
import 'package:mangaloader/widgets/skeleton.dart';
import 'package:mangaloader/widgets/error_placeholder.dart';
import 'package:mangaloader/widgets/cover_tilt.dart';
import 'package:mangaloader/widgets/manga_cover_showcase.dart';
import 'package:mangaloader/widgets/manga_card.dart' show coverHeroTag;
import 'package:mangaloader/widgets/manga_share_modal.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/utils/title_match.dart';
import 'package:mangaloader/utils/reading_order.dart';
import 'package:mangaloader/utils/html_text.dart';
import 'package:mangaloader/utils/comment_time.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/services/achievement_events.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/theme/app_theme.dart';
import 'package:mangaloader/theme/app_tokens.dart';

final mangaDownloadedChaptersProvider = FutureProvider.family<List<DownloadedChapterInfo>, int>((ref, mangaId) async {
  return rust_storage.getDownloadedChapters(mangaId: mangaId);
});

class MangaDetailsPage extends ConsumerStatefulWidget {
  final String slugUrl;
  const MangaDetailsPage({super.key, required this.slugUrl});

  @override
  ConsumerState<MangaDetailsPage> createState() => _MangaDetailsPageState();
}

class _MangaDetailsPageState extends ConsumerState<MangaDetailsPage> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  String _chapterSearchQuery = '';
  String _chapterFilter = 'all'; // 'all', 'downloaded', 'unread'
  bool _isAscending = true;
  bool _isBatchMode = false;
  int _desktopTab = 0;
  final Set<String> _selectedChapters = {};
  List<DownloadQueueItem> _queueItems = DownloadQueueService.instance.items;

  static const double _headerRevealRange = 220;
  final ValueNotifier<double> _headerProgress = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    DownloadQueueService.instance.queue.addListener(_syncQueueItems);
  }

  @override
  void dispose() {
    DownloadQueueService.instance.queue.removeListener(_syncQueueItems);
    _tabController.dispose();
    _headerProgress.dispose();
    super.dispose();
  }

  bool _handleHeaderScroll(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) return false;
    if (notification is! ScrollUpdateNotification && notification is! ScrollStartNotification) return false;
    final metrics = notification.metrics;
    final range = metrics.maxScrollExtent.clamp(1.0, _headerRevealRange);
    final progress = (metrics.pixels / range).clamp(0.0, 1.0);
    if (progress != _headerProgress.value) _headerProgress.value = progress;
    return false;
  }

  void _syncQueueItems() {
    if (!mounted) return;
    final next = DownloadQueueService.instance.items;
    if (identical(next, _queueItems)) return;
    setState(() => _queueItems = next);
  }

  @override
  Widget build(BuildContext context) {
    final detailsAsync = ref.watch(mangaDetailsProvider(widget.slugUrl));
    final chaptersAsync = ref.watch(mangaChaptersProvider(widget.slugUrl));
    final downloadList = ref.watch(downloadProvider);
    final isRu = Localizations.localeOf(context).languageCode == 'ru';
    final s = DetailsStrings(isRu);

    ref.listen<int>(downloadCompletionTickProvider, (_, __) {
      ref.invalidate(mangaDownloadedChaptersProvider);
      ref.invalidate(mangaHistoryProvider);
    });

    if (isDesktopPlatform) {
      ref.listen<int>(desktopRefreshProvider, (_, __) {
        ref.invalidate(mangaDetailsProvider(widget.slugUrl));
        ref.invalidate(mangaChaptersProvider(widget.slugUrl));
        ref.invalidate(mangaDownloadedChaptersProvider);
        ref.invalidate(mangaHistoryProvider);
      });
    }

    return Scaffold(
      body: detailsAsync.when(
        data: (manga) {
          if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
            final titleStr = manga.rusName.isNotEmpty ? manga.rusName : manga.name;
            windowManager.setTitle("Manga Loader - $titleStr");
          }
          final historyAsync = ref.watch(mangaHistoryProvider(manga.id));
          final libraryList = ref.watch(libraryProvider).value ?? [];
          final isInLibrary = libraryList.any((e) => e.mangaId == manga.id);

          final dynamicAccent = _getDynamicAccentColor(manga);

          if (isDesktopPlatform &&
              MediaQuery.sizeOf(context).width >= 980) {
            return Scaffold(
              body: _buildDesktopDetails(
                context,
                ref,
                manga,
                isRu,
                chaptersAsync,
                historyAsync,
                isInLibrary,
                dynamicAccent,
                downloadList,
              ),
            );
          }

          return SafeArea(
            top: false,
            bottom: false,
            child: NotificationListener<ScrollNotification>(
              onNotification: _handleHeaderScroll,
              child: NestedScrollView(
                headerSliverBuilder: (context, innerBoxIsScrolled) => [
                  // Collapsible Header (Cover, Badges, Titles, Stats, Action Buttons)
                  SliverToBoxAdapter(
                    child: _buildStickyHeader(context, ref, manga, isRu, chaptersAsync, historyAsync, isInLibrary, dynamicAccent),
                  ),
                  // Pinned compact title + tab bar. The status bar inset and the
                  // compact title only take up space once the big header scrolls
                  // away, so the inline tab bar sits right under the action row.
                  ValueListenableBuilder<double>(
                    valueListenable: _headerProgress,
                    builder: (context, headerProgress, _) => SliverPersistentHeader(
                      pinned: true,
                      delegate: _SliverTabBarDelegate(
                        TabBar(
                          controller: _tabController,
                          indicatorSize: TabBarIndicatorSize.tab,
                          indicator: BoxDecoration(
                            color: dynamicAccent.withValues(alpha: 0.25),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: dynamicAccent, width: 1.2),
                          ),
                          dividerColor: Colors.transparent,
                          labelColor: context.tokens.textStrong,
                          unselectedLabelColor: context.tokens.textSecondary,
                          labelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.normal, fontSize: 13),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          tabs: [
                            Tab(text: s.tabAbout),
                            Tab(text: s.tabChapters),
                            Tab(text: s.comments),
                          ],
                        ),
                        MediaQuery.paddingOf(context).top,
                        headerProgress,
                        _buildCompactHeader(manga, isRu),
                      ),
                    ),
                  ),
                ],
                // Scrollable Tabs Content
                body: TabBarView(
                  controller: _tabController,
                  children: [
                    // Tab 1: About / Details
                    _buildAboutTab(manga, isRu),

                    // Tab 2: Chapters List
                    _buildChaptersTab(context, ref, manga, chaptersAsync, historyAsync, downloadList, isRu),

                    // Tab 3: Reviews / Comments
                    _buildCommentsTab(manga.id, isRu),
                  ],
                ),
              ),
            ),
          );
        },
        loading: () => const Scaffold(body: Center(child: CircularProgressIndicator())),
        error: (e, _) {
          final cleanError = e.toString().replaceAll('Exception: ', '');
          final lower = cleanError.toLowerCase();
          final isBlocked = cleanError.contains('законодательства РФ') ||
              lower.contains('regulations');
          final isMissing = lower.contains('404') ||
              lower.contains('not found') ||
              cleanError.contains('Не найдено');
          final errorStrings = ErrorStrings(isRu);

          if (isMissing) AchievementEvents.instance.increment('dead_links');
          return Scaffold(
            appBar: AppBar(title: Text(s.errorTitle)),
            body: ErrorPlaceholder(
              icon: isBlocked
                  ? Icons.block_rounded
                  : (isMissing
                      ? Icons.travel_explore_rounded
                      : Icons.cloud_off_rounded),
              title: isBlocked
                  ? s.contentUnavailable
                  : (isMissing
                      ? errorStrings.unavailableTitle
                      : errorStrings.loadFailedTitle),
              message: isBlocked
                  ? cleanError
                  : (isMissing
                      ? errorStrings.unavailableBody
                      : errorStrings.loadFailedBody),
              log: cleanError,
              retryLabel: errorStrings.retry,
              copyLabel: errorStrings.copyLog,
              copiedLabel: errorStrings.logCopied,
              onRetry: isBlocked
                  ? null
                  : () => ref.invalidate(mangaDetailsProvider(widget.slugUrl)),
              extraActions: [
                if (isMissing)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: context.tokens.textPrimary,
                      minimumSize: const Size(0, 42),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      side: BorderSide(color: context.tokens.borderStrong),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () async {
                      final uri = Uri.parse(
                        'https://mangalib.org/ru/manga/${widget.slugUrl}',
                      );
                      if (await canLaunchUrl(uri)) {
                        await launchUrl(uri, mode: LaunchMode.externalApplication);
                      }
                    },
                    icon: const Icon(Icons.open_in_browser_rounded, size: 17),
                    label: Text(errorStrings.openOnMangaLib),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Color _getDynamicAccentColor(MangaDetails manga) {
    int hash = manga.slugUrl.hashCode;
    if (manga.genres.isNotEmpty) {
      hash ^= manga.genres.first.name.hashCode;
    }
    final hue = (hash.abs() % 360).toDouble();
    return HSLColor.fromAHSL(1.0, hue, 0.50, 0.56).toColor();
  }

  Future<void> _startOrContinueReading(
    MangaDetails manga,
    AsyncValue<List<Chapter>> chaptersAsync,
    AsyncValue<List<ChapterHistory>> historyAsync,
  ) async {
    await rust_storage.saveManga(manga: manga);
    final existing = await rust_storage.getMangaListType(mangaId: manga.id);
    if (existing == null || existing.isEmpty) {
      await rust_storage.addToList(mangaId: manga.id, listType: 'reading');
    }
    ref.read(libraryProvider.notifier).loadAll();
    if (!mounted) return;

    final history = historyAsync.value ?? const <ChapterHistory>[];
    final lastProgress = history.firstOrNull;
    final chapters = chaptersAsync.value ?? const <Chapter>[];

    if (lastProgress != null) {
      await context.push(
        '/read/${manga.slugUrl}/${lastProgress.volume}/${lastProgress.number}',
      );
    } else if (chapters.isNotEmpty) {
      final sorted = List<Chapter>.from(chapters);
      sorted.sort((a, b) {
        final volA = double.tryParse(a.volume) ?? 0.0;
        final volB = double.tryParse(b.volume) ?? 0.0;
        if (volA != volB) return volA.compareTo(volB);
        final numA = double.tryParse(a.number) ?? 0.0;
        final numB = double.tryParse(b.number) ?? 0.0;
        return numA.compareTo(numB);
      });
      final firstChapter = sorted.firstWhere(
        (chapter) => !chapter.isPaid,
        orElse: () => sorted.first,
      );
      await context.push(
        '/read/${manga.slugUrl}/${firstChapter.volume}/${firstChapter.number}?branchId=${firstChapter.branchId ?? ""}',
      );
    }

    if (!mounted) return;
    ref.read(libraryProvider.notifier).loadAll();
    ref.invalidate(mangaHistoryProvider(manga.id));
    ref.invalidate(continueReadingProvider);
    ref.read(streakProvider.notifier).loadStreak();
  }

  Future<void> _toggleLibraryMembership(
    MangaDetails manga,
    bool isInLibrary,
    bool isRu,
  ) async {
    final s = DetailsStrings(isRu);
    await rust_storage.saveManga(manga: manga);
    if (!mounted) return;
    if (!isInLibrary) {
      await ref.read(libraryProvider.notifier).addToList(manga.id, 'reading');
      ref.invalidate(libraryProvider);
      setState(() {});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.addedToLibrary)),
        );
      }
    } else {
      _showLibrarySheet(context, ref, manga, isRu);
    }
  }

  Widget _buildDesktopDetails(
    BuildContext context,
    WidgetRef ref,
    MangaDetails manga,
    bool isRu,
    AsyncValue<List<Chapter>> chaptersAsync,
    AsyncValue<List<ChapterHistory>> historyAsync,
    bool isInLibrary,
    Color dynamicAccent,
    List<DownloadProgress> downloadList,
  ) {
    final s = DetailsStrings(isRu);
    final title = manga.rusName.isNotEmpty ? manga.rusName : manga.name;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1760),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: DesktopLayout.detailsSidebarWidth,
              child: ClipRect(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Same blurred cover treatment as the mobile header, now
                    // anchoring the desktop metadata column.
                    _buildHeaderBackdrop(manga.coverUrl),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0.0, 0.5, 1.0],
                          colors: [
                            Colors.black.withValues(alpha: 0.13),
                            context.tokens.surfaceDeep.withValues(alpha: 0.67),
                            context.tokens.surfaceDeep.withValues(alpha: 0.95),
                          ],
                        ),
                      ),
                    ),
                    _buildDesktopInfoColumn(
                      context,
                      manga,
                      isRu,
                      chaptersAsync,
                      historyAsync,
                      isInLibrary,
                      dynamicAccent,
                    ),
                  ],
                ),
              ),
            ),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: context.tokens.border,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    height: 58,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    decoration: BoxDecoration(
                      color: context.tokens.surfaceBase,
                      border: Border(
                        bottom: BorderSide(color: context.tokens.border, width: 1),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: context.tokens.textPrimary,
                            ),
                          ),
                        ),
                        SegmentedButton<int>(
                          style: SegmentedButton.styleFrom(
                            selectedBackgroundColor: context.tokens.accent,
                            selectedForegroundColor: context.tokens.onAccent,
                            visualDensity: VisualDensity.compact,
                            textStyle: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          segments: [
                            ButtonSegment(
                              value: 0,
                              label: Text(s.tabChapters),
                              icon: const Icon(
                                Icons.format_list_numbered_rounded,
                                size: 15,
                              ),
                            ),
                            ButtonSegment(
                              value: 1,
                              label: Text(s.comments),
                              icon: const Icon(
                                Icons.forum_outlined,
                                size: 15,
                              ),
                            ),
                          ],
                          selected: {_desktopTab},
                          onSelectionChanged: (value) =>
                              setState(() => _desktopTab = value.first),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: _desktopTab == 0
                        ? _buildChaptersTab(
                            context,
                            ref,
                            manga,
                            chaptersAsync,
                            historyAsync,
                            downloadList,
                            isRu,
                          )
                        : _buildCommentsTab(manga.id, isRu),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopInfoColumn(
    BuildContext context,
    MangaDetails manga,
    bool isRu,
    AsyncValue<List<Chapter>> chaptersAsync,
    AsyncValue<List<ChapterHistory>> historyAsync,
    bool isInLibrary,
    Color dynamicAccent,
  ) {
    final s = DetailsStrings(isRu);
    final title = manga.rusName.isNotEmpty ? manga.rusName : manga.name;
    final history = historyAsync.value ?? const <ChapterHistory>[];
    final lastProgress = history.firstOrNull;

    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 28),
      children: [
        Row(
          children: [
            IconButton(
              tooltip: s.back,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.arrow_back_rounded, size: 20),
              onPressed: () {
                if (context.canPop()) {
                  context.pop();
                } else {
                  context.go('/');
                }
              },
            ),
            const Spacer(),
            IconButton(
              tooltip: s.share,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.share_rounded, size: 18),
              onPressed: () =>
                  MangaShareModal.show(context, manga, dynamicAccent),
            ),
            IconButton(
              tooltip: s.openOnMangalib,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.open_in_browser_rounded, size: 18),
              onPressed: () async {
                final uri = Uri.parse(
                  'https://mangalib.org/ru/manga/${manga.slugUrl}',
                );
                if (await canLaunchUrl(uri)) {
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 6),
        Center(
          child: GestureDetector(
            onTap: () => MangaCoverShowcase.show(
              context,
              title: title,
              coverUrl: manga.coverUrl,
              rating: manga.ratingAverage,
              isRu: isRu,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: dynamicAccent.withValues(alpha: 0.35),
                    width: 1,
                  ),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black45,
                      blurRadius: 18,
                      offset: Offset(0, 8),
                    ),
                  ],
                ),
                child: Hero(
                  tag: coverHeroTag(manga.slugUrl),
                  child: CachedNetworkImage(
                    imageUrl: manga.coverUrl,
                    httpHeaders: const {'Referer': 'https://mangalib.org/'},
                    width: 224,
                    height: 318,
                    fit: BoxFit.cover,
                    placeholder: (_, __) => Container(
                      width: 224,
                      height: 318,
                      color: context.tokens.surfaceRaised,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          title,
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w800,
            height: 1.2,
            letterSpacing: -0.3,
            color: context.tokens.textPrimary,
          ),
        ),
        if (manga.rusName.isNotEmpty &&
            manga.name.isNotEmpty &&
            manga.name != manga.rusName) ...[
          const SizedBox(height: 4),
          Text(
            manga.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: context.tokens.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 5,
          runSpacing: 5,
          children: [
            if (manga.mangaType.isNotEmpty)
              _desktopBadge(manga.mangaType, dynamicAccent, Colors.white),
            if (manga.status.isNotEmpty)
              _desktopBadge(
                manga.status,
                context.tokens.surfaceRaised,
                context.tokens.textPrimary,
              ),
            if (manga.ageRestriction.isNotEmpty)
              _desktopBadge(
                manga.ageRestriction,
                context.tokens.surfaceRaised,
                context.tokens.textSecondary,
              ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            if (manga.ratingAverage != '0') ...[
              const Icon(Icons.star_rounded, color: Colors.amber, size: 16),
              const SizedBox(width: 3),
              Text(
                manga.ratingAverage,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: context.tokens.textPrimary,
                ),
              ),
              if (manga.ratingVotes != '0')
                Text(
                  ' (${manga.ratingVotes})',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: context.tokens.textSecondary,
                  ),
                ),
              const SizedBox(width: 12),
            ],
            Icon(
              Icons.menu_book_rounded,
              size: 14,
              color: context.tokens.textSecondary,
            ),
            const SizedBox(width: 4),
            Text(
              s.chaptersCount('${manga.chaptersCount}'),
              style: TextStyle(
                fontSize: 11.5,
                color: context.tokens.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: dynamicAccent,
            foregroundColor: context.tokens.onAccent,
            minimumSize: const Size.fromHeight(42),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(9),
            ),
          ),
          onPressed: () =>
              _startOrContinueReading(manga, chaptersAsync, historyAsync),
          icon: const Icon(Icons.play_arrow_rounded, size: 18),
          label: Text(
            lastProgress != null
                ? s.continueReading(lastProgress.volume, lastProgress.number)
                : s.startReading,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
            ),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: context.tokens.textPrimary,
            minimumSize: const Size.fromHeight(40),
            side: BorderSide(
              color: isInLibrary ? context.tokens.accent : context.tokens.borderStrong,
            ),
            backgroundColor: isInLibrary
                ? context.tokens.accent.withValues(alpha: 0.14)
                : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(9),
            ),
          ),
          onPressed: () =>
              _toggleLibraryMembership(manga, isInLibrary, isRu),
          icon: Icon(
            isInLibrary
                ? Icons.bookmark_added_rounded
                : Icons.bookmark_add_outlined,
            size: 16,
          ),
          label: Text(
            isInLibrary ? s.inList : s.bookmark,
            style: const TextStyle(fontSize: 12),
          ),
        ),
        const SizedBox(height: 18),
        const Divider(height: 1),
        const SizedBox(height: 14),
        Text(
          s.information,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: context.tokens.textPrimary,
          ),
        ),
        const SizedBox(height: 10),
        if (manga.mangaType.isNotEmpty)
          _desktopMetaRow(s.typeLabel, manga.mangaType),
        if (manga.status.isNotEmpty)
          _desktopMetaRow(s.statusLabel, manga.status),
        if (manga.releaseDate != null && manga.releaseDate!.isNotEmpty)
          _desktopMetaRow(s.releaseDateLabel, manga.releaseDate!),
        if (manga.authors.isNotEmpty)
          _desktopMetaRow(
            s.authorsLabel,
            manga.authors.map((author) => author.name).join(', '),
          ),
        if (manga.artists.isNotEmpty)
          _desktopMetaRow(
            s.artistsLabel,
            manga.artists.map((artist) => artist.name).join(', '),
          ),
        if (manga.publisherName != null && manga.publisherName!.isNotEmpty)
          _desktopMetaRow(s.publisherLabel, manga.publisherName!),
        if (manga.viewsFormatted.isNotEmpty)
          _desktopMetaRow(s.viewsLabel, manga.viewsFormatted),
        const SizedBox(height: 16),
        Card(
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: context.tokens.border),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.synopsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: context.tokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  manga.summary.isNotEmpty ? manga.summary : s.noSynopsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: context.tokens.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (manga.genres.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            s.genres,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: context.tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: manga.genres
                .map(
                  (genre) => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: context.tokens.border,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      genre.name,
                      style: TextStyle(
                        fontSize: 11,
                        color: context.tokens.textPrimary,
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
        ],
        if (manga.tags.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            s.tags,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: context.tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: manga.tags
                .map(
                  (tag) => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: context.tokens.surfaceRaised,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: context.tokens.borderStrong),
                    ),
                    child: Text(
                      tag.name,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: context.tokens.textSecondary,
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
        ],
        const SizedBox(height: 14),
        _buildReadingOrderSection(manga, isRu),
        _buildRelationsSection(manga.slugUrl, isRu),
        _buildAnimeSection(manga, isRu),
        _buildSimilarSection(manga.slugUrl, isRu),
      ],
    );
  }

  Widget _desktopBadge(String label, Color background, Color foreground) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: foreground,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _desktopMetaRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: context.tokens.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: context.tokens.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStickyHeader(
    BuildContext context,
    WidgetRef ref,
    MangaDetails manga,
    bool isRu,
    AsyncValue<List<Chapter>> chaptersAsync,
    AsyncValue<List<ChapterHistory>> historyAsync,
    bool isInLibrary,
    Color dynamicAccent,
  ) {
    final s = DetailsStrings(isRu);
    final topInset = MediaQuery.paddingOf(context).top;
    final pageBackground = Theme.of(context).scaffoldBackgroundColor;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            dynamicAccent.withValues(alpha: 0.20),
            pageBackground,
          ],
        ),
        border: Border(bottom: BorderSide(color: context.tokens.border, width: 1)),
      ),
      child: ClipRect(
        child: Stack(
        children: [
          Positioned.fill(child: _buildHeaderBackdrop(manga.coverUrl)),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Top Nav Bar
              Padding(
                padding: EdgeInsets.fromLTRB(6, 4 + topInset, 6, 2),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded, color: Colors.white, size: 22),
                      tooltip: s.back,
                      onPressed: () => context.pop(),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: Icon(Icons.share_rounded, color: context.tokens.textPrimary, size: 20),
                      tooltip: s.share,
                      onPressed: () => MangaShareModal.show(context, manga, dynamicAccent),
                    ),
                    IconButton(
                      icon: Icon(Icons.open_in_browser_rounded, color: context.tokens.textPrimary, size: 20),
                      tooltip: s.openOnMangalib,
                      onPressed: () async {
                        final uri = Uri.parse('https://mangalib.org/ru/manga/${manga.slugUrl}');
                        if (await canLaunchUrl(uri)) {
                          await launchUrl(uri, mode: LaunchMode.externalApplication);
                        }
                      },
                    ),
                  ],
                ),
              ),

              // Manga Identity Row (Cover + Badges + Titles + Stats)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Cover Thumbnail
                    GestureDetector(
                      onTap: () => MangaCoverShowcase.show(
                        context,
                        title: manga.rusName.isNotEmpty ? manga.rusName : manga.name,
                        coverUrl: manga.coverUrl,
                        rating: manga.ratingAverage,
                        isRu: isRu,
                      ),
                      child: CoverTilt(
                      borderRadius: 8,
                      foil: (double.tryParse(manga.ratingAverage) ?? 0) >= 9,
                      child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border.all(color: context.tokens.accent.withValues(alpha: 0.4), width: 1),
                          borderRadius: BorderRadius.circular(8),
                          boxShadow: const [
                            BoxShadow(color: Colors.black45, blurRadius: 6, offset: Offset(0, 2)),
                          ],
                        ),
                        child: Hero(
                          tag: coverHeroTag(manga.slugUrl),
                          child: CachedNetworkImage(
                            imageUrl: manga.coverUrl,
                            httpHeaders: const {'Referer': 'https://mangalib.org/'},
                            width: 76,
                            height: 108,
                            fit: BoxFit.cover,
                            placeholder: (_, __) => Container(width: 76, height: 108, color: context.tokens.border),
                          ),
                        ),
                      ),
                      ),
                    ),
                    ),
                    const SizedBox(width: 12),

                    // Info Column
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Badges (Type, Status, Age Restriction)
                          Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [
                              if (manga.mangaType.isNotEmpty)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: dynamicAccent,
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Text(
                                    manga.mangaType,
                                    style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.bold),
                                  ),
                                ),
                              if (manga.status.isNotEmpty)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: context.tokens.border,
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Text(
                                    manga.status,
                                    style: TextStyle(color: context.tokens.textPrimary, fontSize: 10.5),
                                  ),
                                ),
                              if (manga.ageRestriction.isNotEmpty)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: context.tokens.border,
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Text(
                                    manga.ageRestriction,
                                    style: TextStyle(color: context.tokens.textSecondary, fontSize: 10.5),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 5),

                          // Main Russian Title
                          Text(
                            manga.rusName.isNotEmpty ? manga.rusName : manga.name,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              height: 1.2,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),

                          // Original Title
                          if (manga.rusName.isNotEmpty && manga.name.isNotEmpty && manga.name != manga.rusName) ...[
                            const SizedBox(height: 2),
                            Text(
                              manga.name,
                              style: TextStyle(color: context.tokens.textSecondary, fontSize: 11),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],

                          const SizedBox(height: 5),
                          // Rating & Stats Row
                          Row(
                            children: [
                              if (manga.ratingAverage != "0") ...[
                                const Icon(Icons.star_rounded, color: Colors.amber, size: 15),
                                const SizedBox(width: 3),
                                Text(
                                  manga.ratingAverage,
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                                ),
                                if (manga.ratingVotes != "0")
                                  Text(
                                    ' (${manga.ratingVotes})',
                                    style: TextStyle(color: context.tokens.textSecondary, fontSize: 10.5),
                                  ),
                                const SizedBox(width: 10),
                              ],
                              Icon(Icons.menu_book_rounded, color: context.tokens.textSecondary, size: 13),
                              const SizedBox(width: 3),
                              Text(
                                s.chaptersCount('${manga.chaptersCount}'),
                                style: TextStyle(color: context.tokens.textSecondary, fontSize: 11),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Action Buttons Row
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: dynamicAccent,
                          foregroundColor: context.tokens.onAccent,
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                        ),
                        onPressed: () =>
                            _startOrContinueReading(manga, chaptersAsync, historyAsync),
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: Builder(
                          builder: (context) {
                            final history = historyAsync.value ?? [];
                            final lastProg = history.firstOrNull;
                            if (lastProg != null) {
                              return Text(
                                s.continueReading(lastProg.volume, lastProg.number),
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              );
                            }
                            return Text(
                              s.startReading,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                            );
                          },
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: isInLibrary ? context.tokens.textPrimary : context.tokens.textSecondary,
                          side: BorderSide(
                            color: isInLibrary ? context.tokens.accent : context.tokens.borderStrong,
                            width: 1.5,
                          ),
                          backgroundColor: isInLibrary ? context.tokens.accent.withValues(alpha: 0.15) : Colors.transparent,
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                        ),
                        onPressed: () =>
                            _toggleLibraryMembership(manga, isInLibrary, isRu),
                        icon: Icon(
                          isInLibrary ? Icons.bookmark_added_rounded : Icons.bookmark_add_outlined,
                          size: 16,
                          color: isInLibrary ? context.tokens.textPrimary : context.tokens.textSecondary,
                        ),
                        label: Text(
                          isInLibrary ? s.inList : s.bookmark,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      ),
    );
  }

  /// Compact app bar shown above the pinned tabs once the preview header scrolls
/// away, so the title and the tabs both stay reachable while reading comments.
  Widget _buildCompactHeader(MangaDetails manga, bool isRu) {
    final s = DetailsStrings(isRu);
    final title = manga.rusName.isNotEmpty ? manga.rusName : manga.name;
    return Padding(
      padding: const EdgeInsets.only(left: 2, right: 12),
      child: Row(
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.arrow_back_rounded, color: context.tokens.textStrong, size: 20),
            tooltip: s.back,
            onPressed: () => context.pop(),
          ),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
            ),
          ),
          if (manga.ratingAverage != '0') ...[
            Icon(Icons.star_rounded, size: 14, color: context.tokens.caution),
            const SizedBox(width: 3),
            Text(
              manga.ratingAverage,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: context.tokens.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHeaderBackdrop(String coverUrl) {
    return ValueListenableBuilder<double>(
      valueListenable: _headerProgress,
      builder: (context, progress, child) {
        // A zero sigma drops the filter and remounts the wrapped image, restarting
        // its fade; a sub-pixel blur keeps one stable subtree across the whole range.
        final sigma = ui.lerpDouble(24, 0.01, progress)!;
        final imageOpacity = ui.lerpDouble(0.55, 0.95, progress)!;
        // Keep the cover readable at the top and concentrate the darkening at the
        // bottom, so it fades into the action row and the tabs instead of
        // blackening the whole header.
        final topShade = ui.lerpDouble(0.08, 0.45, progress)!;
        final midShade = ui.lerpDouble(0.30, 0.62, progress)!;
        final bottomShade = ui.lerpDouble(0.70, 0.88, progress)!;
        return Stack(
          fit: StackFit.expand,
          children: [
            Opacity(
              opacity: imageOpacity,
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: sigma,
                  sigmaY: sigma,
                  tileMode: ui.TileMode.clamp,
                ),
                child: child,
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.62, 1.0],
                  colors: [
                    Colors.black.withValues(alpha: topShade),
                    Colors.black.withValues(alpha: midShade),
                    Colors.black.withValues(alpha: bottomShade),
                  ],
                ),
              ),
            ),
          ],
        );
      },
      child: CachedNetworkImage(
        imageUrl: coverUrl,
        httpHeaders: const {'Referer': 'https://mangalib.org/'},
        fit: BoxFit.cover,
        alignment: Alignment.topCenter,
        placeholder: (_, __) => const SizedBox.shrink(),
        errorWidget: (_, __, ___) => const SizedBox.shrink(),
      ),
    );
  }

  Future<void> _openChapter({
    required MangaDetails manga,
    required Chapter chapter,
    required DownloadedChapterInfo? localChapter,
  }) async {
    await rust_storage.saveManga(manga: manga);
    final existing = await rust_storage.getMangaListType(mangaId: manga.id);
    if (existing == null || existing.isEmpty) {
      await rust_storage.addToList(mangaId: manga.id, listType: 'reading');
    }
    await ref.read(libraryProvider.notifier).loadAll();
    if (!mounted) return;
    if (localChapter != null) {
      await context.push(
        '/read-local?path=${Uri.encodeComponent(localChapter.downloadPath)}',
      );
    } else {
      await context.push(
        '/read/${manga.slugUrl}/${chapter.volume}/${chapter.number}?branchId=${chapter.branchId ?? ""}',
      );
    }
    if (mounted) {
      ref.read(libraryProvider.notifier).loadAll();
      ref.invalidate(mangaHistoryProvider(manga.id));
      ref.invalidate(mangaDownloadedChaptersProvider(manga.id));
      ref.invalidate(continueReadingProvider);
      ref.read(streakProvider.notifier).loadStreak();
    }
  }

  Future<void> _deleteDownloadedChapter(
    MangaDetails manga,
    DownloadedChapterInfo chapter,
    bool isRu,
  ) async {
    final s = DetailsStrings(isRu);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tokens.surfaceRaised,
        title: Text(s.deleteChapterTitle),
        content: Text(s.deleteChapterMessage(chapter.volume, chapter.number)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.tokens.error,
              foregroundColor: context.tokens.onAccent,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.deleteChapter),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await rust_storage.deleteDownloadedChapter(
        mangaId: manga.id,
        volume: chapter.volume,
        number: chapter.number,
      );
      ref.invalidate(mangaDownloadedChaptersProvider(manga.id));
      ref.invalidate(downloadedMangaIdsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.chapterDeleted)),
        );
      }
    } catch (error) {
      debugPrint('Unable to delete downloaded chapter: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.deleteChapterFailed)),
        );
      }
    }
  }

  Future<void> _shareDownloadedChapter(
    MangaDetails manga,
    DownloadedChapterInfo chapter,
    bool isRu,
  ) async {
    final s = DetailsStrings(isRu);
    final path = chapter.downloadPath;
    try {
      if (path.isEmpty || !await File(path).exists()) {
        ref.invalidate(mangaDownloadedChaptersProvider(manga.id));
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(s.chapterFileMissing)),
          );
        }
        return;
      }
      final title = manga.rusName.isNotEmpty ? manga.rusName : manga.name;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(path)],
          text: '$title — ${s.volumeChapter(chapter.volume, chapter.number)}',
        ),
      );
    } catch (error) {
      debugPrint('Unable to share downloaded chapter: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.shareChapterFailed)),
        );
      }
    }
  }

  Widget _buildRoundChapterAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    Color? foreground,
    Color? background,
  }) {
    return IconButton.filledTonal(
      icon: Icon(icon, size: 19),
      tooltip: tooltip,
      style: IconButton.styleFrom(
        shape: const CircleBorder(),
        fixedSize: const Size.square(38),
        minimumSize: const Size.square(38),
        padding: EdgeInsets.zero,
        backgroundColor:
            background ?? context.tokens.accent.withValues(alpha: 0.2),
        foregroundColor: foreground ?? context.tokens.textPrimary,
      ),
      onPressed: onPressed,
    );
  }

  Widget _buildChaptersTab(
    BuildContext context,
    WidgetRef ref,
    MangaDetails manga,
    AsyncValue<List<Chapter>> chaptersAsync,
    AsyncValue<List<ChapterHistory>> historyAsync,
    List<DownloadProgress> downloadList,
    bool isRu,
  ) {
    final downloadedAsync = ref.watch(mangaDownloadedChaptersProvider(manga.id));
    final downloadedChapters = downloadedAsync.value ?? [];
    final history = historyAsync.value ?? [];
    final s = DetailsStrings(isRu);

    return chaptersAsync.when(
      data: (rawChapters) {
        final List<Chapter> chapters = rawChapters.isNotEmpty
            ? List<Chapter>.from(rawChapters)
            : downloadedChapters.map((dc) => Chapter(
                id: dc.id,
                volume: dc.volume,
                number: dc.number,
                name: null,
                branchId: dc.branchId,
                branchesCount: 1,
                isPaid: false,
              )).toList();

        if (chapters.isEmpty) {
          final isLicensed = (manga.publisherName != null && manga.publisherName!.isNotEmpty) || manga.chaptersCount > 0;
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    isLicensed ? Icons.verified_user_outlined : Icons.menu_book_rounded,
                    size: 48,
                    color: isLicensed ? Colors.amber.shade700 : context.tokens.accent,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    isLicensed
                      ? s.licensed
                      : s.emptyChapters,
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: context.tokens.textStrong),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isLicensed
                      ? s.licensedDescription(
                          manga.publisherName != null && manga.publisherName!.isNotEmpty ? ' (${manga.publisherName})' : '',
                        )
                      : s.noChaptersUploaded,
                    style: TextStyle(color: context.tokens.textSecondary, fontSize: 13, height: 1.4),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: context.tokens.textPrimary,
                          side: BorderSide(color: context.tokens.borderStrong),
                        ),
                        onPressed: () async {
                          final uri = Uri.parse('https://mangalib.org/ru/${manga.slugUrl}');
                          if (await canLaunchUrl(uri)) {
                            await launchUrl(uri, mode: LaunchMode.externalApplication);
                          }
                        },
                        icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                        label: Text(s.openOnMangalib),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: context.tokens.accent),
                        onPressed: () {
                          ref.invalidate(mangaChaptersProvider(widget.slugUrl));
                        },
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: Text(s.refresh),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        }

        var list = chapters.where((c) {
          if (_chapterSearchQuery.isNotEmpty) {
            final query = _chapterSearchQuery.toLowerCase();
            final matchNum = c.number.toLowerCase().contains(query);
            final matchVol = c.volume.toLowerCase().contains(query);
            final matchName = (c.name ?? '').toLowerCase().contains(query);
            if (!matchNum && !matchVol && !matchName) return false;
          }

          if (_chapterFilter == 'downloaded') {
            return downloadedChapters.any((dc) => dc.volume == c.volume && dc.number == c.number);
          } else if (_chapterFilter == 'unread') {
            return !history.any((h) => h.volume == c.volume && h.number == c.number && h.isCompleted);
          } else if (_chapterFilter == 'not_downloaded') {
            return !downloadedChapters.any((dc) => dc.volume == c.volume && dc.number == c.number);
          }

          return true;
        }).toList();

        // Sort chapters numerically
        list.sort((a, b) {
          final volA = double.tryParse(a.volume) ?? 0.0;
          final volB = double.tryParse(b.volume) ?? 0.0;
          final numA = double.tryParse(a.number) ?? 0.0;
          final numB = double.tryParse(b.number) ?? 0.0;
          final compVol = volA.compareTo(volB);
          if (compVol != 0) return compVol;
          return numA.compareTo(numB);
        });

        if (!_isAscending) {
          list = list.reversed.toList();
        }

        final headerChildren = <Widget>[
          // Chapter controls bar
          Row(
              children: [
                Expanded(
                  child: TextField(
                    decoration: InputDecoration(
                      hintText: s.chapterSearchHint,
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      filled: true,
                      fillColor: context.tokens.surfaceRaised,
                    ),
                    onChanged: (val) => setState(() => _chapterSearchQuery = val),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: _isBatchMode ? s.exitBatch : s.batchSelect,
                  icon: Icon(_isBatchMode ? Icons.checklist_rtl_rounded : Icons.checklist_rounded, size: 20, color: _isBatchMode ? context.tokens.accent : null),
                  onPressed: () => setState(() {
                    _isBatchMode = !_isBatchMode;
                    if (!_isBatchMode) _selectedChapters.clear();
                  }),
                ),
                IconButton(
                  tooltip: _isAscending ? s.oldestFirst : s.newestFirst,
                  icon: Icon(_isAscending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 20),
                  onPressed: () => setState(() => _isAscending = !_isAscending),
                ),
              ],
            ),

            const SizedBox(height: 6),

            // Quick Filter Chips (Все, Скачанные, Непрочитанные)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  ChoiceChip(
                    label: Text(s.allFilter('${chapters.length}')),
                    selected: _chapterFilter == 'all',
                    selectedColor: context.tokens.accent,
                    backgroundColor: context.tokens.surfaceRaised,
                    labelStyle: TextStyle(
                      fontSize: 12,
                      color: _chapterFilter == 'all' ? context.tokens.onAccent : context.tokens.textPrimary,
                      fontWeight: _chapterFilter == 'all' ? FontWeight.bold : FontWeight.normal,
                    ),
                    side: BorderSide(
                      color: _chapterFilter == 'all' ? context.tokens.accent : context.tokens.borderStrong,
                    ),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    visualDensity: VisualDensity.compact,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _chapterFilter = 'all'),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: Text(s.downloadedFilter('${downloadedChapters.length}')),
                    selected: _chapterFilter == 'downloaded',
                    selectedColor: context.tokens.accent,
                    backgroundColor: context.tokens.surfaceRaised,
                    labelStyle: TextStyle(
                      fontSize: 12,
                      color: _chapterFilter == 'downloaded' ? context.tokens.onAccent : context.tokens.textPrimary,
                      fontWeight: _chapterFilter == 'downloaded' ? FontWeight.bold : FontWeight.normal,
                    ),
                    side: BorderSide(
                      color: _chapterFilter == 'downloaded' ? context.tokens.accent : context.tokens.borderStrong,
                    ),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    visualDensity: VisualDensity.compact,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _chapterFilter = 'downloaded'),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: Text(s.unread),
                    selected: _chapterFilter == 'unread',
                    selectedColor: context.tokens.accent,
                    backgroundColor: context.tokens.surfaceRaised,
                    labelStyle: TextStyle(
                      fontSize: 12,
                      color: _chapterFilter == 'unread' ? context.tokens.onAccent : context.tokens.textPrimary,
                      fontWeight: _chapterFilter == 'unread' ? FontWeight.bold : FontWeight.normal,
                    ),
                    side: BorderSide(
                      color: _chapterFilter == 'unread' ? context.tokens.accent : context.tokens.borderStrong,
                    ),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    visualDensity: VisualDensity.compact,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _chapterFilter = 'unread'),
                  ),
                ],
              ),
            ),

            if (_isBatchMode) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: context.tokens.surfaceRaised,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: context.tokens.accent),
                ),
                child: Row(
                  children: [
                    TextButton.icon(
                      onPressed: () {
                        setState(() {
                          if (_selectedChapters.length == list.where((c) => !c.isPaid).length) {
                            _selectedChapters.clear();
                          } else {
                            _selectedChapters.clear();
                            for (final c in list) {
                              if (!c.isPaid) _selectedChapters.add('${c.volume}_${c.number}');
                            }
                          }
                        });
                      },
                      icon: Icon(
                        _selectedChapters.length == list.where((c) => !c.isPaid).length && list.isNotEmpty
                            ? Icons.deselect_rounded
                            : Icons.select_all_rounded,
                        size: 16,
                        color: context.tokens.textPrimary,
                      ),
                      label: Text(
                        _selectedChapters.length == list.where((c) => !c.isPaid).length && list.isNotEmpty
                            ? s.deselect
                            : s.allFilter('${list.where((c) => !c.isPaid).length}'),
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                    ),
                    const Spacer(),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: context.tokens.accent,
                        foregroundColor: context.tokens.onAccent,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      ),
                      onPressed: _selectedChapters.isEmpty ? null : () async {
                        final toDownload = list.where((c) => _selectedChapters.contains('${c.volume}_${c.number}')).toList();
                        
                        // Sort batch downloads chronologically ascending
                        toDownload.sort((a, b) {
                          final volA = double.tryParse(a.volume) ?? 0.0;
                          final volB = double.tryParse(b.volume) ?? 0.0;
                          final numA = double.tryParse(a.number) ?? 0.0;
                          final numB = double.tryParse(b.number) ?? 0.0;
                          final compVol = volA.compareTo(volB);
                          if (compVol != 0) return compVol;
                          return numA.compareTo(numB);
                        });

                        await DownloadQueueService.instance.enqueue(
                          ref: ref,
                          slugUrl: manga.slugUrl,
                          mangaId: manga.id,
                          chapters: [
                            for (final ch in toDownload)
                              ChapterDownloadRequest(
                                volume: ch.volume,
                                number: ch.number,
                                branchId: ch.branchId,
                              ),
                          ],
                        );
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                s.queuedForDownload('${toDownload.length}'),
                              ),
                            ),
                          );
                          setState(() {
                            _selectedChapters.clear();
                            _isBatchMode = false;
                          });
                        }
                      },
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: Text(
                        s.downloadCount('${_selectedChapters.length}'),
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
          ];

          // Chapter tiles are built lazily: long-running titles easily exceed a
          // thousand chapters, and mounting them all froze the tab.
          return GlassScrollbar(
            child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            itemCount: headerChildren.length + list.length,
            itemBuilder: (context, index) {
              if (index < headerChildren.length) return headerChildren[index];
              final ch = list[index - headerChildren.length];
              final isRead = history.any((h) => h.volume == ch.volume && h.number == ch.number && h.isCompleted);
              final localChapter = downloadedChapters.where((dc) => dc.volume == ch.volume && dc.number == ch.number).firstOrNull;
              final isDownloadedLocally = localChapter != null;

              final progressItem = downloadList.where(
                (p) => p.mangaSlug == manga.slugUrl && p.chapterVolume == ch.volume && p.chapterNumber == ch.number,
              ).firstOrNull;

              final queueItem = _queueItems.where(
                (item) => item.mangaId == manga.id && item.volume == ch.volume && item.number == ch.number,
              ).firstOrNull;
              final isQueueFailed = queueItem?.status == DownloadQueueStatus.failed;
              final isActiveDownload = queueItem != null &&
                  (queueItem.status == DownloadQueueStatus.downloading ||
                      queueItem.status == DownloadQueueStatus.queued ||
                      queueItem.status == DownloadQueueStatus.waitingForWifi);
              final hasActiveProgress = progressItem != null &&
                  (progressItem.state == DownloadState.queued ||
                      progressItem.state == DownloadState.downloading ||
                      progressItem.state == DownloadState.waitingForNetwork ||
                      progressItem.state == DownloadState.paused);

                final double downloadProgress;
                if (progressItem != null) {
                  if (progressItem.state == DownloadState.completed) {
                    downloadProgress = 1.0;
                  } else if (progressItem.state == DownloadState.queued) {
                    downloadProgress = -2.0;
                  } else {
                    downloadProgress = (progressItem.currentPage / (progressItem.totalPages > 0 ? progressItem.totalPages : 1)).clamp(0.0, 1.0);
                  }
                } else if (isDownloadedLocally) {
                  downloadProgress = 1.0;
                } else if (queueItem != null) {
                  switch (queueItem.status) {
                    case DownloadQueueStatus.completed:
                      downloadProgress = 1.0;
                    case DownloadQueueStatus.queued:
                    case DownloadQueueStatus.waitingForWifi:
                      downloadProgress = -2.0;
                    case DownloadQueueStatus.downloading:
                      downloadProgress = 0.0;
                    case DownloadQueueStatus.failed:
                      downloadProgress = -1.0;
                  }
                } else {
                  downloadProgress = -1.0;
                }

                final key = '${ch.volume}_${ch.number}';
                final isSelected = _selectedChapters.contains(key);

                return Card(
                margin: const EdgeInsets.only(bottom: 6),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(
                    color: isSelected
                      ? context.tokens.accent
                      : (isRead ? context.tokens.accent.withValues(alpha: 0.3) : context.tokens.border),
                    width: isSelected ? 1.5 : 1.0,
                  ),
                ),
                child: ListTile(
                  dense: true,
                  leading: _isBatchMode && !ch.isPaid
                    ? Checkbox(
                        value: isSelected,
                        activeColor: context.tokens.accent,
                        onChanged: (val) {
                          setState(() {
                            if (val == true) {
                              _selectedChapters.add(key);
                            } else {
                              _selectedChapters.remove(key);
                            }
                          });
                        },
                      )
                    : Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: isRead
                            ? context.tokens.accent.withValues(alpha: 0.2)
                            : context.tokens.border,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          isDownloadedLocally
                            ? Icons.offline_pin_rounded
                            : (isRead ? Icons.done_all_rounded : Icons.menu_book_rounded),
                          size: 16,
                          color: isDownloadedLocally
                            ? context.tokens.accent
                            : (isRead ? context.tokens.textPrimary : context.tokens.textSecondary),
                        ),
                      ),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          s.volumeChapter(ch.volume, ch.number),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: isRead ? context.tokens.textSecondary : context.tokens.textStrong,
                          ),
                        ),
                      ),
                      if (localChapter != null && localChapter.pageCount > 0) ...[
                        const SizedBox(width: 6),
                        Text(
                          s.pages('${localChapter.pageCount}'),
                          style: TextStyle(fontSize: 11, color: context.tokens.textSecondary),
                        ),
                      ] else if (history.any((h) => h.volume == ch.volume && h.number == ch.number && h.totalPages > 0)) ...[
                        const SizedBox(width: 6),
                        Text(
                          s.pages(
                            '${history.firstWhere((h) => h.volume == ch.volume && h.number == ch.number).totalPages}',
                          ),
                          style: TextStyle(fontSize: 11, color: context.tokens.textSecondary),
                        ),
                      ],
                      if (ch.isPaid) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.amber.shade900.withValues(alpha: 0.3),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.amber.shade700.withValues(alpha: 0.5)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.lock_rounded, size: 11, color: context.tokens.caution),
                              const SizedBox(width: 4),
                              Text(
                                s.locked,
                                style: TextStyle(fontSize: 10, color: context.tokens.caution, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                  subtitle: ch.name != null && ch.name!.isNotEmpty
                    ? Text(ch.name!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: context.tokens.textSecondary))
                    : null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isDownloadedLocally && !ch.isPaid) ...[
                        _buildRoundChapterAction(
                          icon: Icons.delete_outline_rounded,
                          tooltip: s.deleteChapter,
                          foreground: context.tokens.error,
                          onPressed: () =>
                              _deleteDownloadedChapter(manga, localChapter, isRu),
                        ),
                        const SizedBox(width: 4),
                        _buildRoundChapterAction(
                          icon: Icons.share_rounded,
                          tooltip: s.shareChapter,
                          onPressed: () =>
                              _shareDownloadedChapter(manga, localChapter, isRu),
                        ),
                        const SizedBox(width: 4),
                        _buildRoundChapterAction(
                          icon: Icons.play_arrow_rounded,
                          tooltip: s.readOffline,
                          foreground: context.tokens.onAccent,
                          background: context.tokens.accent,
                          onPressed: () => _openChapter(
                            manga: manga,
                            chapter: ch,
                            localChapter: localChapter,
                          ),
                        ),
                      ] else ...[
                        _buildRoundChapterAction(
                          icon: ch.isPaid
                              ? Icons.lock_outline_rounded
                              : Icons.play_arrow_rounded,
                          tooltip: ch.isPaid ? s.paidAccess : s.readOnline,
                          foreground: ch.isPaid
                              ? context.tokens.caution
                              : context.tokens.textPrimary,
                          background: ch.isPaid
                              ? Colors.amber.shade900.withValues(alpha: 0.2)
                              : context.tokens.accent.withValues(alpha: 0.2),
                          onPressed: () => _openChapter(
                            manga: manga,
                            chapter: ch,
                            localChapter: localChapter,
                          ),
                        ),
                        if (!ch.isPaid) ...[
                          const SizedBox(width: 4),
                          DownloadButton(
                            progress: downloadProgress,
                            failed: isQueueFailed,
                            onPressed: () async {
                              if (isActiveDownload || hasActiveProgress) {
                                await DownloadQueueService.instance.cancelChapter(
                                  slugUrl: manga.slugUrl,
                                  mangaId: manga.id,
                                  volume: ch.volume,
                                  number: ch.number,
                                );
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(s.downloadCancelled)),
                                  );
                                }
                                return;
                              }
                              if (isQueueFailed && queueItem != null) {
                                await DownloadQueueService.instance.retry(queueItem);
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(s.retryChapter(ch.volume, ch.number))),
                                  );
                                }
                                return;
                              }
                              if (localChapter != null ||
                                  queueItem?.status == DownloadQueueStatus.completed) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(s.alreadyDownloaded)),
                                  );
                                }
                                return;
                              }
                              await DownloadQueueService.instance.enqueue(
                                ref: ref,
                                slugUrl: manga.slugUrl,
                                mangaId: manga.id,
                                chapters: [
                                  ChapterDownloadRequest(
                                    volume: ch.volume,
                                    number: ch.number,
                                    branchId: ch.branchId,
                                  ),
                                ],
                              );
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(s.queuedChapter(ch.volume, ch.number))),
                                );
                              }
                            },
                          ),
                        ],
                      ],
                    ],
                  ),
                  onTap: () => _openChapter(
                    manga: manga,
                    chapter: ch,
                    localChapter: localChapter,
                  ),
                ),
              );
            },
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.cloud_off_rounded, size: 48, color: context.tokens.caution),
              const SizedBox(height: 12),
              Text(
                s.chaptersLoadFailed('$e'),
                style: TextStyle(color: context.tokens.textSecondary, fontSize: 13),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: context.tokens.accent),
                onPressed: () => ref.refresh(mangaChaptersProvider(widget.slugUrl)),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(s.retryAttempt),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAboutTab(MangaDetails manga, bool isRu) {
    final s = DetailsStrings(isRu);
    return GlassScrollbar(
        child: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // The whole franchise, ordered, for readers who opened a middle entry.
        _buildReadingOrderSection(manga, isRu),

        // Other formats of the same story (manga / light novel / etc.)
        _buildAlternateEditionsSection(manga, isRu),

        // Authors & Artists Cards
        if (manga.authors.isNotEmpty || manga.artists.isNotEmpty) ...[
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (manga.authors.isNotEmpty) ...[
                    Row(
                      children: [
                        Icon(Icons.edit_note_rounded, size: 18, color: context.tokens.textPrimary),
                        const SizedBox(width: 8),
                        Text(s.authors, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            manga.authors.map((a) => a.name).join(', '),
                            style: TextStyle(color: context.tokens.textPrimary, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (manga.authors.isNotEmpty && manga.artists.isNotEmpty) const Divider(height: 16),
                  if (manga.artists.isNotEmpty) ...[
                    Row(
                      children: [
                        Icon(Icons.brush_rounded, size: 18, color: context.tokens.textPrimary),
                        const SizedBox(width: 8),
                        Text(s.artists, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            manga.artists.map((a) => a.name).join(', '),
                            style: TextStyle(color: context.tokens.textPrimary, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],

        // Synopsis Card
        Card(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.synopsis,
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: context.tokens.textStrong),
                ),
                const SizedBox(height: 8),
                Text(
                  manga.summary.isNotEmpty ? manga.summary : s.noSynopsis,
                  style: TextStyle(color: context.tokens.textPrimary, fontSize: 13, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Genres & Tags
        if (manga.genres.isNotEmpty) ...[
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.genres, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: manga.genres.map((g) => Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: context.tokens.border,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(g.name, style: TextStyle(fontSize: 12, color: context.tokens.textPrimary)),
                    )).toList(),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],

        if (manga.tags.isNotEmpty) ...[
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.tags, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: manga.tags.map((t) => Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: context.tokens.surfaceRaised,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: context.tokens.borderStrong),
                      ),
                      child: Text(t.name, style: TextStyle(fontSize: 11, color: context.tokens.textSecondary)),
                    )).toList(),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],

        // Relations section (e.g. source novel, adaptation, sequel)
        _buildRelationsSection(manga.slugUrl, isRu),

        // Anime adaptation lives below the relations, as a plain section.
        _buildAnimeSection(manga, isRu),

        // Similar manga section
        _buildSimilarSection(manga.slugUrl, isRu),
      ],
      ),
    );
  }

  /// Relations that may be rendered. RuStore builds must not show a blocked
  /// title even when MangaLib links to it from an allowed one.
  List<MangaRelationItem> _relations(String slugUrl) {
    final raw = ref.watch(mangaRelationsProvider(slugUrl)).valueOrNull;
    final validated =
        ref.watch(availableMangaRelationsProvider(slugUrl)).valueOrNull;
    final relations = validated ?? raw ?? const <MangaRelationItem>[];
    // Older builds cached relations without filtering anime entries; keep them
    // out of the manga navigation so no `/manga/<slug>-anime` route is opened.
    final mangaOnly = relations.where((r) => !_isAnimeRelation(r)).toList();
    return ContentFilter.filterRelations(mangaOnly);
  }

  static const Set<String> _animeTypeMarkers = {
    'tv',
    'tv сериал',
    'ova',
    'ona',
    'фильм',
    'movie',
    'спешл',
    'special',
  };

  bool _isAnimeRelation(MangaRelationItem relation) {
    final manga = relation.manga;
    if (manga.slugUrl.toLowerCase().endsWith('-anime')) return true;
    final type = manga.mangaType.trim().toLowerCase();
    return _animeTypeMarkers.contains(type);
  }

  /// Entries of the same story published in another medium. Relations provide the
  /// linked ones, the catalog lookup covers pairs MangaLib never linked.
  List<MangaSearchResult> _otherFormats(
    MangaDetails manga,
    List<MangaRelationItem> relations,
  ) {
    final currentTitle = primaryTitle(
      name: manga.name,
      rusName: manga.rusName,
      engName: manga.engName,
    );
    if (currentTitle.trim().isEmpty) return const [];

    final currentKind = editionKindOf(manga.mangaType);
    final nameMatches = ref
            .watch(alternateEditionsProvider(AlternateEditionsQuery(
              id: manga.id,
              title: currentTitle,
              kind: currentKind,
            )))
            .valueOrNull ??
        const <MangaSearchResult>[];

    final seen = <String>{manga.slugUrl};
    final editions = <MangaSearchResult>[];

    void addCandidate(MangaSearchResult candidate) {
      if (candidate.slugUrl.isEmpty || !seen.add(candidate.slugUrl)) return;
      final kind = editionKindOf(candidate.mangaType);
      if (kind == EditionKind.other || kind == currentKind) return;
      if (ContentFilter.isBlockedSearchResult(candidate)) return;
      editions.add(candidate);
    }

    for (final relation in relations) {
      addCandidate(relation.manga);
    }
    for (final candidate in nameMatches) {
      addCandidate(candidate);
    }
    return editions;
  }

  /// Orders the franchise around the current title, so a reader who opened a
  /// sequel by accident sees what to read first.
  Widget _buildReadingOrderSection(MangaDetails manga, bool isRu) {
    final s = DetailsStrings(isRu);
    final relations = _relations(manga.slugUrl);
    final order = buildReadingOrder(
      current: manga,
      relations: relations,
      otherFormats: _otherFormats(manga, relations),
    );
    // Only a real franchise is worth a block; alternate formats alone are
    // already covered by the section below.
    if (order.length < 2 ||
        !order.any((step) =>
            !step.isCurrent && step.kind != ReadingStepKind.otherFormat)) {
      return const SizedBox.shrink();
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: context.tokens.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        side: BorderSide(color: context.tokens.borderStrong),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.format_list_numbered_rounded,
                    size: 18, color: context.tokens.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s.readingOrder,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: context.tokens.textStrong,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              s.readingOrderSubtitle,
              style: TextStyle(fontSize: 11, color: context.tokens.textSecondary),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 104,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.zero,
                itemCount: order.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) =>
                    _buildReadingOrderCard(order[index], index, isRu),
              ),
            ),
          ],
        ),
      ),
    );
  }

  IconData _readingStepIcon(ReadingStepKind kind) {
    switch (kind) {
      case ReadingStepKind.current:
        return Icons.bookmark_rounded;
      case ReadingStepKind.mainLine:
        return Icons.import_contacts_rounded;
      case ReadingStepKind.prequel:
        return Icons.history_rounded;
      case ReadingStepKind.sequel:
        return Icons.fast_forward_rounded;
      case ReadingStepKind.spinOff:
        return Icons.call_split_rounded;
      case ReadingStepKind.related:
        return Icons.link_rounded;
      case ReadingStepKind.alternative:
        return Icons.swap_horiz_rounded;
      case ReadingStepKind.otherFormat:
        return Icons.auto_stories_rounded;
    }
  }

  Widget _buildReadingOrderCard(ReadingStep step, int index, bool isRu) {
    final s = DetailsStrings(isRu);
    final label = step.isCurrent
        ? s.youAreHere
        : (step.relationLabel.isNotEmpty ? step.relationLabel : step.formatLabel);
    final highlight = step.isCurrent ? context.tokens.accent : context.tokens.textSecondary;

    return Material(
      color: step.isCurrent
          ? context.tokens.accent.withValues(alpha: 0.14)
          : context.tokens.surfaceRaised,
      borderRadius: BorderRadius.circular(AppTokens.radiusSm),
      child: InkWell(
        onTap: step.isCurrent ? null : () => context.push('/manga/${step.slugUrl}'),
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        child: Container(
          width: 208,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTokens.radiusSm),
            border: Border.all(
              color: step.isCurrent
                  ? context.tokens.accent.withValues(alpha: 0.55)
                  : context.tokens.border,
            ),
          ),
          child: Row(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      width: 46,
                      height: 64,
                      child: (step.coverUrl ?? '').isEmpty
                          ? ColoredBox(
                              color: context.tokens.surfaceBase,
                              child: Icon(
                                _readingStepIcon(step.kind),
                                size: 18,
                                color: context.tokens.textSecondary,
                              ),
                            )
                          : CachedNetworkImage(
                              imageUrl: step.coverUrl!,
                              httpHeaders: const {'Referer': 'https://mangalib.org/'},
                              fit: BoxFit.cover,
                              placeholder: (_, __) => ColoredBox(color: context.tokens.surfaceBase),
                              errorWidget: (_, __, ___) => ColoredBox(
                                color: context.tokens.surfaceBase,
                                child: Icon(
                                  _readingStepIcon(step.kind),
                                  size: 18,
                                  color: context.tokens.textSecondary,
                                ),
                              ),
                            ),
                    ),
                  ),
                  Positioned(
                    right: -5,
                    bottom: -5,
                    child: Container(
                      width: 16,
                      height: 16,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: step.isCurrent ? context.tokens.accent : context.tokens.surfaceCard,
                        shape: BoxShape.circle,
                        border: Border.all(color: context.tokens.borderStrong),
                      ),
                      child: Text(
                        '${index + 1}',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                          color: step.isCurrent ? context.tokens.onAccent : context.tokens.textSecondary,
                          fontFeatures: AppTheme.tabularFigures,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      step.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.2,
                        fontWeight: step.isCurrent ? FontWeight.bold : FontWeight.w500,
                        color: context.tokens.textStrong,
                      ),
                    ),
                    if (label.trim().isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: step.isCurrent ? FontWeight.w600 : FontWeight.normal,
                          color: highlight,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Anime adaptations, looked up by title in the public Shikimori catalog. The
  /// chip row stays available when the lookup finds nothing or fails, so the
  /// block always leads somewhere.
  Widget _buildAnimeSection(MangaDetails manga, bool isRu) {
    final s = DetailsStrings(isRu);
    final title = primaryTitle(
      name: manga.name,
      rusName: manga.rusName,
      engName: manga.engName,
    );
    if (title.trim().isEmpty) return const SizedBox.shrink();

    final hitsAsync = ref.watch(animeAdaptationsProvider(AnimeLookupQuery(title)));
    final hintStyle = TextStyle(fontSize: 11, color: context.tokens.textSecondary);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8, left: 4),
          child: Row(
            children: [
              Icon(Icons.live_tv_rounded, size: 18, color: context.tokens.accent),
              const SizedBox(width: 8),
              Text(
                s.animeSection,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: context.tokens.textStrong,
                ),
              ),
            ],
          ),
        ),
        Text(s.animeSectionHint, style: hintStyle),
            const SizedBox(height: 10),
            hitsAsync.when(
              data: (hits) => hits.isEmpty
                  ? Text(s.animeNoneFound, style: hintStyle)
                  : SizedBox(
                      height: 104,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: hits.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 10),
                        itemBuilder: (context, index) => _buildAnimeCard(hits[index], s),
                      ),
                    ),
              loading: () => const Row(
                children: [
                  SkeletonBox(width: 188, height: 100),
                  SizedBox(width: 10),
                  SkeletonBox(width: 188, height: 100),
                ],
              ),
              error: (_, __) => Text(s.animeLookupFailed, style: hintStyle),
            ),
            const SizedBox(height: 12),
            Text(s.animeSearchHint, style: hintStyle),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _buildAnimeSearchChip(
                  'Shikimori',
                  Uri.https('shikimori.one', '/animes', {'search': title}),
                ),
                _buildAnimeSearchChip(
                  'AniList',
                  Uri.https('anilist.co', '/search/anime', {'search': title}),
                ),
                _buildAnimeSearchChip(
                  'MyAnimeList',
                  Uri.https('myanimelist.net', '/anime.php', {'q': title}),
                ),
                _buildAnimeSearchChip(
                  s.animeSearchYandex,
                  Uri.https('yandex.ru', '/search', {'text': title}),
                ),
              ],
            ),
        const SizedBox(height: 14),
      ],
    );
  }

  Widget _buildAnimeCard(AnimeHit hit, DetailsStrings s) {
    final meta = s.animeMeta(
      hit.kind,
      hit.year > 0 ? '${hit.year}' : '',
      hit.episodes > 0 ? '${hit.episodes}' : '',
    );

    return Material(
      color: context.tokens.surfaceRaised,
      borderRadius: BorderRadius.circular(AppTokens.radiusSm),
      child: InkWell(
        onTap: () => launchUrl(Uri.parse(hit.pageUrl), mode: LaunchMode.externalApplication),
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        child: Container(
          width: 244,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTokens.radiusSm),
            border: Border.all(color: context.tokens.border),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 58,
                  height: 88,
                  child: hit.imageUrl.isEmpty
                      ? ColoredBox(
                          color: context.tokens.surfaceBase,
                          child: Icon(Icons.movie_creation_outlined,
                              size: 20, color: context.tokens.textSecondary),
                        )
                      : CachedNetworkImage(
                          imageUrl: hit.imageUrl,
                          httpHeaders: const {'Referer': 'https://shikimori.one/'},
                          fit: BoxFit.cover,
                          placeholder: (_, __) => ColoredBox(color: context.tokens.surfaceBase),
                          errorWidget: (_, __, ___) => ColoredBox(
                            color: context.tokens.surfaceBase,
                            child: Icon(Icons.movie_creation_outlined,
                                size: 20, color: context.tokens.textSecondary),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      hit.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: context.tokens.textStrong,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10, color: context.tokens.textSecondary),
                      ),
                    ],
                    if (hit.score.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Icon(Icons.star_rounded, size: 12, color: context.tokens.caution),
                          const SizedBox(width: 2),
                          Text(
                            hit.score,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: context.tokens.textStrong,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAnimeSearchChip(String label, Uri uri) {
    return InkWell(
      onTap: () => launchUrl(uri, mode: LaunchMode.externalApplication),
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: context.tokens.borderStrong),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: context.tokens.textPrimary,
          ),
        ),
      ),
    );
  }

  /// Suggests the same story published in another format (manga next to a light novel).
  /// Relations catch the officially linked ones; a title lookup covers the rest.
  Widget _buildAlternateEditionsSection(MangaDetails manga, bool isRu) {
    final s = DetailsStrings(isRu);
    final relations = _relations(manga.slugUrl);
    final editions = _otherFormats(manga, relations);
    if (editions.isEmpty) return const SizedBox.shrink();

    final formats = editions
        .map((e) => e.mangaType.trim())
        .where((label) => label.isNotEmpty)
        .toSet()
        .join(' · ');

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: context.tokens.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: context.tokens.borderStrong),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_stories_rounded,
                    size: 18, color: context.tokens.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s.anotherVersion,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13.5,
                      color: context.tokens.textStrong,
                    ),
                  ),
                ),
              ],
            ),
            if (formats.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                s.availableAs(formats),
                style: TextStyle(fontSize: 11.5, color: context.tokens.textSecondary),
              ),
            ],
            const SizedBox(height: 10),
            SizedBox(
              height: 168,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: editions.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (ctx, index) {
                  final edition = editions[index];
                  final title = primaryTitle(
                    name: edition.name,
                    rusName: edition.rusName,
                    engName: edition.engName,
                  );
                  final cover = edition.coverThumbUrl.isNotEmpty
                      ? edition.coverThumbUrl
                      : edition.coverUrl;

                  return SizedBox(
                    width: 104,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => ctx.push('/manga/${edition.slugUrl}'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Stack(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: SizedBox(
                                  width: 104,
                                  height: 128,
                                  child: cover.isNotEmpty
                                      ? CachedNetworkImage(
                                          imageUrl: cover,
                                          fit: BoxFit.cover,
                                          memCacheWidth: 240,
                                          errorWidget: (_, __, ___) =>
                                              const ColoredBox(
                                            color: Color(0xFF333333),
                                            child: Icon(Icons.broken_image,
                                                size: 20, color: Colors.white54),
                                          ),
                                        )
                                      : const ColoredBox(
                                          color: Color(0xFF333333),
                                          child: Icon(Icons.menu_book_rounded,
                                              size: 20, color: Colors.white54),
                                        ),
                                ),
                              ),
                              if (edition.mangaType.isNotEmpty)
                                Positioned(
                                  left: 4,
                                  top: 4,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 5, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: 0.72),
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Text(
                                      edition.mangaType,
                                      style: const TextStyle(
                                        fontSize: 9,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.25,
                              color: context.tokens.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRelationsSection(String slugUrl, bool isRu) {
    final s = DetailsStrings(isRu);
    final raw = ref.watch(mangaRelationsProvider(slugUrl)).valueOrNull;
    final validated =
        ref.watch(availableMangaRelationsProvider(slugUrl)).valueOrNull;
    // Show the raw list immediately and drop dead entries once the probe
    // finishes, so the section does not blink while the API is checked.
    final source = validated ?? raw;
    if (source == null) return const SizedBox.shrink();
    final relations = ContentFilter.filterRelations(
      source.where((relation) => !_isAnimeRelation(relation)).toList(),
    );
    if (relations.isEmpty) return const SizedBox.shrink();

    return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8, left: 4),
              child: Row(
                children: [
                  Icon(Icons.hub_rounded, size: 18, color: context.tokens.accent),
                  const SizedBox(width: 8),
                  Text(
                    s.relations,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 180,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: relations.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (ctx, i) {
                  final item = relations[i];
                  final m = item.manga;
                  final title = m.rusName.isNotEmpty ? m.rusName : m.name;

                  return InkWell(
                    onTap: () => context.push('/manga/${m.slugUrl}'),
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      width: 105,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Stack(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: CachedNetworkImage(
                                  imageUrl: m.coverUrl,
                                  httpHeaders: const {'Referer': 'https://mangalib.org/'},
                                  width: 105,
                                  height: 135,
                                  fit: BoxFit.cover,
                                  placeholder: (_, __) => Container(color: context.tokens.surfaceRaised),
                                  errorWidget: (_, __, ___) => const Icon(Icons.broken_image),
                                ),
                              ),
                              Positioned(
                                top: 4,
                                left: 4,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.75),
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(color: context.tokens.accent, width: 0.8),
                                  ),
                                  child: Text(
                                    item.relationTitle,
                                    style: TextStyle(color: context.tokens.textStrong, fontSize: 9, fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: context.tokens.textPrimary),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
          ],
        );
      }

  Widget _buildSimilarSection(String slugUrl, bool isRu) {
    final s = DetailsStrings(isRu);
    final similarAsync = ref.watch(mangaSimilarProvider(slugUrl));

    return similarAsync.when(
      data: (similarList) {
        if (similarList.isEmpty) return const SizedBox.shrink();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8, left: 4),
              child: Row(
                children: [
                  Icon(Icons.auto_awesome_rounded, size: 18, color: context.tokens.accent),
                  const SizedBox(width: 8),
                  Text(
                    s.similar,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 190,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: similarList.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (ctx, i) {
                  final item = similarList[i];
                  final m = item.manga;
                  final title = m.rusName.isNotEmpty ? m.rusName : m.name;

                  return InkWell(
                    onTap: () => context.push('/manga/${m.slugUrl}'),
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      width: 105,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Stack(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: CachedNetworkImage(
                                  imageUrl: m.coverUrl,
                                  httpHeaders: const {'Referer': 'https://mangalib.org/'},
                                  width: 105,
                                  height: 135,
                                  fit: BoxFit.cover,
                                  placeholder: (_, __) => Container(color: context.tokens.surfaceRaised),
                                  errorWidget: (_, __, ___) => const Icon(Icons.broken_image),
                                ),
                              ),
                              if (item.votesUp > 0)
                                Positioned(
                                  top: 4,
                                  right: 4,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: 0.7),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.thumb_up_rounded, size: 9, color: context.tokens.accent),
                                        const SizedBox(width: 2),
                                        Text('${item.votesUp}', style: const TextStyle(fontSize: 9, color: Colors.white)),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: context.tokens.textPrimary),
                          ),
                          if (item.reason.isNotEmpty)
                            Text(
                              item.reason,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 9, color: context.tokens.textSecondary),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
          ],
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
    );
  }

  Widget _buildCommentsTab(int mangaId, bool isRu) {
    final s = DetailsStrings(isRu);
    final commentsAsync = ref.watch(mangaCommentsProvider(mangaId));

    return commentsAsync.when(
      data: (commentsData) {
        final rootComments = commentsData.root;
        final replies = commentsData.replies;

        if (rootComments.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.forum_outlined, size: 48, color: context.tokens.accent),
                  const SizedBox(height: 12),
                  Text(
                    s.noComments,
                    style: TextStyle(color: context.tokens.textSecondary, fontSize: 14),
                  ),
                ],
              ),
            ),
          );
        }

        return SelectionArea(
          child: ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          itemCount: rootComments.length,
          itemBuilder: (context, index) {
            final root = rootComments[index];
            final rootReplies = replies.where((r) => r.rootId == root.id).toList();

            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: context.tokens.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildCommentTile(root, isRu, isReply: false),
                    if (rootReplies.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.only(left: 12),
                        decoration: BoxDecoration(
                          border: Border(left: BorderSide(color: context.tokens.accent, width: 2)),
                        ),
                        child: Column(
                          children: rootReplies.map((reply) {
                            return Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: _buildCommentTile(reply, isRu, isReply: true),
                            );
                          }).toList(),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text(s.commentsLoadFailed('$e'))),
    );
  }

  Widget _buildCommentTile(CommentItem comment, bool isRu, {required bool isReply}) {
    final dateStr = formatCommentTimestamp(comment.createdAt);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            ClipOval(
              child: SizedBox(
                width: isReply ? 26 : 32,
                height: isReply ? 26 : 32,
                child: comment.userAvatar.isNotEmpty
                  ? CachedNetworkImage(
                      imageUrl: comment.userAvatar,
                      httpHeaders: const {'Referer': 'https://mangalib.org/'},
                      fit: BoxFit.cover,
                      placeholder: (_, __) => Container(color: context.tokens.border),
                      errorWidget: (_, __, ___) => const Icon(Icons.account_circle, size: 28),
                    )
                  : const Icon(Icons.account_circle, size: 28),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    comment.username,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: isReply ? 12 : 13,
                      color: isReply ? context.tokens.textPrimary : context.tokens.textStrong,
                    ),
                  ),
                  if (dateStr.isNotEmpty)
                    Text(
                      dateStr,
                      style: TextStyle(fontSize: 10, color: context.tokens.textSecondary),
                    ),
                ],
              ),
            ),
            if (comment.votesUp > 0 || comment.votesDown > 0)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (comment.votesUp > 0) ...[
                    Icon(Icons.thumb_up_alt_outlined, size: 13, color: context.tokens.accent),
                    const SizedBox(width: 3),
                    Text('${comment.votesUp}', style: TextStyle(fontSize: 11, color: context.tokens.textPrimary)),
                    const SizedBox(width: 6),
                  ],
                  if (comment.votesDown > 0) ...[
                    Icon(Icons.thumb_down_alt_outlined, size: 13, color: context.tokens.error),
                    const SizedBox(width: 3),
                    Text('${comment.votesDown}', style: TextStyle(fontSize: 11, color: context.tokens.error)),
                  ],
                ],
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          htmlToPlainText(comment.text),
          style: TextStyle(
            color: context.tokens.textPrimary,
            fontSize: isReply ? 12 : 13,
            height: 1.35,
          ),
        ),
      ],
    );
  }

  String _libraryCategoryLabel(String key, DetailsStrings s) {
    switch (key) {
      case 'reading': return s.categoryReading;
      case 'plan_to_read': return s.categoryPlanToRead;
      case 'completed': return s.categoryCompleted;
      case 'favorites': return s.categoryFavorites;
      case 'on_hold': return s.categoryOnHold;
      default: return s.categoryDropped;
    }
  }

  void _showLibrarySheet(BuildContext context, WidgetRef ref, MangaDetails manga, bool isRu) async {
    final currentListType = await rust_storage.getMangaListType(mangaId: manga.id);

    if (!context.mounted) return;

    final s = DetailsStrings(isRu);
    final categories = [
      (key: 'reading', icon: Icons.auto_stories_rounded),
      (key: 'plan_to_read', icon: Icons.bookmark_outline_rounded),
      (key: 'completed', icon: Icons.check_circle_outline_rounded),
      (key: 'favorites', icon: Icons.favorite_outline_rounded),
      (key: 'on_hold', icon: Icons.pause_circle_outline_rounded),
      (key: 'dropped', icon: Icons.cancel_outlined),
    ];

    Future<void> applyCategory(String key) async {
      await rust_storage.saveManga(manga: manga);
      await ref.read(libraryProvider.notifier).addToList(manga.id, key);
      ref.invalidate(libraryProvider);
      setState(() {});
      if (context.mounted) {
        final name = _libraryCategoryLabel(key, s);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.movedTo(name))),
        );
      }
    }

    Future<void> removeFromLibrary() async {
      await ref.read(libraryProvider.notifier).removeFromList(manga.id, 'all');
      ref.invalidate(libraryProvider);
      ref.invalidate(continueReadingProvider);
      setState(() {});
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.removedFromLibrary)),
        );
      }
    }

    if (isDesktopPlatform) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: context.tokens.surfaceRaised,
          title: Row(
            children: [
              Icon(Icons.collections_bookmark_outlined,
                  size: 19, color: context.tokens.accent),
              const SizedBox(width: 8),
              Expanded(child: Text(s.libraryCategory)),
            ],
          ),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ...categories.map((cat) {
                  final isSelected = currentListType == cat.key;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      cat.icon,
                      size: 19,
                      color: isSelected
                          ? context.tokens.accent
                          : context.tokens.textSecondary,
                    ),
                    title: Text(
                      _libraryCategoryLabel(cat.key, s),
                      style: TextStyle(
                        fontSize: 13,
                        color: isSelected
                            ? context.tokens.textStrong
                            : context.tokens.textPrimary,
                        fontWeight:
                            isSelected ? FontWeight.w700 : FontWeight.w400,
                      ),
                    ),
                    trailing: isSelected
                        ? Icon(Icons.check_rounded,
                            size: 18, color: context.tokens.accent)
                        : null,
                    onTap: () {
                      Navigator.pop(ctx);
                      applyCategory(cat.key);
                    },
                  );
                }),
                const Divider(),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.delete_outline_rounded,
                      size: 19, color: context.tokens.error),
                  title: Text(
                    s.removeFromLibrary,
                    style: TextStyle(
                      fontSize: 13,
                      color: context.tokens.error,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    removeFromLibrary();
                  },
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: context.tokens.surfaceRaised,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                s.libraryCategory,
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: context.tokens.textStrong),
              ),
              const Divider(height: 20),
              ...categories.map((cat) {
                final isSelected = currentListType == cat.key;
                return ListTile(
                  leading: Icon(
                    cat.icon, 
                    color: isSelected ? context.tokens.accent : context.tokens.textSecondary,
                  ),
                  title: Text(
                    _libraryCategoryLabel(cat.key, s),
                    style: TextStyle(
                      color: isSelected ? context.tokens.onAccent : context.tokens.textPrimary,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                  trailing: isSelected ? Icon(Icons.check_rounded, color: context.tokens.accent) : null,
                  onTap: () {
                    Navigator.pop(ctx);
                    applyCategory(cat.key);
                  },
                );
              }),
              const Divider(),
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: context.tokens.error),
                title: Text(s.removeFromLibrary, style: TextStyle(color: context.tokens.error)),
                onTap: () {
                  Navigator.pop(ctx);
                  removeFromLibrary();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SliverTabBarDelegate extends SliverPersistentHeaderDelegate {
  static const double _compactHeight = 46;

  final TabBar _tabBar;
  final double _topInset;
  final double _progress;
  final Widget _compactHeader;

  _SliverTabBarDelegate(
    this._tabBar,
    this._topInset,
    this._progress,
    this._compactHeader,
  );

  /// The compact row and the status bar inset grow only in the last third of the
  /// header collapse, so the inline tab bar does not reserve empty space.
  double get _reveal => ((_progress - 0.7) / 0.3).clamp(0.0, 1.0);

  double get _compactExtent => _compactHeight * _reveal;

  double get _insetExtent => _topInset * _reveal;

  double get _tabBarHeight {
    // TabBar.preferredSize ignores its own padding, while the widget reserves it
    // inside the bar; without this the pinned header is 12 px shorter than the
    // tabs and its bottom border cuts through the active indicator.
    final padding = _tabBar.padding;
    return _tabBar.preferredSize.height +
        (padding is EdgeInsets ? padding.vertical : 0.0);
  }

  @override
  double get minExtent => _tabBarHeight + _compactExtent + _insetExtent;
  @override
  double get maxExtent => minExtent;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final reveal = _reveal;
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(
          bottom: BorderSide(
            color: overlapsContent ? context.tokens.accent.withValues(alpha: 0.3) : context.tokens.border,
            width: 1,
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(height: _insetExtent),
          SizedBox(
            height: _compactExtent,
            child: ClipRect(
              child: OverflowBox(
                minHeight: _compactHeight,
                maxHeight: _compactHeight,
                alignment: Alignment.bottomCenter,
                child: Opacity(
                  opacity: reveal,
                  child: SizedBox(height: _compactHeight, child: _compactHeader),
                ),
              ),
            ),
          ),
          _tabBar,
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(_SliverTabBarDelegate oldDelegate) {
    return _tabBar != oldDelegate._tabBar ||
        _topInset != oldDelegate._topInset ||
        _progress != oldDelegate._progress;
  }
}

