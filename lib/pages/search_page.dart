import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/l10n/strings/search_strings.dart';
import 'package:mangaloader/providers/search_provider.dart';
import 'package:mangaloader/providers/manga_provider.dart';
import 'package:mangaloader/widgets/manga_card.dart';
import 'package:mangaloader/widgets/collection_card.dart';
import 'package:mangaloader/widgets/skeleton.dart';
import 'package:mangaloader/widgets/empty_state.dart';
import 'package:mangaloader/widgets/shell_back_scope.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/utils/tab_reselect.dart';

class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key, this.reselect});

  final TabReselectSignal? reselect;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> with ShellBackHandler {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _catalogScrollController = ScrollController();
  final ScrollController _collectionsScrollController = ScrollController();
  int _selectedTab = 0; // 0: Catalog, 1: Collections
  final List<MangaCollectionItem> _collections = [];
  bool _isLoadingCollections = false;
  String? _collectionsError;

  // Offline mode: search only what is already stored on the device.
  bool _localOnly = false;
  String _localQuery = '';
  Timer? _localDebounce;

  @override
  void initState() {
    super.initState();
    widget.reselect?.addListener(_onReselect);
    if (isDesktopPlatform) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final pending = ref.read(desktopCatalogSearchQueryProvider);
        if (pending != null) {
          ref.read(desktopCatalogSearchQueryProvider.notifier).state = null;
          _applyDesktopCatalogQuery(pending);
        } else {
          _searchFocusNode.requestFocus();
        }
      });
    }
  }

  void _applyDesktopCatalogQuery(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty || !mounted) return;
    if (_selectedTab != 0) setState(() => _selectedTab = 0);
    _searchController.text = trimmed;
    _searchController.selection =
        TextSelection.collapsed(offset: trimmed.length);
    if (_localOnly) {
      _scheduleLocalSearch(trimmed);
    } else {
      ref.read(searchProvider.notifier).search(trimmed);
    }
    ref.read(searchHistoryProvider.notifier).addQuery(trimmed);
    _searchFocusNode.requestFocus();
    setState(() {});
  }

  void _scheduleLocalSearch(String value) {
    _localDebounce?.cancel();
    _localDebounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      setState(() => _localQuery = value.trim());
    });
  }

  void _toggleLocalOnly(bool value) {
    setState(() {
      _localOnly = value;
      _localQuery = _searchController.text.trim();
    });
    if (!value) {
      // Switching back to the online catalog must re-run the remote query.
      ref.read(searchProvider.notifier).search(_searchController.text);
    }
  }

  static const List<String> _sortIds = [
    'views',
    'rate_avg',
    'created_at',
    'chap_count',
    'releaseDate',
    'name',
  ];

  static const List<int?> _typeOptions = [null, 1, 5, 6, 8, 9, 3];

  static const List<int?> _statusOptions = [null, 1, 2, 3, 4];

  String _sortLabel(String id, SearchStrings s) {
    switch (id) {
      case 'views': return s.sortPopularity;
      case 'rate_avg': return s.sortRating;
      case 'created_at': return s.sortNewest;
      case 'chap_count': return s.sortChapters;
      case 'releaseDate': return s.sortReleaseYear;
      case 'name': return s.sortAlphabetical;
      default: return s.sortPopularity;
    }
  }

  String _typeLabel(int? typeId, SearchStrings s) {
    switch (typeId) {
      case null: return s.typeAll;
      case 1: return s.typeManga;
      case 5: return s.typeManhwa;
      case 6: return s.typeManhua;
      case 8: return s.typeRumanga;
      case 9: return s.typeComic;
      default: return s.typeSingle;
    }
  }

  String _statusLabel(int? statusId, SearchStrings s) {
    switch (statusId) {
      case null: return s.statusAll;
      case 1: return s.statusOngoing;
      case 2: return s.statusCompleted;
      case 3: return s.statusAnnounced;
      default: return s.statusOnHold;
    }
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.reselect, oldWidget.reselect)) {
      oldWidget.reselect?.removeListener(_onReselect);
      widget.reselect?.addListener(_onReselect);
    }
  }

  void _onReselect() {
    if (_selectedTab == 1) {
      unawaited(
        reselectOrRefresh(
          _collectionsScrollController,
          () => _loadCollections(refresh: true),
        ),
      );
      return;
    }
    unawaited(reselectOrRefresh(_catalogScrollController, _refreshCatalog));
  }

  Future<void> _refreshCatalog() async {
    if (_localOnly) {
      if (mounted) setState(() => _localQuery = _searchController.text.trim());
      return;
    }
    await ref.read(searchProvider.notifier).loadCatalog();
  }

  @override
  String get shellBackRoute => '/search';

  @override
  bool handleShellBack() {
    final controller = _selectedTab == 0
        ? _catalogScrollController
        : _collectionsScrollController;
    return scrollToTopIfNeeded(controller);
  }

  @override
  void dispose() {
    widget.reselect?.removeListener(_onReselect);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _catalogScrollController.dispose();
    _collectionsScrollController.dispose();
    _localDebounce?.cancel();
    super.dispose();
  }

  Future<void> _loadCollections({bool refresh = false}) async {
    if (_isLoadingCollections) return;
    if (_collections.isNotEmpty && !refresh) return;
    setState(() {
      _isLoadingCollections = true;
      _collectionsError = null;
    });

    try {
      final items = await rust_api.getCollections(page: 1, sortBy: 'popularity');
      final visible = ContentFilter.filterCollections(items);
      if (mounted) {
        setState(() {
          if (refresh) _collections.clear();
          _collections.addAll(visible);
          _isLoadingCollections = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _collectionsError = e.toString();
          _isLoadingCollections = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final searchState = ref.watch(searchProvider);
    final filter = ref.watch(catalogFilterProvider);
    final isRu = Localizations.localeOf(context).languageCode == 'ru';
    final s = SearchStrings.of(context);
    final activeCount = filter.activeFiltersCount;

    if (isDesktopPlatform) {
      ref.listen<String?>(desktopCatalogSearchQueryProvider, (_, query) {
        if (query == null) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (ref.read(desktopCatalogSearchQueryProvider) != query) return;
          ref.read(desktopCatalogSearchQueryProvider.notifier).state = null;
          _applyDesktopCatalogQuery(query);
        });
      });
      ref.listen<int>(desktopSearchFocusProvider, (_, __) {
        if (!mounted) return;
        if (_selectedTab != 0) setState(() => _selectedTab = 0);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _searchFocusNode.requestFocus();
        });
      });
      ref.listen<int>(desktopRefreshProvider, (_, __) {
        if (_localOnly) {
          setState(() => _localQuery = _searchController.text.trim());
        } else {
          ref.read(searchProvider.notifier).loadCatalog();
        }
      });
    }

    // In offline mode the same grid renders local FTS hits instead of the remote
    // catalog, so pagination, empty and error states stay identical.
    final AsyncValue<CatalogState> effectiveState = _localOnly
        ? ref.watch(localSearchProvider(_localQuery)).when(
              data: (items) => AsyncValue.data(
                CatalogState(items: items, hasMore: false),
              ),
              loading: () => const AsyncValue.loading(),
              error: AsyncValue.error,
            )
        : searchState;

    return Scaffold(
      appBar: AppBar(
        title: Text(s.title),
        actions: [
          IconButton(
            icon: Icon(
              _localOnly ? Icons.offline_pin_rounded : Icons.offline_pin_outlined,
              color: _localOnly ? context.tokens.accent : null,
            ),
            tooltip: _localOnly ? s.searchOnlineCatalog : s.searchSavedOnly,
            onPressed: () => _toggleLocalOnly(!_localOnly),
          ),
          IconButton(
            icon: const Icon(Icons.link_rounded),
            tooltip: s.pasteLink,
            onPressed: () => _showPasteLinkDialog(context, isRu),
          ),
        ],
      ),
      body: Column(
        children: [
          // Section Switcher (Catalog / Collections)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: SegmentedButton<int>(
              style: SegmentedButton.styleFrom(
                selectedBackgroundColor: context.tokens.accent,
                selectedForegroundColor: context.tokens.onAccent,
                visualDensity: VisualDensity.compact,
                textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
              ),
              segments: [
                ButtonSegment(
                  value: 0,
                  label: Text(s.catalog),
                  icon: const Icon(Icons.grid_view_rounded, size: 16),
                ),
                ButtonSegment(
                  value: 1,
                  label: Text(s.collections),
                  icon: const Icon(Icons.collections_bookmark_rounded, size: 16),
                ),
              ],
              selected: {_selectedTab},
              onSelectionChanged: (val) {
                setState(() => _selectedTab = val.first);
                if (val.first == 1) {
                  _loadCollections();
                }
              },
            ),
          ),

          if (_selectedTab == 0) ...[
            // Search Input Bar with Filter Button
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      decoration: InputDecoration(
                        hintText: s.searchHint,
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear_rounded),
                              onPressed: () {
                                _searchController.clear();
                                if (_localOnly) {
                                  _scheduleLocalSearch('');
                                } else {
                                  ref.read(searchProvider.notifier).search('');
                                }
                                setState(() {});
                              },
                            )
                          : null,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                        filled: true,
                        fillColor: context.tokens.surfaceRaised,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                      onSubmitted: (val) {
                        if (val.trim().isNotEmpty) {
                          ref.read(searchHistoryProvider.notifier).addQuery(val);
                        }
                      },
                      onChanged: (val) {
                        setState(() {});
                        if (_localOnly) {
                          _scheduleLocalSearch(val);
                        } else {
                          ref.read(searchProvider.notifier).search(val);
                        }
                      },
                    ),
                  ),
                const SizedBox(width: 8),
                // Filter Modal Opener Button
                Badge(
                  isLabelVisible: activeCount > 0,
                  label: Text('$activeCount', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                  backgroundColor: context.tokens.accent,
                  textColor: context.tokens.onAccent,
                  child: IconButton.filledTonal(
                    style: IconButton.styleFrom(
                      backgroundColor: activeCount > 0
                        ? context.tokens.accent.withValues(alpha: 0.3)
                        : context.tokens.surfaceRaised,
                      foregroundColor: activeCount > 0 ? context.tokens.textStrong : context.tokens.textPrimary,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: activeCount > 0 ? context.tokens.accent : context.tokens.borderStrong,
                        ),
                      ),
                      padding: const EdgeInsets.all(12),
                    ),
                    tooltip: s.advancedFilters,
                    icon: const Icon(Icons.tune_rounded, size: 20),
                    onPressed: () => _showFilterBottomSheet(context, isRu),
                  ),
                ),
              ],
            ),
          ),

          // Search History Chips (visible when search bar has no text)
          Builder(
            builder: (context) {
              final history = ref.watch(searchHistoryProvider);
              if (history.isEmpty || _searchController.text.isNotEmpty) {
                return const SizedBox.shrink();
              }
              return Container(
                height: 34,
                margin: const EdgeInsets.only(bottom: 6),
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: Icon(Icons.history_rounded, size: 16, color: context.tokens.accent),
                    ),
                    ...history.map((h) => Container(
                      margin: const EdgeInsets.only(right: 6),
                      child: InputChip(
                        label: Text(h, style: TextStyle(fontSize: 11, color: context.tokens.textPrimary)),
                        backgroundColor: context.tokens.surfaceRaised,
                        side: BorderSide(color: context.tokens.borderStrong),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          _searchController.text = h;
                          ref.read(searchProvider.notifier).search(h);
                          ref.read(searchHistoryProvider.notifier).addQuery(h);
                          setState(() {});
                        },
                        onDeleted: () => ref.read(searchHistoryProvider.notifier).removeQuery(h),
                        deleteIconColor: context.tokens.textSecondary,
                      ),
                    )),
                    IconButton(
                      icon: Icon(Icons.delete_sweep_rounded, size: 16, color: context.tokens.textSecondary),
                      tooltip: s.clearHistory,
                      onPressed: () => ref.read(searchHistoryProvider.notifier).clearAll(),
                    ),
                  ],
                ),
              );
            },
          ),

          // Horizontal Sort and Quick Type Filter Bar (shown when not searching by text)
          if (_searchController.text.isEmpty) ...[
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      selected: _localOnly,
                      showCheckmark: false,
                      avatar: Icon(
                        Icons.offline_pin_rounded,
                        size: 15,
                        color: _localOnly ? context.tokens.onAccent : context.tokens.accent,
                      ),
                      label: Text(
                        s.offlineSearch,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: _localOnly ? FontWeight.bold : FontWeight.normal,
                          color: _localOnly ? context.tokens.onAccent : context.tokens.textPrimary,
                        ),
                      ),
                      selectedColor: context.tokens.accent,
                      backgroundColor: context.tokens.surfaceRaised,
                      side: BorderSide(
                        color: _localOnly ? context.tokens.accent : context.tokens.borderStrong,
                      ),
                      visualDensity: VisualDensity.compact,
                      onSelected: _toggleLocalOnly,
                    ),
                  ),
                  // Sort Dropdown Menu
                  PopupMenuButton<String>(
                    initialValue: filter.sortBy,
                    tooltip: s.sort,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    color: context.tokens.surfaceRaised,
                    onSelected: (val) {
                      ref.read(searchProvider.notifier).updateFilter(filter.copyWith(sortBy: val));
                    },
                    itemBuilder: (ctx) => _sortIds.map((id) {
                      final isSel = filter.sortBy == id;
                      return PopupMenuItem<String>(
                        value: id,
                        child: Row(
                          children: [
                            Icon(
                              isSel ? Icons.check_circle_rounded : Icons.circle_outlined,
                              size: 16,
                              color: isSel ? context.tokens.accent : context.tokens.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _sortLabel(id, s),
                              style: TextStyle(
                                color: isSel ? context.tokens.textStrong : context.tokens.textPrimary,
                                fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: context.tokens.border,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: context.tokens.accent.withValues(alpha: 0.6)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.sort_rounded, size: 16, color: context.tokens.textPrimary),
                          const SizedBox(width: 6),
                          Text(
                            _sortLabel(filter.sortBy, s),
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                          ),
                          Icon(Icons.arrow_drop_down_rounded, size: 18, color: context.tokens.textPrimary),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),

                  // Quick Type Chips
                  ..._typeOptions.map((tid) {
                    final isSelected = (tid == null && filter.typeIds.isEmpty) || (tid != null && filter.typeIds.contains(tid));
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(_typeLabel(tid, s)),
                        selected: isSelected,
                        selectedColor: context.tokens.accent,
                        backgroundColor: context.tokens.surfaceRaised,
                        labelStyle: TextStyle(
                          fontSize: 12,
                          color: isSelected ? context.tokens.onAccent : context.tokens.textPrimary,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                        ),
                        side: BorderSide(
                          color: isSelected ? context.tokens.accent : context.tokens.borderStrong,
                        ),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        visualDensity: VisualDensity.compact,
                        showCheckmark: false,
                        onSelected: (_) {
                          List<int> newTypes;
                          if (tid == null) {
                            newTypes = [];
                          } else {
                            newTypes = [tid];
                          }
                          ref.read(searchProvider.notifier).updateFilter(filter.copyWith(typeIds: newTypes));
                        },
                      ),
                    );
                  }),

                  VerticalDivider(width: 12, indent: 6, endIndent: 6, color: context.tokens.borderStrong),

                  // Quick Status Chips
                  ..._statusOptions.map((sid) {
                    final isSelected = (sid == null && filter.statusIds.isEmpty) || (sid != null && filter.statusIds.contains(sid));
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(_statusLabel(sid, s)),
                        selected: isSelected,
                        selectedColor: context.tokens.accent,
                        backgroundColor: context.tokens.surfaceRaised,
                        labelStyle: TextStyle(
                          fontSize: 12,
                          color: isSelected ? context.tokens.onAccent : context.tokens.textPrimary,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                        ),
                        side: BorderSide(
                          color: isSelected ? context.tokens.accent : context.tokens.borderStrong,
                        ),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        visualDensity: VisualDensity.compact,
                        showCheckmark: false,
                        onSelected: (_) {
                          List<int> newStatuses;
                          if (sid == null) {
                            newStatuses = [];
                          } else {
                            newStatuses = [sid];
                          }
                          ref.read(searchProvider.notifier).updateFilter(filter.copyWith(statusIds: newStatuses));
                        },
                      ),
                    );
                  }),
                ],
              ),
            ),
            const SizedBox(height: 6),
          ],

          // Results Grid
          Expanded(
            child: effectiveState.when(
              data: (catalog) {
                final items = catalog.items;
                if (items.isEmpty) {
                  final hasQuery = _searchController.text.trim().isNotEmpty;
                  final String actionLabel;
                  final IconData actionIcon;
                  final VoidCallback onAction;
                  if (activeCount > 0) {
                    actionLabel = s.resetFilters;
                    actionIcon = Icons.clear_all_rounded;
                    onAction = () {
                      _searchController.clear();
                      ref.read(searchProvider.notifier).resetFilters();
                      setState(() {});
                    };
                  } else if (hasQuery) {
                    actionLabel = s.clearSearch;
                    actionIcon = Icons.clear_rounded;
                    onAction = () {
                      _searchController.clear();
                      if (_localOnly) {
                        _scheduleLocalSearch('');
                      } else {
                        ref.read(searchProvider.notifier).search('');
                      }
                      setState(() {});
                    };
                  } else if (_localOnly) {
                    actionLabel = s.searchCatalog;
                    actionIcon = Icons.explore_rounded;
                    onAction = () => _toggleLocalOnly(false);
                  } else {
                    actionLabel = s.retry;
                    actionIcon = Icons.refresh_rounded;
                    onAction = () => ref.read(searchProvider.notifier).loadCatalog();
                  }
                  return EmptyState(
                    icon: Icons.search_off_rounded,
                    title: s.emptyTitle,
                    message: s.emptySubtitle,
                    actionLabel: actionLabel,
                    actionIcon: actionIcon,
                    onAction: onAction,
                  );
                }

                return LayoutBuilder(
                  builder: (context, constraints) {
                    final crossAxisCount = (constraints.maxWidth / 160).floor().clamp(2, 6);
                    final showLoader = catalog.hasMore;
                    final grid = GridView.builder(
                      controller: _catalogScrollController,
                      padding: EdgeInsets.all(isDesktopPlatform ? 24 : 12),
                      physics: const AlwaysScrollableScrollPhysics(),
                      gridDelegate: isDesktopPlatform
                          ? DesktopLayout.tileDelegate(
                              maxTileWidth: 196,
                              gap: 16,
                              aspectRatio: 0.65,
                            )
                          : SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: crossAxisCount,
                              childAspectRatio: 0.65,
                              crossAxisSpacing: 10,
                              mainAxisSpacing: 10,
                            ),
                      itemCount: items.length + (showLoader ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index >= items.length) {
                          if (!catalog.isLoadingMore) {
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              ref.read(searchProvider.notifier).loadMore();
                            });
                          }
                          return const Center(
                            child: SizedBox(
                              width: 26,
                              height: 26,
                              child: CircularProgressIndicator(strokeWidth: 2.5),
                            ),
                          );
                        }
                        // Prefetch the next page slightly before the grid bottom.
                        if (!catalog.isLoadingMore &&
                            catalog.hasMore &&
                            index >= items.length - 4) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            ref.read(searchProvider.notifier).loadMore();
                          });
                        }
                        final manga = items[index];
                        return MangaCard(
                          manga: manga,
                          // Local results come from the title/author index, so
                          // showing the matched tokens explains the hit.
                          highlightQuery: _localOnly ? _localQuery : null,
                          onTap: () => context.push('/manga/${manga.slugUrl}'),
                        );
                      },
                    );
                    return RefreshIndicator(
                      onRefresh: () =>
                          ref.read(searchProvider.notifier).loadCatalog(),
                      child: isDesktopPlatform
                          ? Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: DesktopLayout.pageMaxWidth,
                                ),
                                child: grid,
                              ),
                            )
                          : grid,
                    );
                  },
                );
              },
              loading: () => const SkeletonMangaGrid(),
              error: (err, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.error_outline_rounded, size: 48, color: context.tokens.error),
                      const SizedBox(height: 12),
                      Text(s.loadingError('$err'), textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        onPressed: () => ref.read(searchProvider.notifier).loadCatalog(),
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(s.retry),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ] else ...[
            // Collections Tab View
            Expanded(
              child: _isLoadingCollections
                ? const Center(child: CircularProgressIndicator())
                : _collectionsError != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.error_outline_rounded, size: 48, color: context.tokens.error),
                            const SizedBox(height: 12),
                            Text(s.collectionsError('$_collectionsError'), textAlign: TextAlign.center),
                            const SizedBox(height: 16),
                            ElevatedButton.icon(
                              onPressed: () => _loadCollections(refresh: true),
                              icon: const Icon(Icons.refresh_rounded),
                              label: Text(s.retry),
                            ),
                          ],
                        ),
                      ),
                    )
                  : _collections.isEmpty
                    ? EmptyState(
                        icon: Icons.collections_bookmark_outlined,
                        title: s.noCollections,
                        message: s.noCollectionsSubtitle,
                        actionLabel: s.retry,
                        actionIcon: Icons.refresh_rounded,
                        onAction: () => _loadCollections(refresh: true),
                      )
                    : RefreshIndicator(
                        onRefresh: () => _loadCollections(refresh: true),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final crossAxisCount = constraints.maxWidth > 700 ? 3 : (constraints.maxWidth > 400 ? 2 : 1);
                            return GridView.builder(
                              controller: _collectionsScrollController,
                              padding: const EdgeInsets.all(12),
                              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: crossAxisCount,
                                childAspectRatio: 1.35,
                                crossAxisSpacing: 10,
                                mainAxisSpacing: 10,
                              ),
                              itemCount: _collections.length,
                              itemBuilder: (context, index) {
                                return CollectionCard(collection: _collections[index]);
                              },
                            );
                          },
                        ),
                      ),
            ),
          ],
        ],
      ),
    );
  }

  void _showPasteLinkDialog(BuildContext context, bool isRu) {
    final s = SearchStrings(isRu);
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

  Future<void> _showFilterBottomSheet(BuildContext context, bool isRu) async {
    final currentFilter = ref.read(catalogFilterProvider);
    final constantsAsync = ref.read(mangaConstantsProvider);

    final content = _FilterBottomSheetContent(
      initialFilter: currentFilter,
      constantsAsync: constantsAsync,
      isRu: isRu,
      isDialog: isDesktopPlatform,
      onApply: (newFilter) {
        ref.read(searchProvider.notifier).updateFilter(newFilter);
      },
    );

    if (isDesktopPlatform) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          backgroundColor: context.tokens.surfaceBase,
          insetPadding: const EdgeInsets.all(24),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusXl),
            side: BorderSide(color: context.tokens.borderStrong),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760, maxHeight: 780),
            child: content,
          ),
        ),
      );
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.tokens.surfaceBase,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => content,
    );
  }
}

