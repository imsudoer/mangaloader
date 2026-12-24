import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/utils/library_filter.dart';

LibraryEntry entry(
  int id, {
  ListType type = ListType.reading,
  String name = '',
  String rusName = '',
  String rating = '7.0',
  int total = 10,
  int read = 5,
}) {
  return LibraryEntry(
    mangaId: id,
    slugUrl: 'slug-$id',
    name: name.isEmpty ? 'Name $id' : name,
    rusName: rusName.isEmpty ? 'Название $id' : rusName,
    coverUrl: 'https://example.com/$id.jpg',
    listType: type,
    addedAt: '2026-01-01',
    unreadCount: 0,
    ratingAverage: rating,
    totalChapters: total,
    readChapters: read,
  );
}

void main() {
  final tagIndex = LibraryTagIndex(
    tags: const ['fantasy', 'action'],
    tagsByManga: const {
      1: ['fantasy'],
      2: ['action'],
    },
    mangaIdsByTag: const {
      'fantasy': {1},
      'action': {2},
    },
  );

  List<LibraryEntry> filter(
    List<LibraryEntry> entries, {
    ListType? type,
    String query = '',
    Set<String> tags = const {},
    Map<int, MangaUpdateMark> marks = const {},
    bool onlyWithNew = false,
    LibrarySortMode sortMode = LibrarySortMode.recent,
  }) {
    return filterAndSortLibrary(
      allEntries: entries,
      filterType: type,
      query: query,
      tagIndex: tagIndex,
      activeTags: tags,
      updateMarks: marks,
      onlyWithNew: onlyWithNew,
      sortMode: sortMode,
    );
  }

  test('filters by list type without mutating the source list', () {
    final source = [
      entry(1),
      entry(2, type: ListType.planToRead),
      entry(3),
    ];
    final result = filter(source, type: ListType.reading);
    expect(result.map((e) => e.mangaId), [1, 3]);
    expect(source.map((e) => e.mangaId), [1, 2, 3]);
  });

  test('filters by tags, new chapters and fuzzy title query', () {
    final marks = {
      1: const MangaUpdateMark(
        mangaId: 1,
        newChaptersCount: 2,
        latestChapter: '10',
      ),
    };
    expect(
      filter([entry(1), entry(2)], tags: {'fantasy'}).map((e) => e.mangaId),
      [1],
    );
    expect(
      filter([entry(1), entry(2)], marks: marks, onlyWithNew: true)
          .map((e) => e.mangaId),
      [1],
    );
    expect(
      filter(
        [entry(1, rusName: 'Клинок'), entry(2, rusName: 'Тетрадь')],
        query: 'клин',
      ).map((e) => e.mangaId),
      [1],
    );
  });

  test('sorts by title, rating, progress and chapters', () {
    final source = [
      entry(1, rusName: 'Б', rating: '6', total: 20, read: 5),
      entry(2, rusName: 'А', rating: '9', total: 10, read: 10),
      entry(3, rusName: 'В', rating: '7', total: 30, read: 3),
    ];
    expect(
      filter(source, sortMode: LibrarySortMode.title).map((e) => e.mangaId),
      [2, 1, 3],
    );
    expect(
      filter(source, sortMode: LibrarySortMode.rating).map((e) => e.mangaId),
      [2, 3, 1],
    );
    expect(
      filter(source, sortMode: LibrarySortMode.progress).map((e) => e.mangaId),
      [2, 1, 3],
    );
    expect(
      filter(source, sortMode: LibrarySortMode.chapters).map((e) => e.mangaId),
      [3, 1, 2],
    );
  });
}
