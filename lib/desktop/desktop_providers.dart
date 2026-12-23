import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/providers/download_provider.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;

/// Incremented by the shell to move keyboard focus into the catalog search
/// field. A counter instead of a bool keeps repeated Ctrl+K presses working.
final desktopSearchFocusProvider = StateProvider<int>((ref) => 0);

/// Incremented by the shell on F5/Ctrl+R. Pages listen and reload their data
/// while keeping scroll position and filters intact.
final desktopRefreshProvider = StateProvider<int>((ref) => 0);

/// Persisted across route changes so the rail keeps the width the user chose.
final desktopRailCollapsedProvider = StateProvider<bool>((ref) => false);

/// One-shot query handed to the catalog page by the command palette. The page
/// clears it after applying so reopening the palette does not replay it.
final desktopCatalogSearchQueryProvider = StateProvider<String?>((ref) => null);

/// One-shot settings search handed to the settings page by the command palette.
final desktopSettingsSearchQueryProvider = StateProvider<String?>((ref) => null);

/// Downloaded title groups for the command palette. Auto-disposed so every
/// palette open reads the current disk state once instead of on each keystroke.
final desktopDownloadedGroupsProvider =
    FutureProvider.autoDispose<List<DownloadedMangaGroup>>((ref) async {
  ref.watch(downloadCompletionTickProvider);
  final groups = await rust_storage.getDownloadedMangaGroups();
  return ContentFilter.filterDownloadGroups(groups);
});
