import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/l10n/strings/command_palette_strings.dart';
import 'package:mangaloader/l10n/strings/shell_strings.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/utils/fuzzy_search.dart';
import 'package:mangaloader/utils/plural.dart';

enum DesktopPaletteResultKind {
  go,
  openManga,
  catalogSearch,
  checkUpdates,
  readerSettings,
  refresh,
}

/// What the palette asks the shell to do after it closes.
class DesktopPaletteResult {
  const DesktopPaletteResult(this.kind, [this.value = '']);

  final DesktopPaletteResultKind kind;
  final String value;
}

class _PaletteEntry {
  const _PaletteEntry({
    required this.id,
    required this.icon,
    required this.title,
    required this.result,
    this.subtitle,
    this.searchText,
  });

  final String id;
  final IconData icon;
  final String title;
  final String? subtitle;
  final String? searchText;
  final DesktopPaletteResult result;
}

class _PaletteGroup {
  const _PaletteGroup(this.title, this.entries);

  final String title;
  final List<_PaletteEntry> entries;
}

/// Desktop-only command palette opened with Ctrl+K. It filters library titles,
/// downloaded titles, screens and actions as the user types, while keeping the
/// catalog search as the last fallback result.
class DesktopCommandPalette extends ConsumerStatefulWidget {
  const DesktopCommandPalette({super.key});

  static Future<DesktopPaletteResult?> show(BuildContext context) {
    final s = CommandPaletteStrings.of(context);
    return showGeneralDialog<DesktopPaletteResult>(
      context: context,
      barrierDismissible: true,
      barrierLabel: s.close,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      transitionDuration: AppTokens.fast,
      pageBuilder: (context, animation, secondaryAnimation) =>
          const DesktopCommandPalette(),
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, -0.03),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  @override
  ConsumerState<DesktopCommandPalette> createState() =>
      _DesktopCommandPaletteState();
}

class _DesktopCommandPaletteState extends ConsumerState<DesktopCommandPalette> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _inputFocus = FocusNode(debugLabel: 'CommandPaletteInput');
  // Intercepts arrows, Enter and Esc before the focused text field's editing
  // actions can claim them.
  final FocusNode _panelFocus = FocusNode(
    debugLabel: 'CommandPalettePanel',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};

  String _query = '';
  int _selectedIndex = 0;
  List<_PaletteEntry> _entries = const [];
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _inputFocus.dispose();
    _panelFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveSelection(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _activateSelected();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) _close();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _moveSelection(int delta) {
    final count = _entries.length;
    if (count == 0) return;
    final current = _selectedIndex.clamp(0, count - 1);
    final next = (current + delta + count) % count;
    setState(() => _selectedIndex = next);
    _ensureSelectedVisible(next, atEnd: delta > 0);
  }

  void _ensureSelectedVisible(int index, {required bool atEnd}) {
    if (index < 0 || index >= _entries.length) return;
    final key = _itemKeys[_entries[index].id];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final itemContext = key?.currentContext;
      if (itemContext == null || !itemContext.mounted) return;
      Scrollable.ensureVisible(
        itemContext,
        duration: AppTokens.fast,
        curve: Curves.easeOutCubic,
        alignmentPolicy: atEnd
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }

  void _activateSelected() {
    if (_entries.isEmpty) return;
    final index = _selectedIndex.clamp(0, _entries.length - 1);
    _activate(_entries[index]);
  }

  void _activate(_PaletteEntry entry) {
    _close(entry.result);
  }

  void _close([DesktopPaletteResult? result]) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(result);
  }

