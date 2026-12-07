import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:mangaloader/providers/manga_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/widgets/manga_card.dart';
import 'package:mangaloader/services/update_checker.dart';
import 'package:mangaloader/l10n/strings/home_strings.dart';
import 'package:mangaloader/desktop/desktop_shell.dart'
    show DesktopSearchButton;
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/providers/streak_provider.dart';
import 'package:mangaloader/providers/continue_reading_provider.dart';
import 'package:mangaloader/widgets/update_bottom_sheet.dart';
import 'package:mangaloader/widgets/reading_streak_button.dart';
import 'package:mangaloader/widgets/glass_scrollbar.dart';
import 'package:mangaloader/widgets/error_placeholder.dart';
import 'package:mangaloader/widgets/continue_reading_section.dart';
import 'package:mangaloader/services/streak_notification_service.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/services/achievement_events.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/desktop/desktop_widgets.dart';
import 'package:mangaloader/theme/app_tokens.dart';

final homeDataProvider = FutureProvider.autoDispose<HomePageData>((ref) async {
  final data = await rust_api.getHomepage();
  if (!isRuStoreBuild) return data;
  return HomePageData(
    popular: ContentFilter.filterSearchResults(data.popular),
    newest: ContentFilter.filterSearchResults(data.newest),
    latestUpdates: ContentFilter.filterSearchResults(data.latestUpdates),
    topViews: ContentFilter.filterSearchResults(data.topViews),
  );
});

final topViewsPeriodProvider = StateProvider<String>((ref) => 'day');

final topViewsCustomProvider = FutureProvider.autoDispose
    .family<List<MangaSearchResult>, String>((ref, time) async {
  final items = await rust_api.getTopViews(time: time);
  return ContentFilter.filterSearchResults(items);
});