class _FilterBottomSheetContent extends StatefulWidget {
  final CatalogFilter initialFilter;
  final AsyncValue<MangaConstants> constantsAsync;
  final bool isRu;
  final bool isDialog;
  final ValueChanged<CatalogFilter> onApply;

  const _FilterBottomSheetContent({
    required this.initialFilter,
    required this.constantsAsync,
    required this.isRu,
    required this.isDialog,
    required this.onApply,
  });

  @override
  State<_FilterBottomSheetContent> createState() => _FilterBottomSheetContentState();
}

class _FilterBottomSheetContentState extends State<_FilterBottomSheetContent> {
  late String _sortBy;
  late List<int> _typeIds;
  late List<int> _statusIds;
  late List<int> _genreIds;
  late List<int> _excludedGenreIds;
  late List<int> _tagIds;
  late List<int> _excludedTagIds;
  late List<int> _ageIds;
  late List<int> _formatIds;
  late List<int> _scanlateIds;

  String _genreSearch = '';
  String _tagSearch = '';

  @override
  void initState() {
    super.initState();
    _sortBy = widget.initialFilter.sortBy;
    _typeIds = List.from(widget.initialFilter.typeIds);
    _statusIds = List.from(widget.initialFilter.statusIds);
    _genreIds = List.from(widget.initialFilter.genreIds);
    _excludedGenreIds = List.from(widget.initialFilter.excludedGenreIds);
    _tagIds = List.from(widget.initialFilter.tagIds);
    _excludedTagIds = List.from(widget.initialFilter.excludedTagIds);
    _ageIds = List.from(widget.initialFilter.ageIds);
    _formatIds = List.from(widget.initialFilter.formatIds);
    _scanlateIds = List.from(widget.initialFilter.scanlateIds);
  }

