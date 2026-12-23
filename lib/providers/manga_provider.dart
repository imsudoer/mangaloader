import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/src/rust/api/models.dart';

import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/utils/title_match.dart';

Future<void> _clearUpdateMark(Ref ref, int mangaId) async {
  try {
    await rust_storage.clearMangaUpdateMark(mangaId: mangaId);
    ref.invalidate(libraryUpdateMarksProvider);
  } catch (_) {}
}

final mangaDetailsProvider = FutureProvider.family<MangaDetails, String>((ref, slugUrl) async {
  if (ContentFilter.isBlockedText(slugUrl)) {
    throw Exception('Контент недоступен в соответствии с требованиями законодательства РФ');
  }
  try {
    final details = await rust_api.getMangaDetails(slugUrl: slugUrl);
    if (ContentFilter.isBlockedDetails(details)) {
      throw Exception('Контент недоступен в соответствии с требованиями законодательства РФ');
    }
    // Cache to SQLite for offline access
    await rust_storage.saveManga(manga: details);
    await _clearUpdateMark(ref, details.id);
    return details;
  } catch (e) {
    if (ContentFilter.isBlockedText(slugUrl)) {
      rethrow;
    }
    // Fallback to SQLite cached manga when offline
    final cached = await rust_storage.getCachedManga(slugUrl: slugUrl);
    if (cached != null && !ContentFilter.isBlockedDetails(cached)) {
      await _clearUpdateMark(ref, cached.id);
      return cached;
    }
    rethrow;
  }
});

final mangaChaptersProvider = FutureProvider.family<List<Chapter>, String>((ref, slugUrl) async {
  if (ContentFilter.isBlockedText(slugUrl)) {
    return const [];
  }
  try {
    final chapters = await rust_api.getChapters(slugUrl: slugUrl);
    final cachedManga = await rust_storage.getCachedManga(slugUrl: slugUrl);
    if (cachedManga != null) {
      if (chapters.isNotEmpty) {
        await rust_storage.cacheChapters(mangaId: cachedManga.id, chapters: chapters);
      } else {
        final cached = await rust_storage.getCachedChapters(mangaId: cachedManga.id);
        if (cached.isNotEmpty) return cached;
      }
    }
    return chapters;
  } catch (e) {
    // Offline / Network error fallback: try reading cached & downloaded chapters from SQLite
    final cachedManga = await rust_storage.getCachedManga(slugUrl: slugUrl);
    if (cachedManga != null) {
      final cachedChaps = await rust_storage.getCachedChapters(mangaId: cachedManga.id);
      if (cachedChaps.isNotEmpty) {
        return cachedChaps;
      }
    }
    rethrow;
  }
});

final mangaCommentsProvider = FutureProvider.family<CommentsData, int>((ref, mangaId) async {
  try {
    return await rust_api.getMangaComments(mangaId: mangaId, page: 1);
  } catch (_) {
    return const CommentsData(root: [], replies: [], hasNextPage: false, page: 1);
  }
});

final mangaRelationsProvider = FutureProvider.family<List<MangaRelationItem>, String>((ref, slugUrl) async {
  if (ContentFilter.isBlockedText(slugUrl)) {
    return const [];
  }
  try {
    final items = await rust_api.getMangaRelations(slugUrl: slugUrl);
    return items
        .where((i) => !ContentFilter.isBlockedSearchResult(i.manga))
        .toList();
  } catch (_) {
    return const [];
  }
});

/// Drops relations whose details route returns 404. MangaLib keeps relation rows
/// and SEO pages for removed titles, but not the manga API data.
final availableMangaRelationsProvider =
    FutureProvider.family<List<MangaRelationItem>, String>((ref, slugUrl) async {
  final relations = await ref.watch(mangaRelationsProvider(slugUrl).future);
  if (relations.isEmpty) return relations;

  final available = await Future.wait(
    relations.map((relation) async {
      final slug = relation.manga.slugUrl;
      if (slug.isEmpty) return false;
      try {
        await rust_api.getMangaDetails(slugUrl: slug);
        return true;
      } catch (error) {
        // Only a 404 hides a title; timeouts and server errors keep it.
        return !_looksMissing(error);
      }
    }),
  );

  return [
    for (var index = 0; index < relations.length; index++)
      if (available[index]) relations[index],
  ];
});

bool _looksMissing(Object error) {
  final text = error.toString().toLowerCase();
  return text.contains('404') ||
      text.contains('not found') ||
      text.contains('не найдено');
}

final mangaSimilarProvider = FutureProvider.family<List<MangaSimilarItem>, String>((ref, slugUrl) async {
  if (ContentFilter.isBlockedText(slugUrl)) {
    return const [];
  }
  try {
    final items = await rust_api.getMangaSimilar(slugUrl: slugUrl);
    return items
        .where((i) => !ContentFilter.isBlockedSearchResult(i.manga))
        .toList();
  } catch (_) {
    return const [];
  }
});

final mangaConstantsProvider = FutureProvider<MangaConstants>((ref) async {
  try {
    return await rust_api.getConstants();
  } catch (_) {
    return const MangaConstants(
      types: [],
      statuses: [],
      scanlateStatuses: [],
      ageRestrictions: [],
      formats: [],
      genres: [],
      tags: [],
    );
  }
});

/// Identifies the catalog entry whose alternate formats should be looked up.
class AlternateEditionsQuery {
  final int id;
  final String title;
  final EditionKind kind;

  const AlternateEditionsQuery({
    required this.id,
    required this.title,
    required this.kind,
  });

  @override
  bool operator ==(Object other) =>
      other is AlternateEditionsQuery &&
      other.id == id &&
      other.title == title &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(id, title, kind);
}

/// Finds the same story published in another format (a manga next to its light
/// novel, for instance). Relations cover most cases, but MangaLib does not link
/// every such pair, so the catalog is also queried by title and compared.
final alternateEditionsProvider = FutureProvider.autoDispose
    .family<List<MangaSearchResult>, AlternateEditionsQuery>((ref, query) async {
  if (query.title.trim().isEmpty || ContentFilter.isBlockedText(query.title)) {
    return const [];
  }
  try {
    final results = await rust_api.searchManga(query: query.title);
    return ContentFilter.filterSearchResults(results).where((m) {
      if (m.id == query.id) return false;
      final kind = editionKindOf(m.mangaType);
      if (kind == EditionKind.other || kind == query.kind) return false;
      final title = primaryTitle(
        name: m.name,
        rusName: m.rusName,
        engName: m.engName,
      );
      return isSameStoryTitles(title, query.title);
    }).toList();
  } catch (_) {
    return const [];
  }
});
