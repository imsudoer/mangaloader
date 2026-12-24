import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/services/content_filter.dart';

final libraryProvider = StateNotifierProvider<LibraryNotifier, AsyncValue<List<LibraryEntry>>>((ref) {
  final notifier = LibraryNotifier();
  notifier.loadAll();
  return notifier;
});

/// Storage key used by `addToList` / `removeFromList` for a given list type.
String listTypeToStorageKey(ListType type) => switch (type) {
      ListType.reading => 'reading',
      ListType.planToRead => 'plan_to_read',
      ListType.completed => 'completed',
      ListType.dropped => 'dropped',
      ListType.favorites => 'favorites',
      ListType.onHold => 'on_hold',
    };

/// Library membership index, rebuilt once per library change instead of once
/// per rendered card.
final libraryListTypeIndexProvider = Provider<Map<int, ListType>>((ref) {
  final entries = ref.watch(libraryProvider).valueOrNull;
  if (entries == null) return const {};
  return {
    for (final entry in entries) entry.mangaId.toInt(): entry.listType,
  };
});

/// Library membership of a single catalog title.
///
/// Exposes only the list type so that a grid of cards rebuilds when a title
/// enters, leaves or moves inside the library instead of on every library
/// mutation. The selector compares [ListType] values, which are stable.
final mangaListTypeProvider = Provider.autoDispose.family<ListType?, int>(
  (ref, mangaId) =>
      ref.watch(libraryListTypeIndexProvider.select((index) => index[mangaId])),
);

/// Manga ids that keep at least one downloaded chapter on disk.
final downloadedMangaIdsProvider = FutureProvider<Set<int>>((ref) async {
  final chapters = await rust_storage.getAllDownloadedChapters();
  return chapters.map((chapter) => chapter.mangaId.toInt()).toSet();
});

class LibraryTagIndex {
  final List<String> tags;
  final Map<int, List<String>> tagsByManga;
  final Map<String, Set<int>> mangaIdsByTag;

  const LibraryTagIndex({
    required this.tags,
    required this.tagsByManga,
    required this.mangaIdsByTag,
  });

  static const LibraryTagIndex empty = LibraryTagIndex(
    tags: [],
    tagsByManga: {},
    mangaIdsByTag: {},
  );

  List<String> tagsFor(int mangaId) => tagsByManga[mangaId] ?? const [];

  bool matchesAny(int mangaId, Set<String> selected) {
    if (selected.isEmpty) return true;
    for (final tag in selected) {
      if (mangaIdsByTag[tag]?.contains(mangaId) ?? false) return true;
    }
    return false;
  }
}

/// Library-scoped tag index: tag names for chips, ids per tag for filtering
/// and tags per title for card badges.
final libraryTagsProvider = FutureProvider<LibraryTagIndex>((ref) async {
  final entries = ref.watch(libraryProvider).valueOrNull ?? const <LibraryEntry>[];
  final libraryIds = entries.map((e) => e.mangaId.toInt()).toSet();
  if (libraryIds.isEmpty) return LibraryTagIndex.empty;

  final tagNames = await rust_storage.getAllCustomTags();
  final sets = await Future.wait(
    tagNames.map((tag) async {
      final ids = await rust_storage.getMangaIdsByTag(tagName: tag);
      return MapEntry(
        tag,
        ids.map((id) => id.toInt()).where(libraryIds.contains).toSet(),
      );
    }),
  );

  final visibleTags = <String>[];
  final tagsByManga = <int, List<String>>{};
  final mangaIdsByTag = <String, Set<int>>{};
  for (final entry in sets) {
    if (entry.value.isEmpty) continue;
    visibleTags.add(entry.key);
    mangaIdsByTag[entry.key] = entry.value;
    for (final mangaId in entry.value) {
      (tagsByManga[mangaId] ??= <String>[]).add(entry.key);
    }
  }
  return LibraryTagIndex(
    tags: visibleTags,
    tagsByManga: tagsByManga,
    mangaIdsByTag: mangaIdsByTag,
  );
});

/// Chapters released since the last library check, keyed by manga id.
/// Marks live in SQLite so they survive restarts until the title is opened.
final libraryUpdateMarksProvider =
    FutureProvider<Map<int, MangaUpdateMark>>((ref) async {
  ref.watch(libraryProvider);
  final marks = await rust_storage.getMangaUpdateMarks();
  return {
    for (final mark in marks)
      if (mark.newChaptersCount.toInt() > 0)
        mark.mangaId.toInt(): mark,
  };
});

class LibraryNotifier extends StateNotifier<AsyncValue<List<LibraryEntry>>> {
  LibraryNotifier({Future<List<LibraryEntry>> Function()? loader})
      : _loader = loader ?? rust_storage.getAllLibraryManga,
        super(const AsyncValue.loading());

  final Future<List<LibraryEntry>> Function() _loader;
  int _loadGeneration = 0;

  Future<void> loadAll() async {
    final generation = ++_loadGeneration;
    final previous = state.valueOrNull;
    if (previous == null) {
      state = const AsyncValue.loading();
    }
    try {
      final entries = await _loader();
      if (!mounted || generation != _loadGeneration) return;
      state = AsyncValue.data(ContentFilter.filterLibraryEntries(entries));
    } catch (e, st) {
      if (!mounted || generation != _loadGeneration) return;
      state = previous != null
          ? AsyncValue.data(previous)
          : AsyncValue.error(e, st);
    }
  }

  Future<void> addToList(int mangaId, String listType, {String? slug}) async {
    await rust_storage.addToList(mangaId: mangaId, listType: listType);
    await loadAll();
    if (slug != null && slug.isNotEmpty) {
      final statusId = switch (listType) {
        'reading' => 1,
        'plan_to_read' => 2,
        'dropped' => 3,
        'completed' => 4,
        'favorites' => 5,
        'on_hold' => 6,
        _ => 1,
      };
      try {
        await rust_api.setMangaBookmark(mediaSlug: slug, statusId: statusId);
      } catch (_) {}
    }
  }

  Future<void> removeFromList(int mangaId, String listType) async {
    await rust_storage.removeFromList(mangaId: mangaId, listType: listType);
    await loadAll();
  }
}
