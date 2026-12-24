import 'package:mangaloader/providers/library_provider.dart'
    show LibraryTagIndex;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/utils/fuzzy_search.dart';

enum LibrarySortMode { recent, title, rating, progress, chapters }

List<LibraryEntry> filterAndSortLibrary({
  required List<LibraryEntry> allEntries,
  required ListType? filterType,
  required String query,
  required LibraryTagIndex tagIndex,
  required Set<String> activeTags,
  required Map<int, MangaUpdateMark> updateMarks,
  required bool onlyWithNew,
  required LibrarySortMode sortMode,
}) {
  // Copy first: the provider state list must never be reordered in place.
  var list = List<LibraryEntry>.of(allEntries);
  if (filterType != null) {
    list = list.where((entry) => entry.listType == filterType).toList();
  }
  if (activeTags.isNotEmpty) {
    list = list
        .where((entry) => tagIndex.matchesAny(entry.mangaId.toInt(), activeTags))
        .toList();
  }
  if (onlyWithNew) {
    list = list
        .where(
          (entry) =>
              (updateMarks[entry.mangaId.toInt()]?.newChaptersCount.toInt() ??
                  0) >
              0,
        )
        .toList();
  }
  final trimmedQuery = query.trim();
  if (trimmedQuery.isNotEmpty) {
    list = list
        .where(
          (entry) =>
              fuzzyScore(entry.name, trimmedQuery) > 0 ||
              fuzzyScore(entry.rusName, trimmedQuery) > 0,
        )
        .toList();
  }

  switch (sortMode) {
    case LibrarySortMode.recent:
      break;
    case LibrarySortMode.title:
      list.sort((a, b) {
        final titleA = a.rusName.isNotEmpty ? a.rusName : a.name;
        final titleB = b.rusName.isNotEmpty ? b.rusName : b.name;
        return titleA.compareTo(titleB);
      });
      break;
    case LibrarySortMode.rating:
      list.sort((a, b) {
        final ratingA = double.tryParse(a.ratingAverage) ?? 0.0;
        final ratingB = double.tryParse(b.ratingAverage) ?? 0.0;
        return ratingB.compareTo(ratingA);
      });
      break;
    case LibrarySortMode.progress:
      list.sort((a, b) {
        final progressA =
            a.totalChapters > 0 ? a.readChapters / a.totalChapters : 0.0;
        final progressB =
            b.totalChapters > 0 ? b.readChapters / b.totalChapters : 0.0;
        return progressB.compareTo(progressA);
      });
      break;
    case LibrarySortMode.chapters:
      list.sort((a, b) => b.totalChapters.compareTo(a.totalChapters));
      break;
  }
  return list;
}
