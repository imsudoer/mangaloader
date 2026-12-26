import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/l10n/app_strings.dart';
import 'package:mangaloader/l10n/strings/library_strings.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/providers/continue_reading_provider.dart';
import 'package:mangaloader/providers/streak_provider.dart';
import 'package:mangaloader/providers/custom_lists_provider.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/services/chapter_tracker_service.dart';
import 'package:mangaloader/services/local_file_shelf.dart';
import 'package:mangaloader/services/mangalib_sync_service.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:mangaloader/utils/plural.dart';
import 'package:mangaloader/utils/library_filter.dart';
import 'package:mangaloader/utils/tab_reselect.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/desktop/desktop_widgets.dart';
import 'package:mangaloader/l10n/strings/desktop_strings.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/widgets/skeleton.dart';
import 'package:mangaloader/widgets/glass_scrollbar.dart';
import 'package:mangaloader/widgets/empty_state.dart';
import 'package:mangaloader/widgets/error_placeholder.dart';
import 'package:mangaloader/widgets/shell_back_scope.dart';

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key, this.reselect});

  final TabReselectSignal? reselect;

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _CachedLibraryFilter {
  const _CachedLibraryFilter({
    required this.allEntries,
    required this.query,
    required this.tagIndex,
    required this.activeTags,
    required this.updateMarks,
    required this.onlyWithNew,
    required this.sortMode,
    required this.result,
  });

  final List<LibraryEntry> allEntries;
  final String query;
  final LibraryTagIndex tagIndex;
  final Set<String> activeTags;
  final Map<int, MangaUpdateMark> updateMarks;
  final bool onlyWithNew;
  final LibrarySortMode sortMode;
  final List<LibraryEntry> result;

  bool matches({
    required List<LibraryEntry> allEntries,
    required String query,
    required LibraryTagIndex tagIndex,
    required Set<String> activeTags,
    required Map<int, MangaUpdateMark> updateMarks,
    required bool onlyWithNew,
    required LibrarySortMode sortMode,
  }) {
    return identical(this.allEntries, allEntries) &&
        this.query == query &&
        identical(this.tagIndex, tagIndex) &&
        setEquals(this.activeTags, activeTags) &&
        identical(this.updateMarks, updateMarks) &&
        this.onlyWithNew == onlyWithNew &&
        this.sortMode == sortMode;
  }
}

