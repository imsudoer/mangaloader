import 'package:flutter/material.dart';
import 'package:mangaloader/l10n/strings/library_strings.dart';
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/widgets/mangalib_sync_dialog.dart';

class MangaLibSyncResult {
  const MangaLibSyncResult._({
    required this.imported,
    required this.cancelled,
    required this.error,
  });

  const MangaLibSyncResult.success(int imported)
      : this._(imported: imported, cancelled: false, error: null);
  const MangaLibSyncResult.cancelled()
      : this._(imported: 0, cancelled: true, error: null);
  const MangaLibSyncResult.failed(Object error)
      : this._(imported: 0, cancelled: false, error: error);

  final int imported;
  final bool cancelled;
  final Object? error;
}

/// Imports MangaLib bookmarks for every list status while showing a cancellable
/// stage progress dialog. The returned result never throws; callers decide how
/// to report success, cancellation or failure.
Future<MangaLibSyncResult> runMangaLibBookmarkSync({
  required BuildContext context,
  required int userId,
  required bool isRu,
}) async {
  final labels = LibraryStrings(isRu);
  final statuses = [
    (statusId: 1, listType: 'reading', label: labels.listTypeReading),
    (statusId: 2, listType: 'plan_to_read', label: labels.listTypePlanToRead),
    (statusId: 3, listType: 'dropped', label: labels.listTypeDropped),
    (statusId: 4, listType: 'completed', label: labels.listTypeCompleted),
    (statusId: 5, listType: 'favorites', label: labels.listTypeFavorites),
    (statusId: 6, listType: 'on_hold', label: labels.listTypeOnHold),
  ];

  final progress = ValueNotifier<MangaLibSyncProgress>(
    MangaLibSyncProgress(current: 0, total: statuses.length, label: statuses.first.label),
  );
  var cancelled = false;
  BuildContext? dialogContext;
  final dialogFuture = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      dialogContext = ctx;
      return MangaLibSyncDialog(
        progress: progress,
        isRu: isRu,
        onCancel: () {
          cancelled = true;
          Navigator.of(ctx).pop();
        },
      );
    },
  );

  try {
    var imported = 0;
    var step = 0;
    for (final status in statuses) {
      if (cancelled) break;
      step++;
      progress.value = MangaLibSyncProgress(
        current: step,
        total: statuses.length,
        label: status.label,
      );
      final bookmarks = await rust_api.getUserBookmarks(
        userId: userId,
        status: status.statusId,
      );
      if (cancelled) break;
      if (bookmarks.isNotEmpty) {
        final count = await rust_storage.bulkImportBookmarks(
          items: bookmarks,
          listType: status.listType,
        );
        imported += count.toInt();
      }
    }
    if (cancelled) return const MangaLibSyncResult.cancelled();
    return MangaLibSyncResult.success(imported);
  } catch (e) {
    return MangaLibSyncResult.failed(e);
  } finally {
    if (dialogContext != null && dialogContext!.mounted) {
      Navigator.of(dialogContext!).pop();
    }
    await dialogFuture;
    progress.dispose();
  }
}
