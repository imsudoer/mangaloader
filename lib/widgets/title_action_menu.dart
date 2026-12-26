import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_widgets.dart';
import 'package:mangaloader/l10n/strings/desktop_strings.dart';
import 'package:mangaloader/l10n/strings/library_strings.dart';
import 'package:mangaloader/providers/continue_reading_provider.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/theme/app_tokens.dart';

enum _TitleAction {
  openDetails,
  read,
  addToLibrary,
  moveToList,
  removeFromContinue,
  select,
  removeFromLibrary,
}

typedef _ListOption = ({String key, String label, IconData icon, Color color});

List<_ListOption> _listOptions(LibraryStrings s) => [
      (
        key: 'reading',
        label: s.tabReading,
        icon: Icons.auto_stories_rounded,
        color: const Color(0xFF64B5F6),
      ),
      (
        key: 'plan_to_read',
        label: s.tabPlanToRead,
        icon: Icons.bookmark_rounded,
        color: const Color(0xFFFFB74D),
      ),
      (
        key: 'completed',
        label: s.tabCompleted,
        icon: Icons.check_circle_rounded,
        color: const Color(0xFF81C784),
      ),
      (
        key: 'favorites',
        label: s.tabFavorites,
        icon: Icons.favorite_rounded,
        color: const Color(0xFFF06292),
      ),
      (
        key: 'on_hold',
        label: s.tabOnHold,
        icon: Icons.pause_circle_outline_rounded,
        color: Colors.grey,
      ),
      (
        key: 'dropped',
        label: s.tabDropped,
        icon: Icons.delete_outline_rounded,
        color: Colors.redAccent,
      ),
    ];

/// Opens the shared title actions menu. Mobile long-press opens a sheet while
/// desktop right-click opens a menu at [globalPosition].
Future<void> showTitleActionMenu(
  BuildContext context,
  WidgetRef ref, {
  required String slugUrl,
  int? mangaId,
  required String title,
  String? volume,
  String? number,
  bool inContinueReading = false,
  VoidCallback? onSelect,
  Offset? globalPosition,
}) async {
  final entries = ref.read(libraryProvider).valueOrNull ?? const <LibraryEntry>[];
  final entry = mangaId == null
      ? null
      : entries.where((e) => e.mangaId.toInt() == mangaId).firstOrNull;
  final inLibrary = entry != null;
  final readVolume = volume ?? entry?.lastReadVolume;
  final readNumber = number ?? entry?.lastReadChapter;
  final canRead = readVolume != null &&
      readVolume.isNotEmpty &&
      readNumber != null &&
      readNumber.isNotEmpty;
  final continueItems = ref.read(continueReadingProvider).valueOrNull;
  final actuallyInContinueReading = inContinueReading ||
      (mangaId != null &&
          continueItems != null &&
          continueItems.any((item) => item.mangaId.toInt() == mangaId));

  final s = LibraryStrings.of(context);
  final d = DesktopStrings.of(context);
  final readLabel = actuallyInContinueReading || entry?.lastReadChapter != null
      ? d.continueReading
      : d.openReader;

  final items = <({_TitleAction action, IconData icon, String label, bool destructive})>[
    (action: _TitleAction.openDetails, icon: Icons.open_in_new_rounded, label: s.openTitle, destructive: false),
    if (canRead)
      (action: _TitleAction.read, icon: Icons.play_arrow_rounded, label: readLabel, destructive: false),
    if (inLibrary)
      (action: _TitleAction.moveToList, icon: Icons.drive_file_move_outline, label: s.moveToList, destructive: false)
    else
      (action: _TitleAction.addToLibrary, icon: Icons.bookmark_add_outlined, label: s.addToLibrary, destructive: false),
    if (actuallyInContinueReading)
      (action: _TitleAction.removeFromContinue, icon: Icons.remove_circle_outline_rounded, label: s.removeFromContinue, destructive: true),
    if (onSelect != null)
      (action: _TitleAction.select, icon: Icons.checklist_rounded, label: s.selectTitle, destructive: false),
    if (inLibrary)
      (action: _TitleAction.removeFromLibrary, icon: Icons.playlist_remove_rounded, label: s.removeFromLibrary, destructive: true),
  ];

  _TitleAction? action;
  if (isDesktopPlatform) {
    final box = context.findRenderObject() as RenderBox?;
    final fallbackPosition = box == null
        ? const Offset(40, 80)
        : box.localToGlobal(Offset(box.size.width / 2, box.size.height / 2));
    action = await showDesktopMenu<_TitleAction>(
      context: context,
      globalPosition: globalPosition ?? fallbackPosition,
      items: [
        for (final item in items)
          desktopMenuItem(
            value: item.action,
            icon: item.icon,
            label: item.label,
            destructive: item.destructive,
          ),
      ],
    );
  } else {
    action = await showModalBottomSheet<_TitleAction>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.tokens.surfaceRaised,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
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
              for (final item in items)
                ListTile(
                  leading: Icon(
                    item.icon,
                    color: item.destructive
                        ? context.tokens.error
                        : context.tokens.textPrimary,
                  ),
                  title: Text(
                    item.label,
                    style: TextStyle(
                      color: item.destructive
                          ? context.tokens.error
                          : context.tokens.textPrimary,
                    ),
                  ),
                  onTap: () => Navigator.pop(ctx, item.action),
                ),
            ],
          ),
        ),
      ),
    );
  }
  if (action == null || !context.mounted) return;

  await _handleTitleAction(
    context,
    ref,
    action: action,
    slugUrl: slugUrl,
    mangaId: mangaId,
    readVolume: readVolume,
    readNumber: readNumber,
    onSelect: onSelect,
  );
}

