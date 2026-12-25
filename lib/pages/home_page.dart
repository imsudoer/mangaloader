import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/widgets/manga_card.dart';
import 'package:mangaloader/services/update_checker.dart';
import 'package:mangaloader/l10n/strings/home_strings.dart';
import 'package:mangaloader/l10n/strings/shell_strings.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/providers/streak_provider.dart';
import 'package:mangaloader/providers/continue_reading_provider.dart';
import 'package:mangaloader/widgets/update_bottom_sheet.dart';
import 'package:mangaloader/widgets/reading_streak_button.dart';
import 'package:mangaloader/widgets/glass_scrollbar.dart';
import 'package:mangaloader/widgets/home_sections_sheet.dart';
import 'package:mangaloader/utils/tab_reselect.dart';
import 'package:mangaloader/widgets/continue_reading_section.dart';
import 'package:mangaloader/widgets/shell_back_scope.dart';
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

final topViewsCustomProvider = FutureProvider.autoDispose.family<List<MangaSearchResult>, String>((ref, time) async {
  final items = await rust_api.getTopViews(time: time);
  return ContentFilter.filterSearchResults(items);
});

final recommendationsProvider = FutureProvider.autoDispose<List<RecommendedManga>>((ref) async {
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
  const HomePage({super.key, this.reselect});

  final TabReselectSignal? reselect;

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> with ShellBackHandler {
  final ScrollController _scrollController = ScrollController();
  bool _dismissedUpdate = false;

  @override
  void initState() {
    super.initState();
    widget.reselect?.addListener(_onReselect);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkUpdatesSilently();
    });
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.reselect, oldWidget.reselect)) {
      oldWidget.reselect?.removeListener(_onReselect);
      widget.reselect?.addListener(_onReselect);
    }
  }

  @override
  void dispose() {
    widget.reselect?.removeListener(_onReselect);
    _scrollController.dispose();
    super.dispose();
  }

  void _onReselect() {
    unawaited(reselectOrRefresh(_scrollController, _refreshHome));
  }

  @override
  String get shellBackRoute => '/';

  @override
  bool handleShellBack() => scrollToTopIfNeeded(_scrollController);

  Future<void> _refreshHome() async {
    ref.invalidate(homeDataProvider);
    ref.invalidate(topViewsCustomProvider);
    ref.invalidate(continueReadingProvider);
    ref.read(streakProvider.notifier).loadStreak();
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
    final sections = ref.watch(homeSectionsProvider);
    // Continue Reading and Recommendations have their own providers. Only the
    // four catalogue blocks come from the single homepage request, so it is
    // skipped entirely when the user hides all of them.
    final needsHomeData = sections.any(
      (pref) =>
          pref.visible &&
          (pref.section == HomeSection.popular ||
              pref.section == HomeSection.topViews ||
              pref.section == HomeSection.latestUpdates ||
              pref.section == HomeSection.newReleases),
    );
    final homeAsync = needsHomeData ? ref.watch(homeDataProvider) : null;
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

    return Scaffold(
      appBar: AppBar(
        title: isDesktopPlatform
            ? Text(ShellStrings.of(context).home)
            : Row(
                children: [
                  GestureDetector(
                    onTap: () => AchievementEvents.instance.increment('logo_taps'),
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: context.tokens.accent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(Icons.menu_book_rounded, color: context.tokens.onAccent, size: 20),
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Text('Manga Loader', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 19)),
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
      body: homeAsync == null
          ? _buildScrollBody(
              data: const HomePageData(
                popular: [],
                newest: [],
                latestUpdates: [],
                topViews: [],
              ),
              sections: sections,
              topPeriod: topPeriod,
              isRu: isRu,
              s: s,
              availableUpdate: availableUpdate,
            )
          : homeAsync.when(
              data: (data) => _buildScrollBody(
                data: data,
                sections: sections,
                topPeriod: topPeriod,
                isRu: isRu,
                s: s,
                availableUpdate: availableUpdate,
              ),
              loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off_rounded, size: 48, color: Colors.grey),
                const SizedBox(height: 16),
                Text(
                  s.loadFailed,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text('$err', style: const TextStyle(color: Colors.grey, fontSize: 12), textAlign: TextAlign.center),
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

  Widget _buildScrollBody({
    required HomePageData data,
    required List<HomeSectionPref> sections,
    required String topPeriod,
    required bool isRu,
    required HomeStrings s,
    required AppUpdateInfo? availableUpdate,
  }) {
    final sectionWidgets = _buildSections(sections, data, topPeriod, isRu);
    return RefreshIndicator(
      onRefresh: _refreshHome,
      child: DesktopWidthLimit(
        child: GlassScrollbar(
          controller: _scrollController,
          child: ListView(
            controller: _scrollController,
            padding: const EdgeInsets.symmetric(vertical: 12),
            children: [
              // Available Update Banner
              if (availableUpdate != null && !_dismissedUpdate) ...[
                _buildUpdateBanner(context, availableUpdate, isRu),
                const SizedBox(height: 12),
              ],
              if (sectionWidgets.isEmpty)
                _buildNoSectionsState(s)
              else ...[
                _buildSectionsEntry(s),
                ...sectionWidgets,
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Hidden blocks are skipped before they mount, so their providers never
  /// start a request for a section the user turned off.
  List<Widget> _buildSections(
    List<HomeSectionPref> prefs,
    HomePageData data,
    String topPeriod,
    bool isRu,
  ) {
    final s = HomeStrings(isRu);
    final widgets = <Widget>[];
    for (final pref in prefs) {
      if (!pref.visible) continue;
      switch (pref.section) {
        case HomeSection.continueReading:
          widgets.add(ContinueReadingSection(isRu: isRu));
        case HomeSection.recommendations:
          widgets.add(_buildRecommendationsSection(isRu));
        case HomeSection.popular:
          widgets.add(
            _buildMangaRailSection(
              icon: Icons.local_fire_department_rounded,
              iconColor: Colors.orangeAccent,
              title: s.popular,
              subtitle: s.popularSubtitle,
              items: data.popular,
              isRu: isRu,
            ),
          );
        case HomeSection.topViews:
          widgets.add(_buildTopViewsSection(topPeriod, data.topViews, isRu));
        case HomeSection.latestUpdates:
          widgets.add(
            _buildMangaRailSection(
              icon: Icons.update_rounded,
              iconColor: Colors.lightBlueAccent,
              title: s.latestUpdates,
              subtitle: s.latestUpdatesSubtitle,
              items: data.latestUpdates,
              isRu: isRu,
            ),
          );
        case HomeSection.newReleases:
          widgets.add(
            _buildMangaRailSection(
              icon: Icons.auto_awesome_rounded,
              iconColor: context.tokens.caution,
              title: s.newReleases,
              subtitle: s.newReleasesSubtitle,
              items: data.newest,
              isRu: isRu,
            ),
          );
      }
    }
    return widgets;
  }

  Widget _buildMangaRailSection({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required List<MangaSearchResult> items,
    required bool isRu,
  }) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader(
          icon: icon,
          iconColor: iconColor,
          title: title,
          subtitle: subtitle,
          onSeeAll: () => context.go('/search'),
          isRu: isRu,
        ),
        const SizedBox(height: 12),
        _buildHorizontalMangaList(items),
        const SizedBox(height: 24),
      ],
    );
  }

  /// Persistent way into the section editor: the empty state and the profile
  /// card open the same editor, but the entry has to exist while the blocks
  /// are visible too, otherwise the user must hide everything to find it.
  Widget _buildSectionsEntry(HomeStrings s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Align(
        alignment: Alignment.centerRight,
        child: TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: context.tokens.textSecondary,
            backgroundColor: context.tokens.surfaceRaised,
            side: BorderSide(color: context.tokens.border),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () => showHomeSectionsEditor(context),
          icon: const Icon(Icons.tune_rounded, size: 16),
          label: Text(
            s.openSectionSettings,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }

  Widget _buildNoSectionsState(HomeStrings s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
      child: Column(
        children: [
          const Icon(Icons.view_agenda_outlined, size: 48, color: Colors.grey),
          const SizedBox(height: 16),
          Text(
            s.allSectionsHiddenTitle,
            textAlign: TextAlign.center,
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: context.tokens.textStrong),
          ),
          const SizedBox(height: 8),
          Text(
            s.allSectionsHiddenSubtitle,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.tokens.textSecondary, fontSize: 13, height: 1.35),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: context.tokens.accent,
              foregroundColor: context.tokens.onAccent,
            ),
            onPressed: () => showHomeSectionsEditor(context),
            icon: const Icon(Icons.tune_rounded, size: 18),
            label: Text(s.openSectionSettings),
          ),
        ],
      ),
    );
  }

  Widget _buildTopViewsSection(String currentPeriod, List<MangaSearchResult> defaultItems, bool isRu) {
    final s = HomeStrings(isRu);
    final asyncViews = ref.watch(topViewsCustomProvider(currentPeriod));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: context.tokens.positive.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(Icons.trending_up_rounded, size: 20, color: context.tokens.positive),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.topViews,
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                          ),
                          Text(
                            s.topViewsSubtitle,
                            style: TextStyle(fontSize: 12, color: context.tokens.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // Period Switcher Chips
              Container(
                decoration: BoxDecoration(
                  color: context.tokens.surfaceRaised,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: context.tokens.borderStrong),
                ),
                padding: const EdgeInsets.all(2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildPeriodBtn('day', s.periodDay, currentPeriod),
                    _buildPeriodBtn('week', s.periodWeek, currentPeriod),
                    _buildPeriodBtn('month', s.periodMonth, currentPeriod),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        asyncViews.when(
          data: (items) => _buildHorizontalMangaList(items.isNotEmpty ? items : defaultItems),
          loading: () => const SizedBox(
            height: 230,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, __) => _buildHorizontalMangaList(defaultItems),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _buildPeriodBtn(String key, String label, String activeKey) {
    final isActive = key == activeKey;
    return InkWell(
      onTap: () {
        ref.read(topViewsPeriodProvider.notifier).state = key;
      },
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: isActive ? context.tokens.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          style: TextStyle(
            fontSize: 11,
            fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
            color: isActive ? context.tokens.onAccent : context.tokens.textSecondary,
          ),
          child: Text(label),
        ),
      ),
    );
  }

  Widget _buildSectionHeader({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    VoidCallback? onSeeAll,
    required bool isRu,
  }) {
    final s = HomeStrings(isRu);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 20, color: iconColor),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                      ),
                      Text(
                        subtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (onSeeAll != null)
            TextButton(
              onPressed: onSeeAll,
              child: Text(s.seeAll, style: TextStyle(color: context.tokens.textPrimary)),
            ),
        ],
      ),
    );
  }

  Widget _buildHorizontalMangaList(List<MangaSearchResult> items) {
    if (isDesktopPlatform) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final columns = DesktopLayout.gridColumns(
            constraints.maxWidth - 32,
            minTileWidth: 164,
            max: 9,
          );
          // Long rails become a two-row grid on desktop instead of a horizontal
          // strip that hides half the catalogue behind a scroll gesture.
          final visible = items.take(columns * 2).toList();
          return GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              childAspectRatio: 0.65,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
            ),
            itemCount: visible.length,
            itemBuilder: (context, index) {
              final manga = visible[index];
              return MouseRegion(
                cursor: SystemMouseCursors.click,
                child: MangaCard(
                  manga: manga,
                  onTap: () => context.push('/manga/${manga.slugUrl}'),
                ),
              );
            },
          );
        },
      );
    }

    return SizedBox(
      height: 230,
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
        backgroundColor: context.tokens.surfaceRaised,
        title: Text(s.pasteLink),
        content: TextField(
          decoration: const InputDecoration(hintText: 'https://mangalib.me/...'),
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

  Widget _buildUpdateBanner(BuildContext context, AppUpdateInfo update, bool isRu) {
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
              context.tokens.accent.withValues(alpha: 0.22),
              context.tokens.surfaceRaised,
            ],
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: context.tokens.accent.withValues(alpha: 0.45),
            width: 1.2,
          ),
          boxShadow: const [
            BoxShadow(color: Colors.black26, blurRadius: 8, offset: Offset(0, 3)),
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: context.tokens.accent.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: context.tokens.accent.withValues(alpha: 0.5),
                  width: 1,
                ),
              ),
              child: Icon(Icons.system_update_rounded, color: context.tokens.textPrimary, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 2,
                    children: [
                      Text(
                        s.newUpdate,
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: context.tokens.textStrong),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: context.tokens.accent,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          update.tagName.startsWith('v') ? update.tagName : 'v${update.tagName}',
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: context.tokens.onAccent),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s.newUpdateSubtitle,
                    style: TextStyle(fontSize: 11.5, color: context.tokens.textSecondary),
                  ),
                ],
              ),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: context.tokens.accent,
                foregroundColor: context.tokens.onAccent,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => AppUpdateBottomSheet.show(context, ref, update, isRu),
              child: Text(s.update, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 4),
            IconButton(
              icon: Icon(Icons.close_rounded, size: 18, color: context.tokens.textSecondary),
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
              icon: Icons.recommend_rounded,
              iconColor: const Color(0xFF81C784),
              title: s.recommendations,
              subtitle: s.recommendationsSubtitle,
              onSeeAll: () => context.go('/search'),
              isRu: isRu,
            ),
            const SizedBox(height: 12),
            _buildHorizontalMangaList(
              items
                  .map(
                    (rec) => MangaSearchResult(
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
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 20),
          ],
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
    );
  }
}