  void _toggleId(List<int> list, int id) {
    setState(() {
      if (list.contains(id)) {
        list.remove(id);
      } else {
        list.add(id);
      }
    });
  }

  void _resetAll() {
    setState(() {
      _sortBy = 'views';
      _typeIds.clear();
      _statusIds.clear();
      _genreIds.clear();
      _excludedGenreIds.clear();
      _tagIds.clear();
      _excludedTagIds.clear();
      _ageIds.clear();
      _formatIds.clear();
      _scanlateIds.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = SearchStrings(widget.isRu);

    return DraggableScrollableSheet(
      initialChildSize: widget.isDialog ? 1.0 : 0.85,
      minChildSize: widget.isDialog ? 0.9 : 0.5,
      maxChildSize: widget.isDialog ? 1.0 : 0.95,
      expand: false,
      builder: (context, scrollController) {
        return Column(
          children: [
            // Handle bar
            if (!widget.isDialog)
              Container(
                margin: const EdgeInsets.symmetric(vertical: 8),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: context.tokens.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            // Header
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    s.advancedFiltersTitle,
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton.icon(
                        onPressed: _resetAll,
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: Text(s.reset),
                      ),
                      if (widget.isDialog)
                        IconButton(
                          tooltip: MaterialLocalizations.of(context)
                              .closeButtonTooltip,
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: context.tokens.textSecondary,
                          ),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: context.tokens.border),

            // Content List
            Expanded(
              child: ListView(
                controller: scrollController,
                padding: const EdgeInsets.all(16),
                children: [
                  // 1. Sort Options
                  _buildSectionTitle(s.sortBy),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _buildRadioChip('views', s.sortByPopularity),
                      _buildRadioChip('rate_avg', s.sortByRating),
                      _buildRadioChip('created_at', s.sortNewest),
                      _buildRadioChip('chap_count', s.sortChapters),
                      _buildRadioChip('releaseDate', s.sortReleaseYear),
                      _buildRadioChip('name', s.sortByAlphabetical),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // 2. Types & Formats
                  widget.constantsAsync.when(
                    data: (constants) {
                      final filteredGenres = constants.genres.where((g) {
                        if (_genreSearch.isEmpty) return true;
                        return g.name.toLowerCase().contains(_genreSearch.toLowerCase());
                      }).toList();

                      final filteredTags = constants.tags.where((t) {
                        if (_tagSearch.isEmpty) return true;
                        return t.name.toLowerCase().contains(_tagSearch.toLowerCase());
                      }).toList();

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Types
                          if (constants.types.isNotEmpty) ...[
                            _buildSectionTitle(s.mangaType),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: constants.types.map((t) => _buildFilterChip(t.name, _typeIds.contains(t.id), () => _toggleId(_typeIds, t.id))).toList(),
                            ),
                            const SizedBox(height: 20),
                          ],

                          // Statuses
                          if (constants.statuses.isNotEmpty) ...[
                            _buildSectionTitle(s.titleStatus),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: constants.statuses.map((s) => _buildFilterChip(s.name, _statusIds.contains(s.id), () => _toggleId(_statusIds, s.id))).toList(),
                            ),
                            const SizedBox(height: 20),
                          ],

                          // Scanlate Statuses
                          if (constants.scanlateStatuses.isNotEmpty) ...[
                            _buildSectionTitle(s.translationStatus),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: constants.scanlateStatuses.map((s) => _buildFilterChip(s.name, _scanlateIds.contains(s.id), () => _toggleId(_scanlateIds, s.id))).toList(),
                            ),
                            const SizedBox(height: 20),
                          ],

                          // Age Restrictions
                          if (constants.ageRestrictions.isNotEmpty) ...[
                            _buildSectionTitle(s.ageRating),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: constants.ageRestrictions.map((a) => _buildFilterChip(a.name, _ageIds.contains(a.id), () => _toggleId(_ageIds, a.id))).toList(),
                            ),
                            const SizedBox(height: 20),
                          ],

                          // Formats
                          if (constants.formats.isNotEmpty) ...[
                            _buildSectionTitle(s.releaseFormat),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: constants.formats.map((f) => _buildFilterChip(f.name, _formatIds.contains(f.id), () => _toggleId(_formatIds, f.id))).toList(),
                            ),
                            const SizedBox(height: 20),
                          ],

                          // Genres with search
                          _buildSectionTitle(s.includeGenres('${_genreIds.length}')),
                          TextField(
                            decoration: InputDecoration(
                              hintText: s.searchGenresHint,
                              prefixIcon: const Icon(Icons.search_rounded, size: 16),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                              filled: true,
                              fillColor: context.tokens.surfaceRaised,
                            ),
                            onChanged: (v) => setState(() => _genreSearch = v),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: filteredGenres.map((g) => _buildFilterChip(g.name, _genreIds.contains(g.id), () {
                              _excludedGenreIds.remove(g.id);
                              _toggleId(_genreIds, g.id);
                            })).toList(),
                          ),
                          const SizedBox(height: 16),

                          // Exclude Genres
                          _buildSectionTitle(s.excludeGenres('${_excludedGenreIds.length}')),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: filteredGenres.map((g) => _buildExcludeFilterChip(g.name, _excludedGenreIds.contains(g.id), () {
                              _genreIds.remove(g.id);
                              _toggleId(_excludedGenreIds, g.id);
                            })).toList(),
                          ),
                          const SizedBox(height: 20),

                          // Tags with search
                          _buildSectionTitle(s.tags('${_tagIds.length}')),
                          TextField(
                            decoration: InputDecoration(
                              hintText: s.searchTagsHint,
                              prefixIcon: const Icon(Icons.search_rounded, size: 16),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                              filled: true,
                              fillColor: context.tokens.surfaceRaised,
                            ),
                            onChanged: (v) => setState(() => _tagSearch = v),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: filteredTags.map((t) => _buildFilterChip(t.name, _tagIds.contains(t.id), () => _toggleId(_tagIds, t.id))).toList(),
                          ),
                        ],
                      );
                    },
                    loading: () => const Center(child: Padding(padding: EdgeInsets.all(20), child: CircularProgressIndicator())),
                    error: (e, _) => Text(s.filtersLoadFailed('$e'), style: TextStyle(color: context.tokens.error)),
                  ),
                ],
              ),
            ),

            // Bottom Action Bar
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: context.tokens.accent,
                    foregroundColor: context.tokens.onAccent,
                    minimumSize: const Size.fromHeight(46),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () {
                    final newFilter = CatalogFilter(
                      sortBy: _sortBy,
                      typeIds: _typeIds,
                      statusIds: _statusIds,
                      genreIds: _genreIds,
                      excludedGenreIds: _excludedGenreIds,
                      tagIds: _tagIds,
                      excludedTagIds: _excludedTagIds,
                      ageIds: _ageIds,
                      formatIds: _formatIds,
                      scanlateIds: _scanlateIds,
                    );
                    widget.onApply(newFilter);
                    Navigator.pop(context);
                  },
                  child: Text(
                    s.applyFilters,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: context.tokens.textPrimary),
      ),
    );
  }

  Widget _buildRadioChip(String id, String label) {
    final isSelected = _sortBy == id;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      selectedColor: context.tokens.accent,
      backgroundColor: context.tokens.surfaceRaised,
      labelStyle: TextStyle(
        fontSize: 12,
        color: isSelected ? context.tokens.onAccent : context.tokens.textPrimary,
        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
      ),
      side: BorderSide(
        color: isSelected ? context.tokens.accent : context.tokens.borderStrong,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      showCheckmark: false,
      onSelected: (_) => setState(() => _sortBy = id),
    );
  }

  Widget _buildFilterChip(String label, bool isSelected, VoidCallback onTap) {
    return FilterChip(
      label: Text(label),
      selected: isSelected,
      selectedColor: context.tokens.accent,
      backgroundColor: context.tokens.surfaceRaised,
      labelStyle: TextStyle(
        fontSize: 11,
        color: isSelected ? context.tokens.onAccent : context.tokens.textPrimary,
        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
      ),
      side: BorderSide(
        color: isSelected ? context.tokens.accent : context.tokens.borderStrong,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      showCheckmark: false,
      onSelected: (_) => onTap(),
    );
  }

  Widget _buildExcludeFilterChip(String label, bool isExcluded, VoidCallback onTap) {
    return FilterChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          decoration: isExcluded ? TextDecoration.lineThrough : null,
          color: isExcluded ? context.tokens.error : context.tokens.textPrimary,
          fontWeight: isExcluded ? FontWeight.bold : FontWeight.normal,
        ),
      ),
      selected: isExcluded,
      selectedColor: context.tokens.error.withValues(alpha: 0.2),
      backgroundColor: context.tokens.surfaceRaised,
      side: BorderSide(
        color: isExcluded ? context.tokens.error : context.tokens.borderStrong,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      showCheckmark: false,
      onSelected: (_) => onTap(),
    );
  }
}