  void _onQueryChanged(String value) {
    setState(() {
      _query = value;
      _selectedIndex = 0;
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  void _clearQuery() {
    _controller.clear();
    _onQueryChanged('');
    _inputFocus.requestFocus();
  }

  String _titleOf(String name, String rusName) =>
      rusName.trim().isNotEmpty ? rusName.trim() : name.trim();

  String _matchText(String Function(CommandPaletteStrings) pick) {
    const ru = CommandPaletteStrings(true);
    const en = CommandPaletteStrings(false);
    return '${pick(ru)} ${pick(en)}';
  }

  String _screenText(String Function(ShellStrings) pick) {
    const ru = ShellStrings(true);
    const en = ShellStrings(false);
    return '${pick(ru)} ${pick(en)}';
  }

  List<_PaletteEntry> _screens(ShellStrings shell) {
    return [
      _PaletteEntry(
        id: 'route:/',
        icon: Icons.home_outlined,
        title: shell.home,
        searchText: _screenText((s) => s.home),
        result: const DesktopPaletteResult(DesktopPaletteResultKind.go, '/'),
      ),
      _PaletteEntry(
        id: 'route:/search',
        icon: Icons.explore_outlined,
        title: shell.catalog,
        searchText: _screenText((s) => s.catalog),
        result:
            const DesktopPaletteResult(DesktopPaletteResultKind.go, '/search'),
      ),
      _PaletteEntry(
        id: 'route:/library',
        icon: Icons.collections_bookmark_outlined,
        title: shell.library,
        searchText: _screenText((s) => s.library),
        result: const DesktopPaletteResult(
            DesktopPaletteResultKind.go, '/library'),
      ),
      _PaletteEntry(
        id: 'route:/downloads',
        icon: Icons.download_outlined,
        title: shell.downloads,
        searchText: _screenText((s) => s.downloads),
        result: const DesktopPaletteResult(
            DesktopPaletteResultKind.go, '/downloads'),
      ),
      _PaletteEntry(
        id: 'route:/history',
        icon: Icons.history_rounded,
        title: shell.history,
        searchText: _screenText((s) => s.history),
        result: const DesktopPaletteResult(
            DesktopPaletteResultKind.go, '/history'),
      ),
      _PaletteEntry(
        id: 'route:/bookmarks',
        icon: Icons.bookmarks_outlined,
        title: shell.bookmarks,
        searchText: _screenText((s) => s.bookmarks),
        result: const DesktopPaletteResult(
            DesktopPaletteResultKind.go, '/bookmarks'),
      ),
      _PaletteEntry(
        id: 'route:/achievements',
        icon: Icons.emoji_events_outlined,
        title: shell.achievements,
        searchText: _screenText((s) => s.achievements),
        result: const DesktopPaletteResult(
            DesktopPaletteResultKind.go, '/achievements'),
      ),
      _PaletteEntry(
        id: 'route:/statistics',
        icon: Icons.insights_outlined,
        title: shell.statistics,
        searchText: _screenText((s) => s.statistics),
        result: const DesktopPaletteResult(
            DesktopPaletteResultKind.go, '/statistics'),
      ),
      _PaletteEntry(
        id: 'route:/profile',
        icon: Icons.person_outline_rounded,
        title: shell.profile,
        searchText: _screenText((s) => s.profile),
        result: const DesktopPaletteResult(
            DesktopPaletteResultKind.go, '/profile'),
      ),
      _PaletteEntry(
        id: 'route:/settings',
        icon: Icons.settings_outlined,
        title: shell.settings,
        searchText: _screenText((s) => s.settings),
        result: const DesktopPaletteResult(
            DesktopPaletteResultKind.go, '/settings'),
      ),
    ];
  }

  List<_PaletteEntry> _actions(CommandPaletteStrings s) {
    return [
      _PaletteEntry(
        id: 'action:updates',
        icon: Icons.cloud_sync_outlined,
        title: s.actionCheckUpdates,
        subtitle: s.actionCheckUpdatesSubtitle,
        searchText: _matchText((t) => t.actionCheckUpdates),
        result: const DesktopPaletteResult(DesktopPaletteResultKind.checkUpdates),
      ),
      _PaletteEntry(
        id: 'action:reader-settings',
        icon: Icons.chrome_reader_mode_outlined,
        title: s.actionReaderSettings,
        subtitle: s.actionReaderSettingsSubtitle,
        searchText: _matchText((t) => t.actionReaderSettings),
        result: DesktopPaletteResult(
          DesktopPaletteResultKind.readerSettings,
          s.readerSettingsQuery,
        ),
      ),
      _PaletteEntry(
        id: 'action:refresh',
        icon: Icons.refresh_rounded,
        title: s.actionRefresh,
        subtitle: s.actionRefreshSubtitle,
        searchText: _matchText((t) => t.actionRefresh),
        result: const DesktopPaletteResult(DesktopPaletteResultKind.refresh),
      ),
    ];
  }

  List<_PaletteGroup> _buildGroups(
    BuildContext context,
    CommandPaletteStrings s,
  ) {
    final query = _query.trim();
    final shell = ShellStrings.of(context);
    final downloadedGroups =
        ref.watch(desktopDownloadedGroupsProvider).valueOrNull ??
            const <DownloadedMangaGroup>[];
    final groups = <_PaletteGroup>[];

    List<_PaletteEntry> filter(List<_PaletteEntry> all, {int? limit}) {
      final List<_PaletteEntry> result;
      if (query.isEmpty) {
        result = all;
      } else {
        final scored = <({_PaletteEntry entry, int score})>[];
        for (final entry in all) {
          final score = fuzzyScore(entry.searchText ?? entry.title, query);
          if (score > 0) scored.add((entry: entry, score: score));
        }
        scored.sort((a, b) {
          final byScore = b.score.compareTo(a.score);
          if (byScore != 0) return byScore;
          return a.entry.title
              .toLowerCase()
              .compareTo(b.entry.title.toLowerCase());
        });
        result = [for (final item in scored) item.entry];
      }
      if (limit == null || result.length <= limit) return result;
      return result.take(limit).toList();
    }

    if (query.isEmpty) {
      final history = ref.watch(searchHistoryProvider);
      final recent = [
        for (final value in history.take(5))
          _PaletteEntry(
            id: 'recent:$value',
            icon: Icons.history_rounded,
            title: value,
            subtitle: s.recentSearchSubtitle,
            result: DesktopPaletteResult(
              DesktopPaletteResultKind.catalogSearch,
              value,
            ),
          ),
      ];
      if (recent.isNotEmpty) {
        groups.add(_PaletteGroup(s.groupRecentSearches, recent));
      }
    }

    if (query.isNotEmpty) {
      final library =
          ref.watch(libraryProvider).valueOrNull ?? const <LibraryEntry>[];
      final libraryEntries = filter([
        for (final entry in library)
          _PaletteEntry(
            id: 'library:${entry.mangaId.toInt()}',
            icon: Icons.menu_book_rounded,
            title: _titleOf(entry.name, entry.rusName),
            subtitle: s.openMangaSubtitle,
            searchText: '${entry.name} ${entry.rusName} ${entry.slugUrl}',
            result: DesktopPaletteResult(
              DesktopPaletteResultKind.openManga,
              '/manga/${entry.slugUrl}',
            ),
          ),
      ], limit: 8);
      if (libraryEntries.isNotEmpty) {
        groups.add(_PaletteGroup(s.groupLibrary, libraryEntries));
      }

      final languageCode = s.isRu ? 'ru' : 'en';
      final downloadedEntries = filter([
        for (final group in downloadedGroups)
          _PaletteEntry(
            id: 'download:${group.mangaId.toInt()}',
            icon: Icons.download_for_offline_outlined,
            title: _titleOf(group.name, group.rusName),
            subtitle: Plural.chapters(group.chapters.length, languageCode),
            searchText: '${group.name} ${group.rusName} ${group.slugUrl}',
            result: DesktopPaletteResult(
              DesktopPaletteResultKind.openManga,
              '/manga/${group.slugUrl}',
            ),
          ),
      ], limit: 6);
      if (downloadedEntries.isNotEmpty) {
        groups.add(_PaletteGroup(s.groupDownloads, downloadedEntries));
      }

      if (!ContentFilter.isBlockedText(query)) {
        groups.add(_PaletteGroup(s.groupCatalog, [
          _PaletteEntry(
            id: 'catalog:$query',
            icon: Icons.search_rounded,
            title: s.searchCatalogFor(query),
            subtitle: s.searchCatalogSubtitle,
            result: DesktopPaletteResult(
              DesktopPaletteResultKind.catalogSearch,
              query,
            ),
          ),
        ]));
      }
    }

    final screenEntries = filter(_screens(shell));
    if (screenEntries.isNotEmpty) {
      groups.add(_PaletteGroup(s.groupScreens, screenEntries));
    }

    final actionEntries = filter(_actions(s));
    if (actionEntries.isNotEmpty) {
      groups.add(_PaletteGroup(s.groupActions, actionEntries));
    }

    return groups;
  }

  @override
  Widget build(BuildContext context) {
    final s = CommandPaletteStrings.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final surface = dark ? context.tokens.surfaceCard : theme.colorScheme.surface;
    final border = dark
        ? context.tokens.borderStrong
        : const Color(0xFFD6D8CF);
    final primaryText =
        dark ? context.tokens.textPrimary : theme.colorScheme.onSurface;
    final secondaryText =
        dark ? context.tokens.textSecondary : theme.colorScheme.onSurfaceVariant;

    final groups = _buildGroups(context, s);
    final entries = <_PaletteEntry>[];
    for (final group in groups) {
      entries.addAll(group.entries);
    }
    _entries = entries;
    final selectedIndex =
        entries.isEmpty ? -1 : _selectedIndex.clamp(0, entries.length - 1);

    final size = MediaQuery.sizeOf(context);
    final topOffset = (size.height * 0.08).clamp(24.0, 96.0).toDouble();
    final maxPanelHeight =
        (size.height - topOffset - 24).clamp(240.0, 560.0).toDouble();
    final panelWidth = (size.width - 32).clamp(280.0, 640.0).toDouble();

    return Focus(
      focusNode: _panelFocus,
      onKeyEvent: _handleKeyEvent,
      child: Material(
        type: MaterialType.transparency,
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: EdgeInsets.only(top: topOffset),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: panelWidth,
                maxHeight: maxPanelHeight,
              ),
              child: Material(
                color: surface,
                elevation: 16,
                shadowColor:
                    Colors.black.withValues(alpha: dark ? 0.55 : 0.22),
                surfaceTintColor: Colors.transparent,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTokens.radiusLg),
                  side: BorderSide(color: border),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildInput(s, dark, primaryText, secondaryText),
                    Container(
                      height: 1,
                      color: border.withValues(alpha: dark ? 0.9 : 0.6),
                    ),
                    Flexible(
                      child: entries.isEmpty
                          ? _buildEmpty(s, primaryText, secondaryText)
                          : _buildResults(
                              groups,
                              selectedIndex,
                              dark,
                              primaryText,
                              secondaryText,
                            ),
                    ),
                    Container(
                      height: 1,
                      color: border.withValues(alpha: dark ? 0.9 : 0.6),
                    ),
                    _buildFooter(s, dark, secondaryText),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInput(
    CommandPaletteStrings s,
    bool dark,
    Color primaryText,
    Color secondaryText,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          Icon(Icons.search_rounded, size: 18, color: secondaryText),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _controller,
              focusNode: _inputFocus,
              autofocus: true,
              maxLines: 1,
              textInputAction: TextInputAction.search,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: primaryText,
              ),
              cursorColor: context.tokens.accent,
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                hintText: s.hint,
                hintStyle: TextStyle(
                  fontSize: 14,
                  color: secondaryText.withValues(alpha: 0.8),
                ),
              ),
              onChanged: _onQueryChanged,
              onSubmitted: (_) => _activateSelected(),
            ),
          ),
          if (_controller.text.isNotEmpty)
            IconButton(
              tooltip: s.clearSearch,
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded, size: 17, color: secondaryText),
              onPressed: _clearQuery,
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: _keyHint(
                '$desktopModifierLabel K',
                dark,
                secondaryText,
              ),
            ),
        ],
      ),
    );
  }

  Widget _keyHint(String label, bool dark, Color secondaryText) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: dark ? context.tokens.surfaceDeep : const Color(0xFFEDEFE4),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: dark ? context.tokens.borderStrong : const Color(0xFFD6D8CF),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: secondaryText,
          height: 1.1,
        ),
      ),
    );
  }

  Widget _buildEmpty(
    CommandPaletteStrings s,
    Color primaryText,
    Color secondaryText,
  ) {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.search_off_rounded, size: 34, color: secondaryText),
          const SizedBox(height: 12),
          Text(
            s.emptyTitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: primaryText,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            s.emptySubtitle,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: secondaryText),
          ),
        ],
      ),
    );
  }

  Widget _buildResults(
    List<_PaletteGroup> groups,
    int selectedIndex,
    bool dark,
    Color primaryText,
    Color secondaryText,
  ) {
    var position = 0;
    final children = <Widget>[];
    for (final group in groups) {
      children.add(_buildGroupHeader(group.title, secondaryText));
      for (final entry in group.entries) {
        final index = position++;
        final key = _itemKeys.putIfAbsent(entry.id, () => GlobalKey());
        children.add(
          _buildEntry(
            entry,
            key,
            selected: index == selectedIndex,
            index: index,
            dark: dark,
            primaryText: primaryText,
            secondaryText: secondaryText,
          ),
        );
      }
    }
    return SingleChildScrollView(
      controller: _scrollController,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _buildGroupHeader(String title, Color color) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 6),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.7,
          color: color,
        ),
      ),
    );
  }

  Widget _buildEntry(
    _PaletteEntry entry,
    GlobalKey key, {
    required bool selected,
    required int index,
    required bool dark,
    required Color primaryText,
    required Color secondaryText,
  }) {
    final row = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (!selected) setState(() => _selectedIndex = index);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _activate(entry),
        child: AnimatedContainer(
          key: key,
          duration: AppTokens.fast,
          curve: Curves.easeOutCubic,
          margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? context.tokens.accent.withValues(alpha: dark ? 0.24 : 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? context.tokens.accent.withValues(alpha: 0.55)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Icon(
                entry.icon,
                size: 18,
                color: selected ? primaryText : secondaryText,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: primaryText,
                      ),
                    ),
                    if (entry.subtitle != null) ...[
                      const SizedBox(height: 1),
                      Text(
                        entry.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: secondaryText),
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

    return Semantics(
      button: true,
      selected: selected,
      label: entry.subtitle == null
          ? entry.title
          : '${entry.title}, ${entry.subtitle}',
      child: ExcludeSemantics(child: row),
    );
  }

  Widget _buildFooter(CommandPaletteStrings s, bool dark, Color secondaryText) {
    Widget hint(String keys, String label) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _keyHint(keys, dark, secondaryText),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(fontSize: 10.5, color: secondaryText),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
      child: Wrap(
        spacing: 16,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          hint('\u2191 \u2193', s.footerMove),
          hint('Enter', s.footerOpen),
          hint('Esc', s.footerClose),
        ],
      ),
    );
  }
}
