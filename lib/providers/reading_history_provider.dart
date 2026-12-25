import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/services/update_checker.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;

final historyProvider =
    FutureProvider.autoDispose<List<ReadingHistoryItem>>((ref) async {
  final items = await rust_storage.getReadingHistory(limit: 200, offset: 0);
  if (!isRuStoreBuild) return items;
  return items
      .where((i) =>
          !ContentFilter.isBlockedText(i.name) &&
          !ContentFilter.isBlockedText(i.rusName) &&
          !ContentFilter.isBlockedText(i.slugUrl))
      .toList();
});

final mangaHistoryProvider =
    FutureProvider.autoDispose.family<List<ChapterHistory>, int>((ref, mangaId) async {
  return rust_storage.getChapterHistory(mangaId: mangaId);
});