Future<void> _handleTitleAction(
  BuildContext context,
  WidgetRef ref, {
  required _TitleAction action,
  required String slugUrl,
  required int? mangaId,
  required String? readVolume,
  required String? readNumber,
  required VoidCallback? onSelect,
}) async {
  final s = LibraryStrings.of(context);
  switch (action) {
    case _TitleAction.openDetails:
      await context.push('/manga/$slugUrl');
    case _TitleAction.read:
      if (readVolume != null &&
          readVolume.isNotEmpty &&
          readNumber != null &&
          readNumber.isNotEmpty) {
        await context.push('/read/$slugUrl/$readVolume/$readNumber');
      }
    case _TitleAction.addToLibrary:
      try {
        final cached = await rust_storage.getCachedManga(slugUrl: slugUrl);
        var targetId = cached?.id;
        if (targetId == null) {
          final remote = await rust_api.getMangaDetails(slugUrl: slugUrl);
          await rust_storage.saveManga(manga: remote);
          targetId = remote.id;
        }
        await ref.read(libraryProvider.notifier).addToList(targetId, 'reading');
        if (context.mounted) _showSnack(context, s.addedToLibrary);
      } catch (_) {
        if (context.mounted) _showSnack(context, s.addToLibraryFailed);
      }
    case _TitleAction.moveToList:
      if (mangaId == null) return;
      final target = await _pickListType(context, s);
      if (target == null || !context.mounted) return;
      await ref.read(libraryProvider.notifier).addToList(mangaId, target);
      if (context.mounted) _showSnack(context, s.titlesMoved('1'));
    case _TitleAction.removeFromContinue:
      if (mangaId == null) return;
      try {
        await rust_storage.hideContinueReadingManga(mangaId: mangaId);
        ref.invalidate(continueReadingProvider);
        if (context.mounted) _showSnack(context, s.removedFromContinue);
      } catch (_) {
        if (context.mounted) _showSnack(context, s.removeFromContinueFailed);
      }
    case _TitleAction.select:
      onSelect?.call();
    case _TitleAction.removeFromLibrary:
      if (mangaId == null || !context.mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: context.tokens.surfaceRaised,
          title: Text(s.removeFromLibraryTitle),
          content: Text(s.removeFromLibraryMessage('1')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.cancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: context.tokens.error,
                foregroundColor: context.tokens.onAccent,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(s.remove),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      await ref.read(libraryProvider.notifier).removeFromList(mangaId, 'all');
      ref.invalidate(continueReadingProvider);
      if (context.mounted) _showSnack(context, s.removedFromLibrary('1'));
  }
}

Future<String?> _pickListType(BuildContext context, LibraryStrings s) {
  final options = _listOptions(s);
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
        children: [
          for (final option in options)
            SimpleDialogOption(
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
                    option.label,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: context.tokens.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.tokens.surfaceRaised,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Text(
                s.moveToList,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ),
            const Divider(height: 16),
            for (final option in options)
              ListTile(
                leading: Icon(option.icon, color: option.color),
                title: Text(option.label),
                onTap: () => Navigator.pop(ctx, option.key),
              ),
          ],
        ),
      ),
    ),
  );
}

void _showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