final recommendationsProvider =
    FutureProvider.autoDispose<List<RecommendedManga>>((ref) async {
  final items = await rust_storage.getRecommendations(limit: 10);
  if (!isRuStoreBuild) return items;
  return items
      .where((r) =>
          !ContentFilter.isBlockedText(r.name) &&
          !ContentFilter.isBlockedText(r.rusName) &&
          !ContentFilter.isBlockedText(r.slugUrl))
      .toList();
});

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  bool _dismissedUpdate = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkUpdatesSilently();
    });
  }

  Future<void> _checkUpdatesSilently() async {
    if (isRuStoreBuild) return;
    final autoCheck = ref.read(autoCheckUpdatesProvider);
    if (!autoCheck) return;
    final currentUpdate = ref.read(availableUpdateProvider);
    if (currentUpdate != null) return;

    try {
      final channel = ref.read(updateChannelProvider);
      final info = await UpdateChecker.checkForUpdates(channel: channel);
      if (info != null && info.hasUpdate && mounted) {
        ref.read(availableUpdateProvider.notifier).state = info;
        final isRu = Localizations.localeOf(context).languageCode == 'ru';
        StreakNotificationService.showUpdateNotificationOnce(info, isRu: isRu);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final homeAsync = ref.watch(homeDataProvider);
    final topPeriod = ref.watch(topViewsPeriodProvider);
    final availableUpdate = ref.watch(availableUpdateProvider);
    final isRu = Localizations.localeOf(context).languageCode == 'ru';
    final s = HomeStrings.of(context);

    if (isDesktopPlatform) {
      ref.listen<int>(desktopRefreshProvider, (_, __) {
        ref.invalidate(homeDataProvider);
        ref.invalidate(topViewsCustomProvider);
        ref.invalidate(recommendationsProvider);
        ref.invalidate(continueReadingProvider);
        ref.read(streakProvider.notifier).loadStreak();
      });
    }

    if (isDesktopPlatform) {
      return _desktopHome(s, homeAsync, availableUpdate, topPeriod, isRu);
    }

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            GestureDetector(
              onTap: () => AchievementEvents.instance.increment('logo_taps'),
              child: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppTokens.accent,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.menu_book_rounded,
                    color: Colors.white, size: 20),
              ),
            ),
            const SizedBox(width: 10),
            const Text('Manga Loader',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 19)),
          ],
        ),
        actions: [
          const ReadingStreakButton(),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.history_rounded),
            tooltip: s.readingHistory,
            onPressed: () => context.push('/history'),
          ),
          IconButton(
            icon: const Icon(Icons.search_rounded),
            tooltip: s.catalogAndSearch,
            onPressed: () => context.go('/search'),
          ),
          IconButton(
            icon: const Icon(Icons.link_rounded),
            tooltip: s.pasteLink,
            onPressed: () => _showPasteLinkDialog(context, isRu),
          ),
        ],
      ),
      body: homeAsync.when(
        data: (data) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(homeDataProvider);
            ref.invalidate(topViewsCustomProvider);
            ref.invalidate(continueReadingProvider);
            ref.read(streakProvider.notifier).loadStreak();
          },
          child: DesktopWidthLimit(
            child: GlassScrollbar(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 12),
                children: [
                  // Available Update Banner
                  if (availableUpdate != null && !_dismissedUpdate) ...[
                    _buildUpdateBanner(context, availableUpdate, isRu),
                    const SizedBox(height: 12),
                  ],

                  // Continue Reading (Always at the top)
                  ContinueReadingSection(isRu: isRu),
                  const SizedBox(height: 16),

                  // Recommendations Section
                  _buildRecommendationsSection(isRu),
                  const SizedBox(height: 20),

                  // Popular Section
                  if (data.popular.isNotEmpty) ...[
                    _buildSectionHeader(
                      title: s.popular,
                      subtitle: s.popularSubtitle,
                      onSeeAll: () => context.go('/search'),
                      isRu: isRu,
                    ),
                    const SizedBox(height: 12),
                    _buildHorizontalMangaList(data.popular),
                    const SizedBox(height: 24),
                  ],

                  // Top Views with Period Filter
                  _buildTopViewsSection(topPeriod, data.topViews, isRu),
                  const SizedBox(height: 24),

                  // Latest Updates
                  if (data.latestUpdates.isNotEmpty) ...[
                    _buildSectionHeader(
                      title: s.latestUpdates,
                      subtitle: s.latestUpdatesSubtitle,
                      onSeeAll: () => context.go('/search'),
                      isRu: isRu,
                    ),
                    const SizedBox(height: 12),
                    _buildHorizontalMangaList(data.latestUpdates),
                    const SizedBox(height: 24),
                  ],

                  // New Releases
                  if (data.newest.isNotEmpty) ...[
                    _buildSectionHeader(
                      title: s.newReleases,
                      subtitle: s.newReleasesSubtitle,
                      onSeeAll: () => context.go('/search'),
                      isRu: isRu,
                    ),
                    const SizedBox(height: 12),
                    _buildHorizontalMangaList(data.newest),
                    const SizedBox(height: 24),
                  ],
                ],
              ),
            ),
          ),
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off_rounded,
                    size: 48, color: Colors.grey),
                const SizedBox(height: 16),
                Text(
                  s.loadFailed,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text('$err',
                    style: const TextStyle(color: Colors.grey, fontSize: 12),
                    textAlign: TextAlign.center),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: () => ref.invalidate(homeDataProvider),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(s.retry),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopHome(
    HomeStrings s,
    AsyncValue<HomePageData> homeAsync,
    AppUpdateInfo? update,
    String period,
    bool isRu,
  ) {
    final data = homeAsync.valueOrNull;
    final recommendations = ref.watch(recommendationsProvider).valueOrNull ??
        const <RecommendedManga>[];
    final personalized = recommendations.isNotEmpty;
    final discoveries = <String, MangaSearchResult>{
      for (final item in [
        ...?data?.newest,
        ...?data?.topViews,
        ...?data?.popular,
      ])
        item.slugUrl: item,
    }.values.toList(growable: false);
    final recommended = personalized
        ? recommendations.map(_recommendationResult).toList(growable: false)
        : discoveries;
    final featured = data?.popular.firstOrNull ?? recommended.firstOrNull;

    return Scaffold(
      body: DesktopWidthLimit(
        child: GlassScrollbar(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(0, 12, 0, 32),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 34),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 356),
                        child: LayoutBuilder(
                          builder: (context, constraints) =>
                              DesktopSearchButton(
                            expanded: constraints.maxWidth >= 156,
                            onTap: () {
                              context.go('/search');
                              ref
                                  .read(desktopSearchFocusProvider.notifier)
                                  .state++;
                            },
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 20),
                    const ReadingStreakButton(),
                    const SizedBox(width: 12),
                    IconButton(
                      icon: const Icon(Icons.history_rounded, size: 26),
                      tooltip: s.readingHistory,
                      onPressed: () => context.push('/history'),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: const Icon(Icons.link_rounded, size: 27),
                      tooltip: s.pasteLink,
                      onPressed: () => _showPasteLinkDialog(context, isRu),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              if (update != null && !_dismissedUpdate) ...[
                _buildUpdateBanner(context, update, isRu),
                const SizedBox(height: 18),
              ],
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 36),
                child: ContinueReadingSection(isRu: isRu, featured: featured),
              ),
              if (recommended.isNotEmpty)
                _desktopShelf(
                  title: personalized ? s.recommendationsShort : s.discover,
                  items: recommended,
                  action: TextButton.icon(
                    onPressed: () => context.go('/search'),
                    iconAlignment: IconAlignment.end,
                    icon: const Icon(Icons.arrow_forward_rounded),
                    label: Text(s.toCatalog),
                    style: TextButton.styleFrom(
                      textStyle: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              if (data != null) ...[
                if (data.popular.isNotEmpty) _popularList(s, data.popular),
                _buildTopViewsSection(period, data.topViews, isRu),
                if (data.latestUpdates.isNotEmpty)
                  _desktopShelf(
                      title: s.latestUpdates,
                      items: data.latestUpdates,
                      divided: true),
                if (data.newest.isNotEmpty)
                  _desktopShelf(
                      title: s.newReleases, items: data.newest, divided: true),
              ] else if (homeAsync.isLoading)
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (homeAsync.hasError)
                ErrorPlaceholder(
                  icon: Icons.cloud_off_rounded,
                  title: s.catalogUnavailable,
                  message: s.catalogUnavailableHint,
                  log: homeAsync.error.toString(),
                  retryLabel: s.retry,
                  onRetry: () => ref.invalidate(homeDataProvider),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _popularList(HomeStrings s, List<MangaSearchResult> items) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 26, 36, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(),
          const SizedBox(height: 16),
          Text(s.popular, style: theme.textTheme.headlineLarge),
          const SizedBox(height: 12),
          for (final manga in items.take(6))
            ListTile(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: CachedNetworkImage(
                  imageUrl: manga.coverUrl,
                  httpHeaders: const {'Referer': 'https://mangalib.org/'},
                  width: 36,
                  height: 48,
                  fit: BoxFit.cover,
                  errorWidget: (_, __, ___) =>
                      const Icon(Icons.broken_image_outlined),
                ),
              ),
              title: Text(manga.rusName.isEmpty ? manga.name : manga.rusName),
              subtitle: manga.mangaType.isEmpty ? null : Text(manga.mangaType),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => context.push('/manga/${manga.slugUrl}'),
            ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
                onPressed: () => context.go('/search'),
                child: Text(s.toCatalog)),
          ),
        ],
      ),
    );
  }

  void _previewManga(MangaSearchResult manga) {
    final s = HomeStrings.of(context);
    showGeneralDialog<void>(
      context: context,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierDismissible: true,
      transitionDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppTokens.fast,
      transitionBuilder: (_, animation, __, child) => SlideTransition(
        position: Tween(begin: const Offset(0.12, 0), end: Offset.zero)
            .animate(CurvedAnimation(parent: animation, curve: Curves.easeOut)),
        child: child,
      ),
      pageBuilder: (dialogContext, _, __) => Align(
        alignment: AlignmentDirectional.centerEnd,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SizedBox(
            width: double.infinity,
            height: double.infinity,
            child: Material(
            color: Theme.of(dialogContext).colorScheme.surface,
            child: SafeArea(
              child: Consumer(
                builder: (context, panelRef, _) {
                  final details =
                      panelRef.watch(mangaDetailsProvider(manga.slugUrl));
                  return Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: CloseButton(
                              onPressed: () =>
                                  Navigator.of(dialogContext).pop()),
                        ),
                        Text(
                          manga.rusName.isEmpty ? manga.name : manga.rusName,
                          style: Theme.of(context).textTheme.headlineLarge,
                        ),
                        const SizedBox(height: 16),
                        Expanded(
                          child: details.when(
                            loading: () => const Center(
                                child: CircularProgressIndicator()),
                            error: (_, __) => TextButton(
                              onPressed: () => panelRef.invalidate(
                                  mangaDetailsProvider(manga.slugUrl)),
                              child: Text(s.retry),
                            ),
                            data: (data) => SingleChildScrollView(
                              child: Text(data.summary.trim().isEmpty
                                  ? s.noSummary
                                  : data.summary),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: () {
                            Navigator.of(dialogContext).pop();
                            if (mounted) {
                              context.push('/manga/${manga.slugUrl}');
                            }
                          },
                          child: Text(s.openTitle),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        ),
      ),
    );
  }

  Widget _desktopShelf({
    required String title,
    required List<MangaSearchResult> items,
    Widget? action,
    bool divided = false,
  }) {
    final heading = Theme.of(context).textTheme.headlineLarge?.copyWith(
          fontSize: 29,
          height: 1.15,
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 26, 36, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (divided) ...[
            const Divider(height: 1),
            const SizedBox(height: 22),
          ],
          Row(
            children: [
              Expanded(
                child:
                    Semantics(header: true, child: Text(title, style: heading)),
              ),
              if (action != null) action,
            ],
          ),
          const SizedBox(height: 16),
          _desktopPosters(items),
        ],
      ),
    );
  }

  Widget _desktopPosters(List<MangaSearchResult> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    return _DesktopPosterShelf(
      items: items,
      onOpen: (manga) => context.push('/manga/${manga.slugUrl}'),
      onPreview: _previewManga,
    );
  }

  Widget _buildTopViewsSection(
      String currentPeriod, List<MangaSearchResult> defaultItems, bool isRu) {
    final s = HomeStrings(isRu);
    final asyncViews = ref.watch(topViewsCustomProvider(currentPeriod));

    if (isDesktopPlatform) {
      return asyncViews.when(
        data: (items) => _desktopTopViews(
          s,
          currentPeriod,
          items.isEmpty ? defaultItems : items,
        ),
        loading: () => _desktopTopViews(s, currentPeriod, defaultItems),
        error: (_, __) => _desktopTopViews(s, currentPeriod, defaultItems),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader(
          title: s.topViews,
          subtitle: s.topViewsSubtitle,
          isRu: isRu,
          trailing: Wrap(
            spacing: 4,
            children: [
              _buildPeriodBtn('day', s.periodDay, currentPeriod),
              _buildPeriodBtn('week', s.periodWeek, currentPeriod),
              _buildPeriodBtn('month', s.periodMonth, currentPeriod),
            ],
          ),
        ),
        const SizedBox(height: 12),
        asyncViews.when(
          data: (items) => _buildHorizontalMangaList(
              items.isNotEmpty ? items : defaultItems),
          loading: () => const SizedBox(
            height: 266,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, __) => _buildHorizontalMangaList(defaultItems),
        ),
      ],
    );
  }

  Widget _desktopTopViews(
    HomeStrings s,
    String period,
    List<MangaSearchResult> items,
  ) {
    return _desktopShelf(
      title: s.topViews,
      items: items,
      divided: true,
      action: PopupMenuButton<String>(
        tooltip: s.topViews,
        initialValue: period,
        onSelected: (value) =>
            ref.read(topViewsPeriodProvider.notifier).state = value,
        itemBuilder: (_) => [
          PopupMenuItem(value: 'day', child: Text(s.periodDay)),
          PopupMenuItem(value: 'week', child: Text(s.periodWeek)),
          PopupMenuItem(value: 'month', child: Text(s.periodMonth)),
        ],
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.spaceSm),
          child: Row(
            children: [
              Text(switch (period) {
                'week' => s.periodWeek,
                'month' => s.periodMonth,
                _ => s.periodDay,
              }),
              const Icon(Icons.arrow_drop_down_rounded),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPeriodBtn(String key, String label, String activeKey) {
    final isActive = key == activeKey;
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: isActive,
      child: TextButton(
        onPressed: () => ref.read(topViewsPeriodProvider.notifier).state = key,
        style: TextButton.styleFrom(
          foregroundColor:
              isActive ? colors.onSurface : colors.onSurfaceVariant,
          backgroundColor: isActive ? colors.surfaceContainerHighest : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusSm),
          ),
        ),
        child: Text(label),
      ),
    );
  }

  Widget _buildSectionHeader({
    required String title,
    required String subtitle,
    required bool isRu,
    VoidCallback? onSeeAll,
    Widget? trailing,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final action = trailing ??
        (onSeeAll == null
            ? null
            : TextButton(
                onPressed: onSeeAll,
                child: Text(HomeStrings(isRu).seeAll),
              ));

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceLg),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: theme.dividerColor)),
        ),
        child: Padding(
          padding: const EdgeInsets.only(top: AppTokens.spaceMd),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final heading = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(title, style: theme.textTheme.headlineLarge),
                  ),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              );

              if (action == null) return heading;
              if (constraints.maxWidth < 520) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [heading, action],
                );
              }
              return Row(
                children: [
                  Expanded(child: heading),
                  const SizedBox(width: AppTokens.spaceMd),
                  action,
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildHorizontalMangaList(List<MangaSearchResult> items) {
    return SizedBox(
      height: 266,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        itemBuilder: (context, index) {
          final manga = items[index];
          return Container(
            width: 140,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            child: MangaCard(
              manga: manga,
              onTap: () => context.push('/manga/${manga.slugUrl}'),
            ),
          );
        },
      ),
    );
  }

  void _showPasteLinkDialog(BuildContext context, bool isRu) {
    final s = HomeStrings(isRu);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTokens.surfaceRaised,
        title: Text(s.pasteLink),
        content: TextField(
          decoration:
              const InputDecoration(hintText: 'https://mangalib.me/...'),
          onSubmitted: (val) {
            Navigator.pop(ctx);
            final parsedUrl = rust_api.parseMangaUrl(url: val);
            if (parsedUrl != null) {
              context.push('/manga/$parsedUrl');
            } else {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(s.invalidLink)),
              );
            }
          },
        ),
      ),
    );
  }

  Widget _buildUpdateBanner(
      BuildContext context, AppUpdateInfo update, bool isRu) {
    final s = HomeStrings(isRu);
    return InkWell(
      onTap: () => AppUpdateBottomSheet.show(context, ref, update, isRu),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              AppTokens.accent.withValues(alpha: 0.22),
              AppTokens.surfaceRaised,
            ],
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: AppTokens.accent.withValues(alpha: 0.45),
            width: 1.2,
          ),
          boxShadow: const [
            BoxShadow(
                color: Colors.black26, blurRadius: 8, offset: Offset(0, 3)),
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppTokens.accent.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppTokens.accent.withValues(alpha: 0.5),
                  width: 1,
                ),
              ),
              child: const Icon(Icons.system_update_rounded,
                  color: AppTokens.textPrimary, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        s.newUpdate,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: Colors.white),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: AppTokens.accent,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          update.tagName.startsWith('v')
                              ? update.tagName
                              : 'v${update.tagName}',
                          style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s.newUpdateSubtitle,
                    style: const TextStyle(
                        fontSize: 11.5, color: AppTokens.textSecondary),
                  ),
                ],
              ),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppTokens.accent,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () =>
                  AppUpdateBottomSheet.show(context, ref, update, isRu),
              child: Text(s.update,
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 4),
            IconButton(
              icon: const Icon(Icons.close_rounded,
                  size: 18, color: Colors.white54),
              tooltip: s.dismiss,
              onPressed: () => setState(() => _dismissedUpdate = true),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecommendationsSection(bool isRu) {
    final s = HomeStrings(isRu);
    final recAsync = ref.watch(recommendationsProvider);

    return recAsync.when(
      data: (items) {
        if (items.isEmpty) return const SizedBox.shrink();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSectionHeader(
              title: s.recommendations,
              subtitle: s.recommendationsSubtitle,
              onSeeAll: () => context.go('/search'),
              isRu: isRu,
            ),
            const SizedBox(height: 12),
            _buildHorizontalMangaList(
              items.map(_recommendationResult).toList(),
            ),
          ],
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
    );
  }

  MangaSearchResult _recommendationResult(RecommendedManga rec) {
    return MangaSearchResult(
      id: rec.mangaId,
      name: rec.name,
      rusName: rec.rusName,
      engName: '',
      slug: '',
      slugUrl: rec.slugUrl,
      coverUrl: rec.coverUrl,
      coverThumbUrl: rec.coverThumbUrl,
      mangaType: rec.mangaType,
      typeId: 0,
      status: '',
      statusId: 0,
      ageRestriction: '',
      ratingAverage: rec.ratingAverage,
      ratingVotes: '0',
      releaseDate: null,
    );
  }
}