class _LibraryPageState extends ConsumerState<LibraryPage>
    with SingleTickerProviderStateMixin, ShellBackHandler {
  late TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  final List<ScrollController> _tabScrollControllers = List.generate(
    _categoryTabs.length,
    (_) => ScrollController(),
  );
  final Map<ListType?, _CachedLibraryFilter> _filterCache = {};
  bool _isSearchOpen = false;
  String _appliedQuery = '';
  Timer? _searchDebounce;
  LibrarySortMode _sortMode = LibrarySortMode.recent;
  final Set<String> _selectedTags = {};
  bool _onlyWithNew = false;
  bool _isCheckingUpdates = false;
  bool _isSyncingWithMangaLib = false;

  bool _selectionMode = false;
  final Set<int> _selectedMangaIds = {};

  Future<void> _syncWithMangaLib(bool isRu) async {
    if (_isSyncingWithMangaLib) return;
    final s = LibraryStrings(isRu);
    final profile = ref.read(currentUserProfileProvider);
    if (profile == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.signInToSync),
          action: SnackBarAction(
            label: s.signIn,
            onPressed: () => context.push('/login'),
          ),
        ),
      );
      return;
    }

    setState(() => _isSyncingWithMangaLib = true);
    try {
      final result = await runMangaLibBookmarkSync(
        context: context,
        userId: profile.id.toInt(),
        isRu: isRu,
      );
      if (!mounted) return;
      if (result.cancelled) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.syncCancelled)),
        );
        return;
      }
      if (result.error != null) {
        debugPrint('MangaLib sync failed: ${result.error}');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.syncFailed),
            action: SnackBarAction(
              label: s.retry,
              onPressed: () {
                if (mounted) _syncWithMangaLib(isRu);
              },
            ),
          ),
        );
        return;
      }

      await ref.read(libraryProvider.notifier).loadAll();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.titlesSynced('${result.imported}')),
            backgroundColor: Colors.green.shade800,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSyncingWithMangaLib = false);
    }
  }

  Future<void> _checkUpdates(bool isRu) async {
    if (_isCheckingUpdates) return;
    final s = LibraryStrings(isRu);
    if (ChapterTrackerService.isChecking) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.updatesCheckInProgress)),
      );
      return;
    }

    setState(() => _isCheckingUpdates = true);
    try {
      final updates = await ChapterTrackerService.checkLibraryUpdates(ref);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            updates.isEmpty
                ? s.noNewChapters
                : s.updatesFound('${updates.length}'),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.checkUpdatesFailed('$e'))),
        );
      }
    } finally {
      if (mounted) setState(() => _isCheckingUpdates = false);
    }
  }

  static const List<({ListType? type, IconData icon, Color? color})> _categoryTabs = [
    (type: ListType.reading, icon: Icons.auto_stories_rounded, color: Color(0xFF64B5F6)),
    (type: ListType.planToRead, icon: Icons.bookmark_rounded, color: Color(0xFFFFB74D)),
    (type: ListType.completed, icon: Icons.check_circle_rounded, color: Color(0xFF81C784)),
    (type: ListType.favorites, icon: Icons.favorite_rounded, color: Color(0xFFF06292)),
    (type: ListType.onHold, icon: Icons.pause_circle_outline_rounded, color: Colors.grey),
    (type: ListType.dropped, icon: Icons.delete_outline_rounded, color: Colors.redAccent),
    (type: null, icon: Icons.grid_view_rounded, color: null),
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _categoryTabs.length, vsync: this);
    widget.reselect?.addListener(_onReselect);
  }

  @override
  void didUpdateWidget(covariant LibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.reselect, oldWidget.reselect)) {
      oldWidget.reselect?.removeListener(_onReselect);
      widget.reselect?.addListener(_onReselect);
    }
  }

  @override
  void dispose() {
    widget.reselect?.removeListener(_onReselect);
    _searchDebounce?.cancel();
    _tabController.dispose();
    _searchController.dispose();
    for (final controller in _tabScrollControllers) {
      controller.dispose();
    }
    super.dispose();
  }

  void _onReselect() {
    final controller = _tabScrollControllers[_tabController.index];
    unawaited(reselectOrRefresh(controller, _refreshLibrary));
  }

  Future<void> _refreshLibrary() async {
    await ref.read(libraryProvider.notifier).loadAll();
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      if (_appliedQuery.isNotEmpty) setState(() => _appliedQuery = '');
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      final next = _searchController.text.trim();
      if (next != _appliedQuery) setState(() => _appliedQuery = next);
    });
  }

  void _resetFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _appliedQuery = '';
      _selectedTags.clear();
      _onlyWithNew = false;
    });
  }

  List<LibraryEntry> _filteredFor({
    required List<LibraryEntry> allEntries,
    required ListType? filterType,
    required String query,
    required LibraryTagIndex tagIndex,
    required Set<String> activeTags,
    required Map<int, MangaUpdateMark> updateMarks,
    required bool onlyWithNew,
  }) {
    final cached = _filterCache[filterType];
    if (cached != null &&
        cached.matches(
          allEntries: allEntries,
          query: query,
          tagIndex: tagIndex,
          activeTags: activeTags,
          updateMarks: updateMarks,
          onlyWithNew: onlyWithNew,
          sortMode: _sortMode,
        )) {
      return cached.result;
    }
    final result = filterAndSortLibrary(
      allEntries: allEntries,
      filterType: filterType,
      query: query,
      tagIndex: tagIndex,
      activeTags: activeTags,
      updateMarks: updateMarks,
      onlyWithNew: onlyWithNew,
      sortMode: _sortMode,
    );
    _filterCache[filterType] = _CachedLibraryFilter(
      allEntries: allEntries,
      query: query,
      tagIndex: tagIndex,
      activeTags: Set<String>.of(activeTags),
      updateMarks: updateMarks,
      onlyWithNew: onlyWithNew,
      sortMode: _sortMode,
      result: result,
    );
    return result;
  }

  Future<void> _exportBackup(bool isRu) async {
    final s = LibraryStrings(isRu);
    try {
      final jsonStr = await rust_storage.exportBackupJson();
      final tempDir = await getTemporaryDirectory();
      final now = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
      final file = File('${tempDir.path}/mangaloader_backup_$now.json');
      await file.writeAsString(jsonStr);

      if (mounted) {
        await SharePlus.instance.share(ShareParams(
          text: s.backupShareText,
          files: [XFile(file.path)],
        ));
      }
    } catch (e) {
      debugPrint('Backup export failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.exportFailed)),
        );
      }
    }
  }

  Future<void> _importBackup(bool isRu) async {
    final s = LibraryStrings(isRu);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (result != null && result.files.single.path != null) {
        final file = File(result.files.single.path!);
        final content = await file.readAsString();
        final success = await rust_storage.importBackupJson(jsonContent: content);
        if (success) {
          await ref.read(libraryProvider.notifier).loadAll();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(s.backupRestored)),
            );
          }
        }
      }
    } catch (e) {
      debugPrint('Backup restore failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.restoreFailed)),
        );
      }
    }
  }

  Future<void> _exportMalXml(bool isRu) async {
    final s = LibraryStrings(isRu);
    try {
      final xmlStr = await rust_storage.exportMalXml();
      final tempDir = await getTemporaryDirectory();
      final now = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
      final file = File('${tempDir.path}/mal_export_$now.xml');
      await file.writeAsString(xmlStr);

      if (mounted) {
        await SharePlus.instance.share(ShareParams(
          text: s.malExportShareText,
          files: [XFile(file.path)],
        ));
      }
    } catch (e) {
      debugPrint('MAL export failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.malExportFailed)),
        );
      }
    }
  }

  Future<void> _importMalXml(bool isRu) async {
    final s = LibraryStrings(isRu);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xml'],
      );
      if (result != null && result.files.single.path != null) {
        final file = File(result.files.single.path!);
        final content = await file.readAsString();
        final res = await rust_storage.importMalXml(xmlContent: content);
        await ref.read(libraryProvider.notifier).loadAll();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                s.malImportDone(
                  '${res.importedCount}',
                  '${res.updatedCount}',
                ),
              ),
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('MAL import failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.malImportFailed)),
        );
      }
    }
  }

  Future<void> _openLocalFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['cbz', 'zip'],
    );
    final path = result != null && result.files.isNotEmpty
        ? result.files.first.path
        : null;
    if (path == null) return;
    try {
      final file = await LocalFileShelf.registerOpen(path);
      if (mounted) {
        context.push(LocalFileShelf.routeFor(file));
      }
    } catch (error) {
      debugPrint('Unable to open local archive $path: $error');
    }
  }

  void _showCreateListDialog(bool isRu) {
    final s = LibraryStrings(isRu);
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tokens.surfaceCard,
        title: Text(s.newList),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            hintText: s.listNameHint,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: context.tokens.accent),
            onPressed: () async {
              final name = controller.text.trim();
              if (name.isNotEmpty) {
                await ref.read(customListsProvider.notifier).createList(name);
                if (ctx.mounted) Navigator.pop(ctx);
              }
            },
            child: Text(s.create),
          ),
        ],
      ),
    );
  }

  @override
  String get shellBackRoute => '/library';

  @override
  bool handleShellBack() {
    if (_selectionMode) {
      _exitSelectionMode();
      return true;
    }
    if (_tabController.index < _tabScrollControllers.length) {
      return scrollToTopIfNeeded(_tabScrollControllers[_tabController.index]);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return _buildScaffold(context);
  }

  Widget _buildScaffold(BuildContext context) {
    final libState = ref.watch(libraryProvider);
    final isRu = Localizations.localeOf(context).languageCode == 'ru';
    final s = LibraryStrings.of(context);
    final allEntries = libState.valueOrNull ?? const <LibraryEntry>[];
    final tagIndex =
        ref.watch(libraryTagsProvider).valueOrNull ?? LibraryTagIndex.empty;
    final activeTags = tagIndex.tags.isEmpty
        ? const <String>{}
        : _selectedTags.where(tagIndex.tags.contains).toSet();
    final updateMarks = ref.watch(libraryUpdateMarksProvider).valueOrNull ??
        const <int, MangaUpdateMark>{};
    final compact = ref.watch(libraryCompactProvider);
    final viewMode = ref.watch(libraryViewModeProvider);
    final showProgress = ref.watch(libraryShowProgressProvider);
    final showUnread = ref.watch(libraryShowUnreadProvider);
    final showTags = ref.watch(libraryShowTagsProvider);
    final showListType = ref.watch(libraryShowListTypeProvider);
    final continueIds = (ref.watch(continueReadingProvider).valueOrNull ??
            const <ContinueReadingItem>[])
        .map((item) => item.mangaId.toInt())
        .toSet();
    final selectedEntries =
        allEntries.where((e) => _selectedMangaIds.contains(e.mangaId.toInt())).toList();
    final downloadedIds =
        ref.watch(downloadedMangaIdsProvider).valueOrNull ?? const <int>{};
    final hasSelectedDownloads = selectedEntries
        .any((entry) => downloadedIds.contains(entry.mangaId.toInt()));

    if (isDesktopPlatform) {
      ref.listen<int>(desktopRefreshProvider, (_, __) {
        ref.read(libraryProvider.notifier).loadAll();
      });
    }

    return Scaffold(
      appBar: AppBar(
        leading: _selectionMode
          ? IconButton(
              icon: const Icon(Icons.close_rounded),
              tooltip: s.exitSelection,
              onPressed: _exitSelectionMode,
            )
          : null,
        title: _selectionMode
          ? Text(
              s.selectedCount('${_selectedMangaIds.length}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            )
          : _isSearchOpen
          ? TextField(
              controller: _searchController,
              autofocus: true,
              decoration: InputDecoration(
                hintText: s.searchHint,
                border: InputBorder.none,
                hintStyle: TextStyle(color: context.tokens.textSecondary),
              ),
              style: TextStyle(color: context.tokens.textStrong),
              onChanged: _onSearchChanged,
            )
          : Text(
              s.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        actions: _selectionMode
          ? _buildSelectionActions(isRu, selectedEntries, hasSelectedDownloads)
          : [
          IconButton(
            icon: Icon(_isSearchOpen ? Icons.close_rounded : Icons.search_rounded),
            tooltip: s.search,
            onPressed: () {
              _searchDebounce?.cancel();
              setState(() {
                _isSearchOpen = !_isSearchOpen;
                if (!_isSearchOpen) {
                  _searchController.clear();
                  _appliedQuery = '';
                }
              });
            },
          ),
          IconButton(
            icon: const Icon(Icons.tune_rounded),
            tooltip: s.customizeView,
            onPressed: () => _showViewCustomizer(isRu),
          ),
          PopupMenuButton<LibrarySortMode>(
            icon: const Icon(Icons.sort_rounded),
            tooltip: s.sort,
            color: context.tokens.surfaceRaised,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            onSelected: (mode) => setState(() => _sortMode = mode),
            itemBuilder: (ctx) => [
              PopupMenuItem(
                value: LibrarySortMode.recent,
                child: Row(
                  children: [
                    Icon(
                      _sortMode == LibrarySortMode.recent ? Icons.check_rounded : Icons.access_time_rounded,
                      size: 18,
                      color: _sortMode == LibrarySortMode.recent ? context.tokens.accent : context.tokens.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Text(s.sortDateAdded),
                  ],
                ),
              ),
              PopupMenuItem(
                value: LibrarySortMode.title,
                child: Row(
                  children: [
                    Icon(
                      _sortMode == LibrarySortMode.title ? Icons.check_rounded : Icons.sort_by_alpha_rounded,
                      size: 18,
                      color: _sortMode == LibrarySortMode.title ? context.tokens.accent : context.tokens.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Text(s.sortTitle),
                  ],
                ),
              ),
              PopupMenuItem(
                value: LibrarySortMode.rating,
                child: Row(
                  children: [
                    Icon(
                      _sortMode == LibrarySortMode.rating ? Icons.check_rounded : Icons.star_rounded,
                      size: 18,
                      color: _sortMode == LibrarySortMode.rating ? context.tokens.accent : context.tokens.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Text(s.sortRating),
                  ],
                ),
              ),
              PopupMenuItem(
                value: LibrarySortMode.progress,
                child: Row(
                  children: [
                    Icon(
                      _sortMode == LibrarySortMode.progress ? Icons.check_rounded : Icons.percent_rounded,
                      size: 18,
                      color: _sortMode == LibrarySortMode.progress ? context.tokens.accent : context.tokens.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Text(s.sortProgress),
                  ],
                ),
              ),
              PopupMenuItem(
                value: LibrarySortMode.chapters,
                child: Row(
                  children: [
                    Icon(
                      _sortMode == LibrarySortMode.chapters ? Icons.check_rounded : Icons.numbers_rounded,
                      size: 18,
                      color: _sortMode == LibrarySortMode.chapters ? context.tokens.accent : context.tokens.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Text(s.sortChapters),
                  ],
                ),
              ),
            ],
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            tooltip: s.actions,
            color: context.tokens.surfaceRaised,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            onSelected: (action) {
              switch (action) {
                case 'check_updates':
                  _checkUpdates(isRu);
                case 'sync':
                  _syncWithMangaLib(isRu);
                case 'stats':
                  context.push('/statistics');
                case 'open_local':
                  _openLocalFile();
                case 'new_list':
                  _showCreateListDialog(isRu);
                case 'export':
                  _exportBackup(isRu);
                case 'import':
                  _importBackup(isRu);
                case 'export_mal':
                  _exportMalXml(isRu);
                case 'import_mal':
                  _importMalXml(isRu);
              }
            },
            itemBuilder: (ctx) => [
              PopupMenuItem(
                value: 'check_updates',
                enabled: !_isCheckingUpdates,
                child: Row(
                  children: [
                    if (_isCheckingUpdates)
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: context.tokens.accent,
                        ),
                      )
                    else
                      Icon(Icons.refresh_rounded, size: 18, color: context.tokens.accent),
                    const SizedBox(width: 8),
                    Text(s.checkUpdates),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'sync',
                enabled: !_isSyncingWithMangaLib,
                child: Row(
                  children: [
                    if (_isSyncingWithMangaLib)
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: context.tokens.accent,
                        ),
                      )
                    else
                      Icon(Icons.sync_rounded, size: 18, color: context.tokens.accent),
                    const SizedBox(width: 8),
                    Text(s.syncWithMangalib),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'stats',
                child: Row(
                  children: [
                    Icon(Icons.bar_chart_rounded, size: 18, color: context.tokens.accent),
                    const SizedBox(width: 8),
                    Text(s.readingStatistics),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'open_local',
                child: Row(
                  children: [
                    Icon(Icons.folder_open_rounded, size: 18, color: context.tokens.accent),
                    const SizedBox(width: 8),
                    Text(s.openLocalFile),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'new_list',
                child: Row(
                  children: [
                    Icon(Icons.add_circle_outline_rounded, size: 18, color: context.tokens.accent),
                    const SizedBox(width: 8),
                    Text(s.newList),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'export',
                child: Row(
                  children: [
                    Icon(Icons.backup_rounded, size: 18, color: context.tokens.accent),
                    const SizedBox(width: 8),
                    Text(s.exportBackup),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'import',
                child: Row(
                  children: [
                    Icon(Icons.restore_rounded, size: 18, color: context.tokens.accent),
                    const SizedBox(width: 8),
                    Text(s.importBackup),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'export_mal',
                child: Row(
                  children: [
                    const Icon(Icons.import_export_rounded, size: 18, color: Color(0xFF2E7D32)),
                    const SizedBox(width: 8),
                    Text(s.exportMal),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'import_mal',
                child: Row(
                  children: [
                    const Icon(Icons.download_for_offline_outlined, size: 18, color: Color(0xFF2E7D32)),
                    const SizedBox(width: 8),
                    Text(s.importMal),
                  ],
                ),
              ),
            ],
          ),
        ],
        bottom: _selectionMode
          ? null
          : TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          indicatorSize: TabBarIndicatorSize.tab,
          indicator: BoxDecoration(
            color: context.tokens.accent.withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: context.tokens.accent, width: 1),
          ),
          dividerColor: Colors.transparent,
          labelColor: context.tokens.textStrong,
          unselectedLabelColor: context.tokens.textSecondary,
          labelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
          unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.normal, fontSize: 13),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          tabs: _categoryTabs.map((tab) {
            final entries = libState.valueOrNull ?? const <LibraryEntry>[];
            final count = tab.type == null
              ? entries.length
              : entries.where((e) => e.listType == tab.type).length;
            final label = _categoryLabel(tab.type, s);
            return Tab(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(tab.icon, size: 16, color: tab.color),
                    const SizedBox(width: 6),
                    Text('$label ($count)'),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
      ),
      body: libState.when(
        data: (allEntries) {
          if (allEntries.isEmpty) {
            return EmptyState(
              icon: Icons.bookmarks_outlined,
              title: s.emptyTitle,
              message: s.emptySubtitle,
              actionLabel: s.browseCatalog,
              actionIcon: Icons.search_rounded,
              onAction: () => context.go('/search'),
            );
          }

          final content = TabBarView(
            controller: _tabController,
            children: _categoryTabs.asMap().entries.map((entry) {
              final tabIndex = entry.key;
              final tab = entry.value;
              final listType = tab.type;
              final scrollController = _tabScrollControllers[tabIndex];
              final filtered = _filteredFor(
                allEntries: allEntries,
                filterType: listType,
                query: _appliedQuery,
                tagIndex: tagIndex,
                activeTags: activeTags,
                updateMarks: updateMarks,
                onlyWithNew: _onlyWithNew,
              );

              if (filtered.isEmpty) {
                final hasActiveFilters = activeTags.isNotEmpty ||
                    _onlyWithNew ||
                    _appliedQuery.isNotEmpty;
                return EmptyState(
                  icon: Icons.filter_alt_off_outlined,
                  title: activeTags.isNotEmpty
                      ? s.emptyTagFilter
                      : (_onlyWithNew ? s.emptyNewChapters : s.emptyCategory),
                  message: s.emptyCategorySubtitle,
                  actionLabel: hasActiveFilters ? s.resetFilters : s.browseCatalog,
                  actionIcon: hasActiveFilters
                      ? Icons.filter_alt_off_outlined
                      : Icons.explore_rounded,
                  onAction: () {
                    if (hasActiveFilters) {
                      _resetFilters();
                    } else {
                      context.go('/search');
                    }
                  },
                );
              }

              return GlassScrollbar(
                controller: scrollController,
                child: RefreshIndicator(
                  onRefresh: _refreshLibrary,
                  child: viewMode == LibraryViewMode.list
                      ? _buildListView(
                          filtered,
                          isRu,
                          tagIndex,
                          updateMarks,
                          compact,
                          scrollController,
                          continueIds: continueIds,
                          showProgress: showProgress,
                          showUnread: showUnread,
                          showTags: showTags,
                          showListType: showListType,
                        )
                      : _buildGridView(
                          filtered,
                          isRu,
                          tagIndex,
                          updateMarks,
                          compact,
                          scrollController,
                          continueIds: continueIds,
                          viewMode: viewMode,
                          showProgress: showProgress,
                          showUnread: showUnread,
                          showTags: showTags,
                        ),
                ),
              );
            }).toList(),
          );

          if (_selectionMode) return content;
          return Column(
            children: [
              _buildFilterBar(tagIndex, activeTags, s, compact),
              Expanded(child: content),
            ],
          );
        },
        loading: () => viewMode == LibraryViewMode.list
            ? const SkeletonList()
            : SkeletonMangaGrid(
                crossAxisCount: switch (viewMode) {
                  LibraryViewMode.grid2 => 2,
                  LibraryViewMode.grid4 => 4,
                  _ => 3,
                },
                childAspectRatio: compact ? 0.6 : 0.65,
                padding: EdgeInsets.all(compact ? 8 : 12),
                spacing: compact ? 6 : 10,
              ),
        error: (e, _) => ErrorPlaceholder(
          icon: Icons.error_outline_rounded,
          title: s.loadErrorTitle,
          message: s.loadErrorMessage,
          log: '$e',
          retryLabel: s.retry,
          copyLabel: s.copyError,
          copiedLabel: s.errorCopied,
          onRetry: () => ref.read(libraryProvider.notifier).loadAll(),
        ),
      ),
    );
  }

  Widget _buildFilterChip({
    required String label,
    required bool selected,
    required ValueChanged<bool> onSelected,
    IconData? icon,
  }) {
    return FilterChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: selected ? context.tokens.onAccent : context.tokens.textPrimary,
          fontWeight: selected ? FontWeight.bold : FontWeight.normal,
        ),
      ),
      selected: selected,
      showCheckmark: false,
      avatar: icon == null
          ? null
          : Icon(
              icon,
              size: 15,
              color: selected ? context.tokens.onAccent : context.tokens.textSecondary,
            ),
      selectedColor: context.tokens.accent.withValues(alpha: 0.8),
      backgroundColor: context.tokens.surfaceRaised,
      side: BorderSide(
        color: selected ? context.tokens.accent : context.tokens.borderStrong,
      ),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onSelected: onSelected,
    );
  }

  Widget _buildFilterBar(
    LibraryTagIndex tagIndex,
    Set<String> activeTags,
    LibraryStrings s,
    bool compact,
  ) {
    return Container(
      height: 46,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.tokens.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _buildFilterChip(
                    label: s.newChaptersFilter,
                    icon: Icons.fiber_new_rounded,
                    selected: _onlyWithNew,
                    onSelected: (selected) =>
                        setState(() => _onlyWithNew = selected),
                  ),
                ),
                for (final tag in tagIndex.tags)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _buildFilterChip(
                      label: tag,
                      selected: activeTags.contains(tag),
                      onSelected: (selected) {
                        setState(() {
                          if (selected) {
                            _selectedTags.add(tag);
                          } else {
                            _selectedTags.remove(tag);
                          }
                        });
                      },
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            icon: Icon(
              compact
                  ? Icons.density_small_rounded
                  : Icons.density_medium_rounded,
              size: 20,
            ),
            tooltip: compact ? s.comfortableView : s.compactView,
            visualDensity: VisualDensity.compact,
            onPressed: () => ref.read(libraryCompactProvider.notifier).toggle(),
          ),
        ],
      ),
    );
  }

  Future<void> _showViewCustomizer(bool isRu) async {
    final s = LibraryStrings(isRu);
    final modes = <(LibraryViewMode, IconData, String)>[
      (LibraryViewMode.grid3, Icons.grid_view_rounded, s.viewGrid3),
      (LibraryViewMode.grid2, Icons.apps_rounded, s.viewGrid2),
      (LibraryViewMode.grid4, Icons.dashboard_customize_rounded, s.viewGrid4),
      (LibraryViewMode.list, Icons.view_list_rounded, s.viewList),
    ];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.tokens.surfaceRaised,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Consumer(
          builder: (context, sheetRef, _) {
            final mode = sheetRef.watch(libraryViewModeProvider);
            final compact = sheetRef.watch(libraryCompactProvider);
            final showProgress = sheetRef.watch(libraryShowProgressProvider);
            final showUnread = sheetRef.watch(libraryShowUnreadProvider);
            final showTags = sheetRef.watch(libraryShowTagsProvider);
            final showListType = sheetRef.watch(libraryShowListTypeProvider);
            final tokens = this.context.tokens;
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.viewSettingsTitle,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: tokens.textStrong,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          sheetRef
                              .read(libraryViewModeProvider.notifier)
                              .setMode(LibraryViewMode.grid3);
                          sheetRef
                              .read(libraryCompactProvider.notifier)
                              .setCompact(false);
                          sheetRef
                              .read(libraryShowProgressProvider.notifier)
                              .setEnabled(true);
                          sheetRef
                              .read(libraryShowUnreadProvider.notifier)
                              .setEnabled(true);
                          sheetRef
                              .read(libraryShowTagsProvider.notifier)
                              .setEnabled(true);
                          sheetRef
                              .read(libraryShowListTypeProvider.notifier)
                              .setEnabled(true);
                        },
                        child: Text(s.resetView),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    s.viewMode,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final option in modes)
                        ChoiceChip(
                          label: Text(option.$3),
                          avatar: Icon(
                            option.$2,
                            size: 16,
                            color: mode == option.$1
                                ? tokens.onAccent
                                : tokens.textSecondary,
                          ),
                          selected: mode == option.$1,
                          showCheckmark: false,
                          selectedColor: tokens.accent,
                          backgroundColor: tokens.surfaceCard,
                          labelStyle: TextStyle(
                            fontSize: 12,
                            fontWeight: mode == option.$1
                                ? FontWeight.bold
                                : FontWeight.normal,
                            color: mode == option.$1
                                ? tokens.onAccent
                                : tokens.textPrimary,
                          ),
                          side: BorderSide(
                            color: mode == option.$1
                                ? tokens.accent
                                : tokens.borderStrong,
                          ),
                          onSelected: (_) => sheetRef
                              .read(libraryViewModeProvider.notifier)
                              .setMode(option.$1),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Divider(height: 8, color: tokens.border),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary:
                        Icon(Icons.compress_rounded, color: tokens.accent),
                    title: Text(s.compactDensity),
                    value: compact,
                    onChanged: (value) => sheetRef
                        .read(libraryCompactProvider.notifier)
                        .setCompact(value),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary:
                        Icon(Icons.linear_scale_rounded, color: tokens.accent),
                    title: Text(s.showProgress),
                    value: showProgress,
                    onChanged: (value) => sheetRef
                        .read(libraryShowProgressProvider.notifier)
                        .setEnabled(value),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary:
                        Icon(Icons.menu_book_rounded, color: tokens.accent),
                    title: Text(s.showUnread),
                    value: showUnread,
                    onChanged: (value) => sheetRef
                        .read(libraryShowUnreadProvider.notifier)
                        .setEnabled(value),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary: Icon(Icons.sell_outlined, color: tokens.accent),
                    title: Text(s.showTags),
                    value: showTags,
                    onChanged: (value) => sheetRef
                        .read(libraryShowTagsProvider.notifier)
                        .setEnabled(value),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary:
                        Icon(Icons.category_outlined, color: tokens.accent),
                    title: Text(s.showListType),
                    value: showListType,
                    onChanged: (value) => sheetRef
                        .read(libraryShowListTypeProvider.notifier)
                        .setEnabled(value),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildTagLine(
    List<String> tags, {
    double fontSize = 9.5,
    int maxTags = 2,
    Color? color,
  }) {
    final visible = tags.take(maxTags).toList();
    final extra = tags.length - visible.length;
    final text = [
      for (final tag in visible) '#$tag',
      if (extra > 0) '+$extra',
    ].join(' ');
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: color ?? context.tokens.textSecondary,
        fontSize: fontSize,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  int _gridColumns(LibraryViewMode mode, double width, bool compact) {
    if (isDesktopPlatform) {
      return switch (mode) {
        LibraryViewMode.grid2 => 2,
        LibraryViewMode.grid4 => DesktopLayout.gridColumns(
            width,
            minTileWidth: 170,
            max: 8,
          ).clamp(4, 8),
        _ => DesktopLayout.gridColumns(
            width,
            minTileWidth: 184,
            max: 12,
          ),
      };
    }
    return switch (mode) {
      LibraryViewMode.grid2 => 2,
      LibraryViewMode.grid4 => 4,
      _ => 3,
    };
  }

  Widget _buildGridView(
    List<LibraryEntry> items,
    bool isRu,
    LibraryTagIndex tagIndex,
    Map<int, MangaUpdateMark> updateMarks,
    bool compact,
    ScrollController scrollController, {
    required Set<int> continueIds,
    required LibraryViewMode viewMode,
    required bool showProgress,
    required bool showUnread,
    required bool showTags,
  }) {
    final s = LibraryStrings(isRu);
    // Desktop keeps its adaptive column calculation and card sizing.
    final compactGrid =
        (compact || viewMode == LibraryViewMode.grid4) && !isDesktopPlatform;
    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount =
            _gridColumns(viewMode, constraints.maxWidth, compactGrid);
        final grid = GridView.builder(
          controller: scrollController,
          padding: EdgeInsets.all(
            isDesktopPlatform ? 24 : (compactGrid ? 8 : 12),
          ),
          // ignore: deprecated_member_use
          cacheExtent: 600.0,
          physics: const AlwaysScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            childAspectRatio: compactGrid ? 0.6 : 0.65,
            crossAxisSpacing: isDesktopPlatform ? 14 : (compactGrid ? 6 : 10),
            mainAxisSpacing: isDesktopPlatform ? 14 : (compactGrid ? 6 : 10),
          ),
          itemCount: items.length,
          itemBuilder: (ctx, i) {
            final entry = items[i];
            final title = entry.rusName.isNotEmpty ? entry.rusName : entry.name;
            final isSelected = _selectedMangaIds.contains(entry.mangaId.toInt());
            final unreadLabel = _unreadLabel(entry, isRu);
            final tags = tagIndex.tagsFor(entry.mangaId.toInt());
            final newCount =
                updateMarks[entry.mangaId.toInt()]?.newChaptersCount.toInt() ??
                    0;
            final inContinue = continueIds.contains(entry.mangaId.toInt());
            final veryCompactGrid =
                viewMode == LibraryViewMode.grid4 && !isDesktopPlatform;

            final card = Card(
              elevation: 0,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(compactGrid ? 12 : 16),
                side: BorderSide(
                  color: isSelected ? context.tokens.accent : context.tokens.border,
                  width: isSelected ? 1.8 : 1,
                ),
              ),
              child: InkWell(
                onTap: _selectionMode
                  ? () => _toggleSelection(entry)
                  : () => context.push('/manga/${entry.slugUrl}'),
                onLongPress: _selectionMode
                  ? () => _toggleSelection(entry)
                  : () => _showMangaActionSheet(context, entry, isRu),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Cover
                    CachedNetworkImage(
                      imageUrl: entry.coverUrl,
                      memCacheWidth: 320,
                      memCacheHeight: 460,
                      httpHeaders: const {'Referer': 'https://mangalib.org/'},
                      fit: BoxFit.cover,
                      placeholder: (_, __) => Container(color: context.tokens.surfaceCard),
                      errorWidget: (_, __, ___) => const Icon(Icons.broken_image_rounded, color: Colors.white38),
                    ),
                    // Gradient
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black.withValues(alpha: 0.2),
                              Colors.transparent,
                              Colors.black.withValues(alpha: 0.92),
                            ],
                            stops: const [0.0, 0.4, 1.0],
                          ),
                        ),
                      ),
                    ),
                    // Blue corner glow for titles currently in Continue Reading.
                    Positioned(
                      top: 0,
                      left: 0,
                      child: _ContinueReadingGlow(
                        key: ValueKey('continue-glow-${entry.mangaId.toInt()}'),
                        active: inContinue,
                        cornerRadius: compactGrid ? 12 : 16,
                      ),
                    ),
                    // Dim unselected covers while picking a bulk action.
                    Positioned.fill(
                      child: IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: _selectionMode && !isSelected ? 1 : 0,
                          duration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
                              ? Duration.zero
                              : const Duration(milliseconds: 180),
                          curve: Curves.easeOut,
                          child: ColoredBox(
                            color: Colors.black.withValues(alpha: 0.38),
                          ),
                        ),
                      ),
                    ),
                    // Title and Progress Bar
                    Positioned(
                      bottom: compactGrid ? 5 : 8,
                      left: compactGrid ? 5 : 8,
                      right: compactGrid ? 5 : 8,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            maxLines: compactGrid ? 1 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: compactGrid ? 10.5 : 12.5,
                              shadows: const [
                                Shadow(color: Colors.black, blurRadius: 3),
                              ],
                            ),
                          ),
                          if (showProgress && entry.lastReadChapter != null) ...[
                            SizedBox(height: compactGrid ? 2 : 4),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                value: _calculateProgress(entry),
                                minHeight: compactGrid ? 2.5 : 3.5,
                                backgroundColor: const Color(0xFF333333),
                                valueColor: AlwaysStoppedAnimation<Color>(context.tokens.accent),
                              ),
                            ),
                            SizedBox(height: compactGrid ? 2 : 3),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    s.chapterProgress(
                                      entry.lastReadVolume ?? '1',
                                      entry.lastReadChapter ?? '',
                                    ),
                                    style: TextStyle(
                                      color: context.tokens.onCover,
                                      fontSize: compactGrid ? 9 : 10,
                                      fontWeight: FontWeight.bold,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (_calculateProgress(entry) > 0)
                                  Text(
                                    '${(_calculateProgress(entry) * 100).toInt()}%',
                                    style: TextStyle(
                                      color: context.tokens.onCover,
                                      fontSize: compactGrid ? 8.5 : 9.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          if (showUnread && unreadLabel.isNotEmpty) ...[
                            SizedBox(height: compactGrid ? 2 : 3),
                            Text(
                              unreadLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.tokens.caution,
                                fontSize: compactGrid ? 8.5 : 9.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                          if (showTags && tags.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            _buildTagLine(
                              tags,
                              fontSize: compactGrid ? 8.5 : 9.5,
                              maxTags: compactGrid ? 1 : 2,
                              color: context.tokens.onCover,
                            ),
                          ],
                        ],
                      ),
                    ),
                    // Top-Right actions: the title menu and a quick read button.
                    // A four-column card stacks them vertically so they never
                    // collide with the new-chapters badge on the left.
                    if (!_selectionMode)
                      Positioned(
                        top: compactGrid ? 4 : 6,
                        right: compactGrid ? 4 : 6,
                        child: veryCompactGrid
                            ? Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _buildEntryMenuButton(
                                    entry,
                                    isRu,
                                    compact: true,
                                    buttonSize: 26,
                                    iconSize: 15,
                                  ),
                                  const SizedBox(height: 3),
                                  _buildGridPlayButton(
                                    entry,
                                    compact: true,
                                    buttonSize: 26,
                                    iconSize: 16,
                                  ),
                                ],
                              )
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _buildGridPlayButton(
                                    entry,
                                    compact: compactGrid,
                                  ),
                                  SizedBox(width: compactGrid ? 3 : 4),
                                  _buildEntryMenuButton(
                                    entry,
                                    isRu,
                                    compact: compactGrid,
                                  ),
                                ],
                              ),
                      ),
                    if (_selectionMode)
                      Positioned(
                        top: compactGrid ? 4 : 6,
                        left: compactGrid ? 4 : 6,
                        child: _selectionIndicator(isSelected),
                      ),
                    if (!_selectionMode && newCount > 0)
                      Positioned(
                        top: compactGrid ? 4 : 6,
                        left: compactGrid ? 4 : 6,
                        child: _newChaptersBadge(
                          newCount,
                          s,
                          compact: compactGrid,
                        ),
                      ),
                  ],
                ),
              ),
            );
            if (!isDesktopPlatform) return card;
            return GestureDetector(
              onSecondaryTapDown: (details) => _showDesktopEntryMenu(
                entry,
                details.globalPosition,
                isRu,
              ),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: card,
              ),
            );
          },
        );
        if (isDesktopPlatform) {
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: DesktopLayout.pageMaxWidth,
              ),
              child: grid,
            ),
          );
        }
        return grid;
      },
    );
  }

  Widget _buildListView(
    List<LibraryEntry> items,
    bool isRu,
    LibraryTagIndex tagIndex,
    Map<int, MangaUpdateMark> updateMarks,
    bool compact,
    ScrollController scrollController, {
    required Set<int> continueIds,
    required bool showProgress,
    required bool showUnread,
    required bool showTags,
    required bool showListType,
  }) {
    final s = LibraryStrings(isRu);
    final coverWidth = compact ? 38.0 : 50.0;
    final coverHeight = compact ? 54.0 : 70.0;
    final detailFontSize = compact ? 10.0 : 11.0;
    final list = ListView.separated(
      controller: scrollController,
      padding: EdgeInsets.all(compact ? 8 : 12),
      // ignore: deprecated_member_use
      cacheExtent: 600.0,
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: items.length,
      separatorBuilder: (_, __) => SizedBox(height: compact ? 4 : 8),
      itemBuilder: (ctx, i) {
        final entry = items[i];
        final title = entry.rusName.isNotEmpty ? entry.rusName : entry.name;
        final progressVal = _calculateProgress(entry);
        final progressPercent = (progressVal * 100).toInt();
        final isSelected = _selectedMangaIds.contains(entry.mangaId.toInt());
        final unreadLabel = _unreadLabel(entry, isRu);
        final tags = tagIndex.tagsFor(entry.mangaId.toInt());
        final newCount =
            updateMarks[entry.mangaId.toInt()]?.newChaptersCount.toInt() ?? 0;
        final inContinue = continueIds.contains(entry.mangaId.toInt());
        final coverRadius = BorderRadius.circular(compact ? 6 : 8);
        final coverImage = ClipRRect(
          borderRadius: coverRadius,
          child: CachedNetworkImage(
            imageUrl: entry.coverUrl,
            memCacheWidth: compact ? 114 : 150,
            memCacheHeight: compact ? 162 : 210,
            httpHeaders: const {'Referer': 'https://mangalib.org/'},
            width: coverWidth,
            height: coverHeight,
            fit: BoxFit.cover,
            placeholder: (_, __) => Container(
              width: coverWidth,
              height: coverHeight,
              color: context.tokens.surfaceRaised,
            ),
          ),
        );
        final cover = SizedBox(
          width: coverWidth,
          height: coverHeight,
          child: Stack(
            fit: StackFit.expand,
            children: [
              coverImage,
              Positioned(
                top: 0,
                left: 0,
                child: ClipRRect(
                  borderRadius: coverRadius,
                  child: _ContinueReadingGlow(
                    key: ValueKey('continue-glow-${entry.mangaId.toInt()}'),
                    active: inContinue,
                    cornerRadius: compact ? 6 : 8,
                    size: compact ? 34 : 44,
                  ),
                ),
              ),
            ],
          ),
        );
        final subtitleChildren = <Widget>[
          if (showProgress && entry.lastReadChapter != null) ...[
            SizedBox(height: compact ? 2 : 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: progressVal,
                minHeight: compact ? 2 : 3,
                backgroundColor: context.tokens.border,
                valueColor: AlwaysStoppedAnimation<Color>(context.tokens.accent),
              ),
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    s.lastReadProgress(
                      entry.lastReadVolume ?? '1',
                      entry.lastReadChapter ?? '',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: detailFontSize,
                      color: context.tokens.textPrimary,
                    ),
                  ),
                ),
                if (entry.totalChapters > 0) ...[
                  const SizedBox(width: 6),
                  Text(
                    '${entry.readChapters}/${entry.totalChapters}',
                    style: TextStyle(
                      fontSize: detailFontSize,
                      color: context.tokens.textSecondary,
                    ),
                  ),
                ],
                if (progressPercent > 0) ...[
                  const SizedBox(width: 6),
                  Text(
                    '$progressPercent%',
                    style: TextStyle(
                      fontSize: detailFontSize,
                      color: context.tokens.accent,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (showUnread && unreadLabel.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              unreadLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: detailFontSize,
                color: context.tokens.caution,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (showListType)
            Text(
              _getListTypeName(entry.listType, isRu),
              style: TextStyle(
                fontSize: detailFontSize,
                color: _getListTypeColor(entry.listType),
              ),
            ),
          if (showTags && tags.isNotEmpty) ...[
            const SizedBox(height: 2),
            _buildTagLine(
              tags,
              fontSize: compact ? 9.5 : 10.5,
            ),
          ],
        ];

        final card = Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: isSelected ? context.tokens.accent : context.tokens.border,
              width: isSelected ? 1.8 : 1,
            ),
          ),
          child: ListTile(
            dense: compact,
            contentPadding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 10,
              vertical: compact ? 0 : 4,
            ),
            leading: _selectionMode
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _selectionIndicator(isSelected),
                    SizedBox(width: compact ? 6 : 8),
                    cover,
                  ],
                )
              : cover,
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: compact ? 13 : 14,
                    ),
                  ),
                ),
                if (newCount > 0) ...[
                  const SizedBox(width: 6),
                  _newChaptersBadge(newCount, s, compact: compact),
                ],
              ],
            ),
            subtitle: subtitleChildren.isEmpty
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: subtitleChildren,
                  ),
            trailing: _selectionMode
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton.filledTonal(
                      style: IconButton.styleFrom(
                        backgroundColor: context.tokens.accent.withValues(alpha: 0.2),
                        foregroundColor: context.tokens.textPrimary,
                        fixedSize: const Size.square(34),
                        minimumSize: const Size.square(34),
                        padding: EdgeInsets.zero,
                      ),
                      icon: Icon(
                        Icons.play_arrow_rounded,
                        size: compact ? 17 : 20,
                      ),
                      onPressed: () => _startReadingEntry(entry),
                    ),
                    _buildEntryMenuButton(entry, isRu, compact: compact),
                  ],
                ),
            onTap: _selectionMode
              ? () => _toggleSelection(entry)
              : () async {
                  await context.push('/manga/${entry.slugUrl}');
                  if (mounted) {
                    ref.read(libraryProvider.notifier).loadAll();
                  }
                },
            onLongPress: _selectionMode
              ? () => _toggleSelection(entry)
              : () => _showMangaActionSheet(context, entry, isRu),
          ),
        );
        if (!isDesktopPlatform) return card;
        return GestureDetector(
          onSecondaryTapDown: (details) => _showDesktopEntryMenu(
            entry,
            details.globalPosition,
            isRu,
          ),
          child: MouseRegion(cursor: SystemMouseCursors.click, child: card),
        );
      },
    );
    if (!isDesktopPlatform) return list;
    return DesktopWidthLimit(
      maxWidth: DesktopLayout.formMaxWidth,
      child: list,
    );
  }

  double _calculateProgress(LibraryEntry entry) {
    if (entry.totalChapters > 0) {
      if (entry.readChapters > 0) {
        return (entry.readChapters / entry.totalChapters).clamp(0.0, 1.0);
      }
      final chNum = double.tryParse(entry.lastReadChapter ?? '') ?? 0.0;
      if (chNum > 0) {
        return (chNum / entry.totalChapters).clamp(0.0, 1.0);
      }
    }
    if (entry.lastReadChapter != null) {
      return 0.05;
    }
    return 0.0;
  }

  Future<void> _startReadingEntry(LibraryEntry entry) async {
    if (!mounted) return;
    if (entry.lastReadChapter != null && entry.lastReadVolume != null) {
      await context.push('/read/${entry.slugUrl}/${entry.lastReadVolume}/${entry.lastReadChapter}');
    } else {
      await context.push('/manga/${entry.slugUrl}');
    }
    if (mounted) {
      ref.read(libraryProvider.notifier).loadAll();
      ref.invalidate(continueReadingProvider);
      ref.read(streakProvider.notifier).loadStreak();
    }
  }

  String _categoryLabel(ListType? type, LibraryStrings s) {
    switch (type) {
      case null: return s.all;
      case ListType.reading: return s.tabReading;
      case ListType.planToRead: return s.tabPlanToRead;
      case ListType.completed: return s.tabCompleted;
      case ListType.favorites: return s.tabFavorites;
      case ListType.onHold: return s.tabOnHold;
      case ListType.dropped: return s.tabDropped;
    }
  }

  String _getListTypeName(ListType type, bool isRu) {
    final s = LibraryStrings(isRu);
    switch (type) {
      case ListType.reading: return s.listTypeReading;
      case ListType.planToRead: return s.listTypePlanToRead;
      case ListType.completed: return s.listTypeCompleted;
      case ListType.favorites: return s.listTypeFavorites;
      case ListType.onHold: return s.listTypeOnHold;
      case ListType.dropped: return s.listTypeDropped;
    }
  }

  Color _getListTypeColor(ListType type) {
    switch (type) {
      case ListType.reading: return const Color(0xFF64B5F6);
      case ListType.planToRead: return const Color(0xFFFFB74D);
      case ListType.completed: return const Color(0xFF81C784);
      case ListType.favorites: return const Color(0xFFF06292);
      case ListType.onHold: return Colors.grey;
      case ListType.dropped: return Colors.redAccent;
    }
  }

  static const List<({String key, IconData icon, Color color})>
      _listTypeOptions = [
    (key: 'reading', icon: Icons.auto_stories_rounded, color: Color(0xFF64B5F6)),
    (key: 'plan_to_read', icon: Icons.bookmark_rounded, color: Color(0xFFFFB74D)),
    (key: 'completed', icon: Icons.check_circle_rounded, color: Color(0xFF81C784)),
    (key: 'on_hold', icon: Icons.pause_circle_outline_rounded, color: Colors.grey),
    (key: 'dropped', icon: Icons.delete_outline_rounded, color: Colors.redAccent),
    (key: 'favorites', icon: Icons.favorite_rounded, color: Color(0xFFF06292)),
  ];

  String _listTypeLabel(String key, LibraryStrings s) {
    switch (key) {
      case 'reading': return s.tabReading;
      case 'plan_to_read': return s.tabPlanToRead;
      case 'completed': return s.tabCompleted;
      case 'on_hold': return s.tabOnHold;
      case 'dropped': return s.tabDropped;
      default: return s.tabFavorites;
    }
  }

  String _unreadLabel(LibraryEntry entry, bool isRu) {
    final unread = entry.unreadCount.toInt();
    if (unread <= 0) return '';
    final s = LibraryStrings(isRu);
    return s.unread(Plural.chapters(unread, isRu ? 'ru' : 'en'));
  }

  Widget _newChaptersBadge(
    int count,
    LibraryStrings s, {
    bool compact = false,
  }) {
    return Semantics(
      label: s.newChaptersLabel('$count'),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 4 : 6,
          vertical: compact ? 1 : 2,
        ),
        decoration: BoxDecoration(
          color: context.tokens.accent,
          borderRadius: BorderRadius.circular(compact ? 6 : 8),
        ),
        child: Text(
          s.newChaptersShort('$count'),
          style: TextStyle(
            color: context.tokens.onAccent,
            fontSize: compact ? 8.5 : 9.5,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _selectionIndicator(bool selected) {
    return Container(
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected ? context.tokens.accent : Colors.black.withValues(alpha: 0.55),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 1.4),
      ),
      child: selected ? const Icon(Icons.check_rounded, size: 14, color: Colors.white) : null,
    );
  }

  void _enterSelectionMode(LibraryEntry entry) {
    // Refresh the download index so the destructive action is enabled correctly.
    ref.invalidate(downloadedMangaIdsProvider);
    setState(() {
      _selectionMode = true;
      _selectedMangaIds.add(entry.mangaId.toInt());
    });
  }

  void _toggleSelection(LibraryEntry entry) {
    setState(() {
      final id = entry.mangaId.toInt();
      if (_selectedMangaIds.remove(id)) {
        if (_selectedMangaIds.isEmpty) _selectionMode = false;
      } else {
        _selectedMangaIds.add(id);
      }
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selectedMangaIds.clear();
    });
  }

  List<LibraryEntry> _selectedEntries() {
    final entries = ref.read(libraryProvider).valueOrNull ?? const <LibraryEntry>[];
    return entries.where((e) => _selectedMangaIds.contains(e.mangaId.toInt())).toList();
  }

  List<Widget> _buildSelectionActions(
    bool isRu,
    List<LibraryEntry> selectedEntries,
    bool hasDownloads,
  ) {
    final hasSelection = selectedEntries.isNotEmpty;
    final s = LibraryStrings(isRu);
    return [
      IconButton(
        icon: const Icon(Icons.drive_file_move_rounded),
        tooltip: s.moveToList,
        onPressed: hasSelection ? () => _moveSelectedToList(isRu) : null,
      ),
      IconButton(
        icon: const Icon(Icons.delete_sweep_rounded),
        tooltip: s.deleteDownloads,
        onPressed: hasSelection && hasDownloads ? () => _deleteSelectedDownloads(isRu) : null,
      ),
      IconButton(
        icon: const Icon(Icons.playlist_remove_rounded),
        tooltip: s.removeFromLibrary,
        onPressed: hasSelection ? () => _removeSelectedFromLibrary(isRu) : null,
      ),
    ];
  }

  Future<String?> _showListTypeSheet(bool isRu) {
    final s = LibraryStrings(isRu);
    if (isDesktopPlatform) {
      return showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          backgroundColor: context.tokens.surfaceCard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusLg),
            side: BorderSide(color: context.tokens.borderStrong),
          ),
          title: Text(s.moveToList),
          children: _listTypeOptions
              .map(
                (option) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, option.key),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.spaceLg,
                    vertical: AppTokens.spaceMd,
                  ),
                  child: Row(
                    children: [
                      Icon(option.icon, color: option.color, size: 19),
                      const SizedBox(width: AppTokens.spaceMd),
                      Text(
                        _listTypeLabel(option.key, s),
                        style: TextStyle(
                          fontSize: 13.5,
                          color: context.tokens.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              )
              .toList(),
        ),
      );
    }
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: context.tokens.surfaceRaised,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    s.moveToList,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
              ),
              ..._listTypeOptions.map(
                (option) => ListTile(
                  leading: Icon(option.icon, color: option.color),
                  title: Text(_listTypeLabel(option.key, s)),
                  onTap: () => Navigator.pop(ctx, option.key),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<bool?> _confirmBulkAction({
    required bool isRu,
    required String title,
    required String message,
    required String confirmLabel,
  }) {
    final s = LibraryStrings(isRu);
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tokens.surfaceCard,
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  void _showBulkSnackBar(String message, {int failed = 0}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: failed > 0 ? const Color(0xFF8E2F2F) : null,
      ),
    );
  }

  Future<void> _moveSelectedToList(bool isRu) async {
    final s = LibraryStrings(isRu);
    final entries = _selectedEntries();
    if (entries.isEmpty) return;

    final targetListType = await _showListTypeSheet(isRu);
    if (targetListType == null || !mounted) return;

    var moved = 0;
    var failed = 0;
    for (final entry in entries) {
      try {
        await rust_storage.removeFromList(
          mangaId: entry.mangaId,
          listType: listTypeToStorageKey(entry.listType),
        );
        await rust_storage.addToList(mangaId: entry.mangaId, listType: targetListType);
        moved++;
      } catch (_) {
        failed++;
      }
    }

    await ref.read(libraryProvider.notifier).loadAll();
    if (!mounted) return;
    _exitSelectionMode();
    _showBulkSnackBar(
      failed == 0
          ? s.titlesMoved('$moved')
          : s.movedWithFailures('$moved', '$failed'),
      failed: failed,
    );
  }

  Future<void> _deleteSelectedDownloads(bool isRu) async {
    final s = LibraryStrings(isRu);
    final entries = _selectedEntries();
    if (entries.isEmpty) return;

    final confirmed = await _confirmBulkAction(
      isRu: isRu,
      title: s.deleteDownloadsTitle,
      message: s.deleteDownloadsMessage('${entries.length}'),
      confirmLabel: s.delete,
    );
    if (confirmed != true || !mounted) return;

    var deleted = 0;
    var failed = 0;
    for (final entry in entries) {
      try {
        await rust_storage.deleteDownloadedManga(mangaId: entry.mangaId);
        deleted++;
      } catch (_) {
        failed++;
      }
    }

    ref.invalidate(downloadedMangaIdsProvider);
    if (!mounted) return;
    _exitSelectionMode();
    _showBulkSnackBar(
      failed == 0
          ? s.downloadsDeletedFor('$deleted')
          : s.deletedWithFailures('$deleted', '$failed'),
      failed: failed,
    );
  }

  Future<void> _removeSelectedFromLibrary(bool isRu) async {
    final s = LibraryStrings(isRu);
    final entries = _selectedEntries();
    if (entries.isEmpty) return;

    final confirmed = await _confirmBulkAction(
      isRu: isRu,
      title: s.removeFromLibraryTitle,
      message: s.removeFromLibraryMessage('${entries.length}'),
      confirmLabel: s.remove,
    );
    if (confirmed != true || !mounted) return;

    var removed = 0;
    var failed = 0;
    for (final entry in entries) {
      try {
        await rust_storage.removeFromList(
          mangaId: entry.mangaId,
          listType: 'all',
        );
        removed++;
      } catch (_) {
        failed++;
      }
    }

    await ref.read(libraryProvider.notifier).loadAll();
    ref.invalidate(continueReadingProvider);
    if (!mounted) return;
    _exitSelectionMode();
    _showBulkSnackBar(
      failed == 0
          ? s.removedFromLibrary('$removed')
          : s.removedWithFailures('$removed', '$failed'),
      failed: failed,
    );
  }

  Future<void> _showDesktopEntryMenu(
    LibraryEntry entry,
    Offset position,
    bool isRu,
  ) async {
    final s = LibraryStrings(isRu);
    final d = DesktopStrings(isRu);
    final inContinue = _isInContinueReading(entry.mangaId.toInt());
    final action = await showDesktopMenu<String>(
      context: context,
      globalPosition: position,
      items: [
        desktopMenuItem(
          value: 'open',
          icon: Icons.open_in_new_rounded,
          label: s.viewDetails,
        ),
        desktopMenuItem(
          value: 'read',
          icon: Icons.play_arrow_rounded,
          label: d.startReading,
        ),
        if (inContinue)
          desktopMenuItem(
            value: 'remove_continue',
            icon: Icons.remove_circle_outline_rounded,
            label: s.removeFromContinue,
            destructive: true,
          ),
        const PopupMenuDivider(),
        desktopMenuItem(
          value: 'move',
          icon: Icons.drive_file_move_outline,
          label: s.moveToList,
        ),
        desktopMenuItem(
          value: 'select',
          icon: Icons.checklist_rounded,
          label: s.selectTitle,
        ),
        desktopMenuItem(
          value: 'remove',
          icon: Icons.playlist_remove_rounded,
          label: s.removeFromLibrary,
          destructive: true,
        ),
      ],
    );
    if (!mounted || action == null) return;
    await _handleDesktopEntryAction(entry, action, isRu);
  }

  Future<void> _handleDesktopEntryAction(
    LibraryEntry entry,
    String action,
    bool isRu,
  ) async {
    if (action == 'open') {
      await context.push('/manga/${entry.slugUrl}');
    } else if (action == 'read') {
      await _startReadingEntry(entry);
    } else if (action == 'move') {
      await _moveEntryToList(entry, isRu);
    } else if (action == 'remove_continue') {
      await _hideFromContinueReading(entry, isRu);
    } else if (action == 'select') {
      _enterSelectionMode(entry);
    } else if (action == 'remove') {
      await _removeEntryFromLibrary(entry, isRu);
    }
  }

  bool _isInContinueReading(int mangaId) {
    final items = ref.read(continueReadingProvider).valueOrNull;
    return items?.any((item) => item.mangaId.toInt() == mangaId) ?? false;
  }

  Widget _buildGridActionButton({
    required IconData icon,
    required Color background,
    required Color foreground,
    required String tooltip,
    required VoidCallback onPressed,
    required double size,
    double iconSize = 17,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: background,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(icon, size: iconSize, color: foreground),
          ),
        ),
      ),
    );
  }

  Widget _buildGridPlayButton(
    LibraryEntry entry, {
    required bool compact,
    double? buttonSize,
    double? iconSize,
  }) {
    final size = buttonSize ?? (compact ? 28.0 : 30.0);
    return _buildGridActionButton(
      icon: Icons.play_arrow_rounded,
      background: context.tokens.accent,
      foreground: context.tokens.onAccent,
      tooltip: DesktopStrings(
        AppStrings.isRussian(context),
      ).startReading,
      onPressed: () => _startReadingEntry(entry),
      size: size,
      iconSize: iconSize ?? (compact ? 17 : 19),
    );
  }

  Widget _buildEntryMenuButton(
    LibraryEntry entry,
    bool isRu, {
    bool compact = false,
    double? buttonSize,
    double? iconSize,
  }) {
    final s = LibraryStrings(isRu);
    final size = buttonSize ?? (compact ? 28.0 : 30.0);
    final resolvedIconSize = iconSize ?? (compact ? 16.0 : 18.0);
    final inContinue = _isInContinueReading(entry.mangaId.toInt());
    if (!isDesktopPlatform) {
      return _buildGridActionButton(
        icon: Icons.more_vert_rounded,
        background: Colors.black.withValues(alpha: 0.62),
        foreground: Colors.white,
        tooltip: s.actions,
        onPressed: () => _showMangaActionSheet(context, entry, isRu),
        size: size,
        iconSize: resolvedIconSize,
      );
    }
    final d = DesktopStrings(isRu);
    return PopupMenuButton<String>(
      tooltip: s.actions,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        fixedSize: Size.square(size),
        minimumSize: Size.square(size),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.62),
          shape: BoxShape.circle,
        ),
        child: Icon(
          Icons.more_vert_rounded,
          size: resolvedIconSize,
          color: Colors.white,
        ),
      ),
      color: context.tokens.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        side: BorderSide(color: context.tokens.borderStrong),
      ),
      onSelected: (action) => _handleDesktopEntryAction(entry, action, isRu),
      itemBuilder: (context) => [
        desktopMenuItem(
          value: 'open',
          icon: Icons.open_in_new_rounded,
          label: s.viewDetails,
        ),
        desktopMenuItem(
          value: 'read',
          icon: Icons.play_arrow_rounded,
          label: d.startReading,
        ),
        if (inContinue)
          desktopMenuItem(
            value: 'remove_continue',
            icon: Icons.remove_circle_outline_rounded,
            label: s.removeFromContinue,
            destructive: true,
          ),
        const PopupMenuDivider(),
        desktopMenuItem(
          value: 'move',
          icon: Icons.drive_file_move_outline,
          label: s.moveToList,
        ),
        desktopMenuItem(
          value: 'select',
          icon: Icons.checklist_rounded,
          label: s.selectTitle,
        ),
        desktopMenuItem(
          value: 'remove',
          icon: Icons.playlist_remove_rounded,
          label: s.removeFromLibrary,
          destructive: true,
        ),
      ],
    );
  }

  Future<void> _moveEntryToList(LibraryEntry entry, bool isRu) async {
    final s = LibraryStrings(isRu);
    final target = await _showListTypeSheet(isRu);
    if (target == null || !mounted) return;
    try {
      await rust_storage.removeFromList(
        mangaId: entry.mangaId,
        listType: listTypeToStorageKey(entry.listType),
      );
      await rust_storage.addToList(mangaId: entry.mangaId, listType: target);
      await ref.read(libraryProvider.notifier).loadAll();
      _showBulkSnackBar(s.titlesMoved('1'));
    } catch (_) {
      _showBulkSnackBar(s.movedWithFailures('0', '1'), failed: 1);
    }
  }

  Future<void> _hideFromContinueReading(LibraryEntry entry, bool isRu) async {
    final s = LibraryStrings(isRu);
    try {
      await rust_storage.hideContinueReadingManga(mangaId: entry.mangaId);
      ref.invalidate(continueReadingProvider);
      if (mounted) _showBulkSnackBar(s.removedFromContinue);
    } catch (_) {
      if (mounted) _showBulkSnackBar(s.removeFromContinueFailed, failed: 1);
    }
  }

  Future<void> _removeEntryFromLibrary(LibraryEntry entry, bool isRu) async {
    final s = LibraryStrings(isRu);
    final confirmed = await _confirmBulkAction(
      isRu: isRu,
      title: s.removeFromLibraryTitle,
      message: s.removeFromLibraryMessage('1'),
      confirmLabel: s.remove,
    );
    if (confirmed != true || !mounted) return;
    try {
      await rust_storage.removeFromList(
        mangaId: entry.mangaId,
        listType: 'all',
      );
      await ref.read(libraryProvider.notifier).loadAll();
      ref.invalidate(continueReadingProvider);
      _showBulkSnackBar(s.removedFromLibrary('1'));
    } catch (_) {
      _showBulkSnackBar(s.removedWithFailures('0', '1'), failed: 1);
    }
  }

  void _showMangaActionSheet(BuildContext context, LibraryEntry entry, bool isRu) {
    final s = LibraryStrings(isRu);
    final title = entry.rusName.isNotEmpty ? entry.rusName : entry.name;
    final inContinue = _isInContinueReading(entry.mangaId.toInt());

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
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ),
              const Divider(height: 16),

              // Open Details
              ListTile(
                leading: Icon(Icons.info_outline_rounded, color: context.tokens.textPrimary),
                title: Text(s.viewDetails),
                onTap: () {
                  Navigator.pop(ctx);
                  context.push('/manga/${entry.slugUrl}');
                },
              ),

              // Read / Continue
              ListTile(
                leading: Icon(Icons.play_arrow_rounded, color: context.tokens.accent),
                title: Text(
                  entry.lastReadChapter != null
                      ? DesktopStrings(isRu).continueReading
                      : DesktopStrings(isRu).startReading,
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _startReadingEntry(entry);
                },
              ),

              // Change Category Submenu
              ListTile(
                leading: Icon(Icons.swap_horiz_rounded, color: context.tokens.accent),
                title: Text(s.changeCategory),
                onTap: () {
                  Navigator.pop(ctx);
                  _showChangeCategoryDialog(context, entry, isRu);
                },
              ),

              if (inContinue)
                ListTile(
                  leading: const Icon(Icons.remove_circle_outline_rounded, color: Colors.redAccent),
                  title: Text(s.removeFromContinue, style: const TextStyle(color: Colors.redAccent)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _hideFromContinueReading(entry, isRu);
                  },
                ),

              ListTile(
                leading: Icon(Icons.checklist_rounded, color: context.tokens.textPrimary),
                title: Text(s.selectTitle),
                onTap: () {
                  Navigator.pop(ctx);
                  _enterSelectionMode(entry);
                },
              ),

              // Remove from Library
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
                title: Text(s.deleteFromLibrary, style: const TextStyle(color: Colors.redAccent)),
                onTap: () async {
                  Navigator.pop(ctx);
                  await ref.read(libraryProvider.notifier).removeFromList(entry.mangaId.toInt(), 'all');
                  ref.invalidate(continueReadingProvider);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(s.titleRemoved)),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showChangeCategoryDialog(BuildContext context, LibraryEntry entry, bool isRu) {
    final s = LibraryStrings(isRu);
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: context.tokens.surfaceRaised,
        title: Text(s.selectCategory),
        children: [
          _buildCategoryOption(ctx, entry, 'reading', s.tabReading, Icons.auto_stories_rounded, const Color(0xFF64B5F6)),
          _buildCategoryOption(ctx, entry, 'plan_to_read', s.tabPlanToRead, Icons.bookmark_rounded, const Color(0xFFFFB74D)),
          _buildCategoryOption(ctx, entry, 'completed', s.tabCompleted, Icons.check_circle_rounded, const Color(0xFF81C784)),
          _buildCategoryOption(ctx, entry, 'favorites', s.tabFavorites, Icons.favorite_rounded, const Color(0xFFF06292)),
          _buildCategoryOption(ctx, entry, 'on_hold', s.tabOnHold, Icons.pause_circle_outline_rounded, Colors.grey),
          _buildCategoryOption(ctx, entry, 'dropped', s.tabDropped, Icons.delete_outline_rounded, Colors.redAccent),
        ],
      ),
    );
  }

  Widget _buildCategoryOption(BuildContext ctx, LibraryEntry entry, String listTypeStr, String label, IconData icon, Color color) {
    return SimpleDialogOption(
      onPressed: () async {
        Navigator.pop(ctx);
        await ref.read(libraryProvider.notifier).addToList(entry.mangaId.toInt(), listTypeStr);
      },
      child: Row(
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 12),
          Text(label, style: const TextStyle(fontSize: 14)),
        ],
      ),
    );
  }
}

/// Corner glow on library cards that are present in Continue Reading. The
/// widget stays mounted for every card so switching membership animates the
/// glow out instead of removing it abruptly.
class _ContinueReadingGlow extends StatelessWidget {
  const _ContinueReadingGlow({
    super.key,
    required this.active,
    required this.cornerRadius,
    this.size = 96,
  });

  final bool active;
  final double cornerRadius;
  final double size;

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 420);
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: active ? 1 : 0,
        duration: duration,
        curve: Curves.easeOutCubic,
        child: AnimatedScale(
          scale: active ? 1 : 0.55,
          alignment: Alignment.topLeft,
          duration: duration,
          curve: Curves.easeOutCubic,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(cornerRadius),
                bottomRight: Radius.circular(size / 2),
              ),
              gradient: RadialGradient(
                center: Alignment.topLeft,
                radius: 1.05,
                colors: [
                  const Color(0xFF6FE3FF).withValues(alpha: 0.78),
                  const Color(0xFF4CC9F0).withValues(alpha: 0.28),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.48, 1.0],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