class _DesktopPosterShelf extends StatefulWidget {
  const _DesktopPosterShelf({
    required this.items,
    required this.onOpen,
    required this.onPreview,
  });

  final List<MangaSearchResult> items;
  final ValueChanged<MangaSearchResult> onOpen;
  final ValueChanged<MangaSearchResult> onPreview;

  @override
  State<_DesktopPosterShelf> createState() => _DesktopPosterShelfState();
}

class _DesktopPosterShelfState extends State<_DesktopPosterShelf> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 18.0;
        final count = DesktopLayout.gridColumns(
          constraints.maxWidth,
          minTileWidth: 142,
          gap: gap,
          max: 7,
        );
        final width = (constraints.maxWidth - (count - 1) * gap) / count;
        final captionHeight = MangaCard.posterCaptionHeight(context);

        return SizedBox(
          height: width / 0.72 + captionHeight,
          child: Scrollbar(
            controller: _controller,
            child: ListView.separated(
              controller: _controller,
              primary: false,
              scrollDirection: Axis.horizontal,
              itemCount: widget.items.length,
              separatorBuilder: (_, __) => const SizedBox(width: gap),
              itemBuilder: (context, index) {
                final manga = widget.items[index];
                return SizedBox(
                  width: width,
                  child: MangaCard(
                    manga: manga,
                    posterShelf: true,
                    onLongPress: () => widget.onPreview(manga),
                    onPreview: () => widget.onPreview(manga),
                    onTap: () => widget.onOpen(manga),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}
