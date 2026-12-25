import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart' hide DownloadProgress;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:mangaloader/l10n/strings/downloads_strings.dart';
import 'package:mangaloader/providers/download_provider.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/src/rust/api/cbz_export.dart' as rust_cbz;
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/services/download_queue_service.dart';
import 'package:mangaloader/services/local_file_shelf.dart';
import 'package:mangaloader/services/update_checker.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/desktop/desktop_widgets.dart';
import 'package:mangaloader/l10n/strings/desktop_strings.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/widgets/glass_scrollbar.dart';
import 'package:mangaloader/widgets/empty_state.dart';
import 'package:mangaloader/utils/fuzzy_search.dart';
import 'package:mangaloader/utils/tab_reselect.dart';
import 'package:mangaloader/widgets/shell_back_scope.dart';

typedef _ChapterEntry = ({DownloadedMangaGroup group, DownloadedChapterInfo chapter});

class DownloadsPage extends ConsumerStatefulWidget {
  const DownloadsPage({super.key, this.reselect});

  final TabReselectSignal? reselect;

  @override
  ConsumerState<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends ConsumerState<DownloadsPage>
    with ShellBackHandler {
  List<DownloadedMangaGroup> _mangaGroups = [];
  List<LocalCbzFile> _localFiles = const [];
  bool _loading = true;
  String _searchQuery = '';
  String _sortBy = 'title'; // 'title', 'chapters', 'size', 'recent'
  final Map<int, bool> _groupAscending = {};
  final Set<int> _expandedDesktopGroups = {};
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  bool _selectionMode = false;
  final Set<String> _selectedChapterKeys = {};
  final Set<String> _brokenChapters = {};
  bool _checkingFiles = false;
  List<DownloadQueueItem> _queueItems = DownloadQueueService.instance.items;
  bool _queuePaused = DownloadQueueService.instance.isPaused;

  @override
  void initState() {
    super.initState();
    widget.reselect?.addListener(_onReselect);
    DownloadQueueService.instance.queue.addListener(_syncQueueItems);
    DownloadQueueService.instance.paused.addListener(_syncPaused);
    LocalFileShelf.changes.addListener(_onLocalFilesChanged);
    _loadDownloaded();
    _loadLocalFiles();
  }

  @override
  void didUpdateWidget(covariant DownloadsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.reselect, oldWidget.reselect)) {
      oldWidget.reselect?.removeListener(_onReselect);
      widget.reselect?.addListener(_onReselect);
    }
  }

  @override
  void dispose() {
    widget.reselect?.removeListener(_onReselect);
    _scrollController.dispose();
    _searchController.dispose();
    DownloadQueueService.instance.queue.removeListener(_syncQueueItems);
    DownloadQueueService.instance.paused.removeListener(_syncPaused);
    LocalFileShelf.changes.removeListener(_onLocalFilesChanged);
    super.dispose();
  }

  void _onReselect() {
    unawaited(reselectOrRefresh(_scrollController, _refreshDownloads));
  }

  Future<void> _refreshDownloads() async {
    await _loadDownloaded(silent: true);
    await _loadLocalFiles();
  }

  void _onLocalFilesChanged() {
    _loadLocalFiles();
  }

  Future<void> _loadLocalFiles() async {
    final files = await LocalFileShelf.load();
    if (!mounted) return;
    setState(() => _localFiles = files);
  }

  Future<void> _pickLocalFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['cbz', 'zip'],
    );
    final path = result?.files.single.path;
    if (path != null) await _openLocalFile(path);
  }

  Future<void> _openLocalFile(String path) async {
    try {
      final file = await LocalFileShelf.registerOpen(path);
      if (!mounted) return;
      await context.push(LocalFileShelf.routeFor(file));
    } catch (error) {
      debugPrint('Unable to open local archive $path: $error');
    }
  }

  void _syncPaused() {
    if (!mounted) return;
    final next = DownloadQueueService.instance.isPaused;
    if (next == _queuePaused) return;
    setState(() => _queuePaused = next);
  }

  void _syncQueueItems() {
    if (!mounted) return;
    final next = DownloadQueueService.instance.items;
    if (identical(next, _queueItems)) return;
    setState(() => _queueItems = next);
  }

  int get _usedBytes =>
      _mangaGroups.fold<int>(0, (sum, group) => sum + group.totalSizeBytes.toInt());

  Future<void> _loadDownloaded({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final list = await rust_storage.getDownloadedMangaGroups();
      final filtered = !isRuStoreBuild
          ? list
          : list
              .where((g) =>
                  !ContentFilter.isBlockedText(g.name) &&
                  !ContentFilter.isBlockedText(g.rusName) &&
                  !ContentFilter.isBlockedText(g.slugUrl))
              .toList();
      final validKeys = <String>{
        for (final g in filtered)
          for (final ch in g.chapters) _chapterKey(ch),
      };
      if (mounted) {
        setState(() {
          _mangaGroups = filtered;
          _loading = false;
          _selectedChapterKeys.removeWhere((k) => !validKeys.contains(k));
          _brokenChapters.removeWhere((k) => !validKeys.contains(k));
          if (filtered.isEmpty) {
            _selectionMode = false;
          }
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _buildLocalFilesSection(DownloadsStrings s) {
    if (_localFiles.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.folder_open_rounded, size: 18, color: context.tokens.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                s.localFilesTitle,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ..._localFiles.map((file) {
          final details = <String>[
            if (file.author.isNotEmpty) file.author,
            if (file.pageCount > 0)
              s.localFileProgress(file.pageIndex + 1, file.pageCount),
          ];
          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: context.tokens.borderStrong, width: 1),
            ),
            child: ListTile(
              onTap: () => _openLocalFile(file.path),
              leading: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: context.tokens.accent.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.auto_stories_rounded, color: context.tokens.accent, size: 20),
              ),
              title: Text(
                file.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
              ),
              subtitle: details.isEmpty
                  ? null
                  : Text(
                      details.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: context.tokens.textSecondary, fontSize: 12),
                    ),
              trailing: PopupMenuButton<String>(
                tooltip: s.actions,
                color: context.tokens.surfaceRaised,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                onSelected: (value) {
                  if (value == 'remove') LocalFileShelf.remove(file.path);
                },
                itemBuilder: (ctx) => [
                  PopupMenuItem<String>(
                    value: 'remove',
                    child: Row(
                      children: [
                        const Icon(Icons.remove_circle_outline_rounded, size: 18),
                        const SizedBox(width: 8),
                        Text(s.removeFromLocalFiles),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
        const SizedBox(height: 8),
        const Divider(height: 1),
        const SizedBox(height: 16),
      ],
    );
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  String _groupTitle(DownloadedMangaGroup group) =>
      group.rusName.isNotEmpty ? group.rusName : group.name;

  /// Groups come from a LEFT JOIN, so a chapter downloaded before the manga row
  /// was cached has no slug; the folder name under `manga/` is the same slug.
  String _chapterSlug(DownloadedMangaGroup group, DownloadedChapterInfo chapter) {
    if (group.slugUrl.isNotEmpty) return group.slugUrl;
    final parts = chapter.downloadPath.replaceAll('\\', '/').split('/');
    return parts.length >= 2 ? parts[parts.length - 2] : '';
  }

  String _safeFileName(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    return cleaned.isEmpty ? 'chapter' : cleaned;
  }

  List<_ChapterEntry> _selectedChapterEntries() {
    final entries = <_ChapterEntry>[];
    for (final group in _mangaGroups) {
      for (final chapter in group.chapters) {
        if (_selectedChapterKeys.contains(_chapterKey(chapter))) {
          entries.add((group: group, chapter: chapter));
        }
      }
    }
    return entries;
  }

  List<_ChapterEntry> _groupEntries(DownloadedMangaGroup group) =>
      [for (final chapter in group.chapters) (group: group, chapter: chapter)];

  Future<T?> _withProgressDialog<T>(
    String message,
    Future<T> Function() action,
  ) async {
    if (!mounted) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    unawaited(showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          backgroundColor: context.tokens.surfaceRaised,
          content: Row(
            children: [
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(color: context.tokens.textPrimary),
                ),
              ),
            ],
          ),
        ),
      ),
    ));
    try {
      return await action();
    } finally {
      if (navigator.mounted) navigator.pop();
    }
  }

  Future<List<String>> _exportChaptersToDir(
    List<_ChapterEntry> entries,
    String targetDir,
  ) async {
    final appDir = await getApplicationDocumentsDirectory();
    final dir = Directory(targetDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final exported = <String>[];
    for (final entry in entries) {
      final chapter = entry.chapter;
      final slug = _chapterSlug(entry.group, chapter);
      if (slug.isEmpty) continue;
      final name =
          '${_safeFileName(_groupTitle(entry.group))} - v${chapter.volume} c${chapter.number}.cbz';
      final outputPath = '$targetDir${Platform.pathSeparator}$name';
      try {
        await rust_cbz.exportChapterAsCbz(
          mangaSlug: slug,
          volume: chapter.volume,
          number: chapter.number,
          appDir: appDir.path,
          outputPath: outputPath,
        );
        exported.add(outputPath);
      } catch (error) {
        debugPrint('Unable to export chapter ${chapter.volume}/${chapter.number}: $error');
      }
    }
    return exported;
  }

  Future<void> _shareChaptersAsCbz(List<_ChapterEntry> entries, bool isRu) async {
    if (entries.isEmpty) return;
    final s = DownloadsStrings(isRu);
    try {
      final tempDir = await getTemporaryDirectory();
      final exportDir = Directory('${tempDir.path}/cbz_share');
      if (await exportDir.exists()) {
        await exportDir.delete(recursive: true);
      }
      await exportDir.create(recursive: true);
      final exported = await _withProgressDialog(
        s.exportingCbz,
        () => _exportChaptersToDir(entries, exportDir.path),
      );
      if (exported == null || exported.isEmpty) {
        _showSnack(s.cbzExportFailed);
        return;
      }
      await SharePlus.instance.share(ShareParams(
        files: [for (final path in exported) XFile(path)],
        text: entries.length == 1 ? _groupTitle(entries.first.group) : null,
      ));
      final failed = entries.length - exported.length;
      if (failed > 0) {
        _showSnack(s.cbzPartialFailed(failed));
      }
    } catch (error) {
      debugPrint('Unable to share CBZ: $error');
      _showSnack(s.cbzExportFailed);
    }
  }

  Future<void> _saveChaptersAsCbz(List<_ChapterEntry> entries, bool isRu) async {
    if (entries.isEmpty) return;
    final s = DownloadsStrings(isRu);
    try {
      final targetDir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: s.saveCbz,
      );
      if (targetDir == null) return;
      final exported = await _withProgressDialog(
        s.exportingCbz,
        () => _exportChaptersToDir(entries, targetDir),
      );
      if (exported == null || exported.isEmpty) {
        _showSnack(s.cbzExportFailed);
        return;
      }
      final failed = entries.length - exported.length;
      final message = failed > 0
          ? s.cbzSavedWithFailures('${exported.length}', failed)
          : s.cbzSavedCount('${exported.length}');
      _showSnack(message);
    } catch (error) {
      debugPrint('Unable to save CBZ: $error');
      _showSnack(s.cbzExportFailed);
    }
  }

  /// Titles go through the fuzzy matcher (typos, Latin transliteration), while
  /// chapter numbers stay exact enough to find "12" inside a downloaded set.
  bool _groupMatches(DownloadedMangaGroup group, String query) {
    if (query.isEmpty) return true;
    if (fuzzyScore(group.rusName, query) > 0 ||
        fuzzyScore(group.name, query) > 0) {
      return true;
    }
    final normalized = normalizeForSearch(query);
    if (normalized.isEmpty) return true;
    return group.chapters.any((chapter) {
      final label = normalizeForSearch('${chapter.volume} ${chapter.number}');
      return label.contains(normalized);
    });
  }

  Future<void> _deleteChapter(DownloadedMangaGroup group, DownloadedChapterInfo ch, bool isRu) async {
    final s = DownloadsStrings(isRu);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tokens.surfaceRaised,
        title: Text(s.deleteChapterTitle, style: TextStyle(color: context.tokens.textStrong)),
        content: Text(
          s.deleteChapterMessage(ch.volume, ch.number),
          style: TextStyle(color: context.tokens.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade800),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.delete),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await rust_storage.deleteDownloadedChapter(
        mangaId: ch.mangaId,
        volume: ch.volume,
        number: ch.number,
      );
      await _loadDownloaded(silent: true);
    }
  }

  Future<void> _deleteManga(DownloadedMangaGroup group, bool isRu) async {
    final title = group.rusName.isNotEmpty ? group.rusName : group.name;
    final s = DownloadsStrings(isRu);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tokens.surfaceRaised,
        title: Text(s.deleteMangaTitle, style: TextStyle(color: context.tokens.textStrong)),
        content: Text(
          s.deleteMangaMessage('${group.chapters.length}', title, _formatBytes(group.totalSizeBytes.toInt())),
          style: TextStyle(color: context.tokens.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade800),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.deleteAll),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await rust_storage.deleteDownloadedManga(mangaId: group.mangaId);
      await _loadDownloaded(silent: true);
    }
  }

  String _chapterKey(DownloadedChapterInfo ch) =>
      '${ch.mangaId}:${ch.volume}:${ch.number}';

  void _enterSelectionMode(DownloadedChapterInfo? initial) {
    setState(() {
      _selectionMode = true;
      if (initial != null) {
        _selectedChapterKeys.add(_chapterKey(initial));
      }
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selectedChapterKeys.clear();
    });
  }

  void _toggleChapterSelection(DownloadedChapterInfo ch) {
    final key = _chapterKey(ch);
    setState(() {
      if (!_selectedChapterKeys.remove(key)) {
        _selectedChapterKeys.add(key);
      }
    });
  }

  bool _areAllGroupChaptersSelected(DownloadedMangaGroup group) {
    if (group.chapters.isEmpty) return false;
    return group.chapters.every((ch) => _selectedChapterKeys.contains(_chapterKey(ch)));
  }

  void _toggleGroupSelection(DownloadedMangaGroup group) {
    final allSelected = _areAllGroupChaptersSelected(group);
    setState(() {
      if (allSelected) {
        for (final ch in group.chapters) {
          _selectedChapterKeys.remove(_chapterKey(ch));
        }
      } else {
        for (final ch in group.chapters) {
          _selectedChapterKeys.add(_chapterKey(ch));
        }
      }
    });
  }

  bool _areAllVisibleSelected(List<DownloadedMangaGroup> groups) {
    var total = 0;
    for (final g in groups) {
      for (final ch in g.chapters) {
        total++;
        if (!_selectedChapterKeys.contains(_chapterKey(ch))) return false;
      }
    }
    return total > 0;
  }

  void _toggleSelectAllVisible(List<DownloadedMangaGroup> groups) {
    final allSelected = _areAllVisibleSelected(groups);
    setState(() {
      if (allSelected) {
        _selectedChapterKeys.clear();
      } else {
        for (final g in groups) {
          for (final ch in g.chapters) {
            _selectedChapterKeys.add(_chapterKey(ch));
          }
        }
      }
    });
  }

  Future<void> _deleteSelectedChapters(bool isRu) async {
    final selected = <DownloadedChapterInfo>[];
    for (final g in _mangaGroups) {
      for (final ch in g.chapters) {
        if (_selectedChapterKeys.contains(_chapterKey(ch))) {
          selected.add(ch);
        }
      }
    }
    if (selected.isEmpty) return;

    final s = DownloadsStrings(isRu);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tokens.surfaceRaised,
        title: Text(s.deleteSelectedTitle, style: TextStyle(color: context.tokens.textStrong)),
        content: Text(
          s.deleteSelectedMessage(selected.length),
          style: TextStyle(color: context.tokens.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade800),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    for (final ch in selected) {
      await rust_storage.deleteDownloadedChapter(
        mangaId: ch.mangaId,
        volume: ch.volume,
        number: ch.number,
      );
    }
    if (mounted) {
      setState(() {
        _selectedChapterKeys.clear();
        _selectionMode = false;
      });
    }
    await _loadDownloaded(silent: true);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(s.deletedSelectedCount(selected.length))),
    );
  }

  Future<void> _freeUpSpace(bool isRu) async {
    final s = DownloadsStrings(isRu);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tokens.surfaceRaised,
        title: Text(
          s.freeUpSpaceTitle,
          style: TextStyle(color: context.tokens.textStrong),
        ),
        content: Text(
          s.freeUpSpaceMessage,
          style: TextStyle(color: context.tokens.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: context.tokens.accent),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.cleanUp),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final result = await DownloadQueueService.instance.freeUpSpace();
    await _loadDownloaded(silent: true);
    if (!mounted) return;

    final message = result.deletedChapters == 0
        ? s.noReadChapters
        : s.deletedChapters('${result.deletedChapters}', _formatBytes(result.freedBytes));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _checkDownloadedFiles(bool isRu) async {
    if (_checkingFiles) return;
    final s = DownloadsStrings(isRu);
    final entries = <_ChapterEntry>[
      for (final group in _mangaGroups) ..._groupEntries(group),
    ];
    setState(() {
      _checkingFiles = true;
      _brokenChapters.clear();
    });
    var broken = 0;
    try {
      for (final entry in entries) {
        final chapter = entry.chapter;
        var ok = true;
        try {
          final pages = await rust_cbz.getCbzPageCount(cbzPath: chapter.downloadPath);
          if (pages <= 0) {
            ok = false;
          } else if (chapter.pageCount > 0 && pages != chapter.pageCount) {
            ok = false;
          }
        } catch (_) {
          ok = false;
        }
        if (!ok) {
          broken++;
          _brokenChapters.add(_chapterKey(chapter));
        }
      }
    } finally {
      if (mounted) setState(() => _checkingFiles = false);
    }
    _showSnack(
      broken == 0
          ? s.integrityAllOk(entries.length)
          : s.integrityFound(broken, entries.length),
    );
  }

  Future<void> _redownloadBroken(
    DownloadedMangaGroup group,
    DownloadedChapterInfo chapter,
    bool isRu,
  ) async {
    final s = DownloadsStrings(isRu);
    final slug = _chapterSlug(group, chapter);
    if (slug.isEmpty) {
      _showSnack(s.redownloadFailed);
      return;
    }
    try {
      await rust_storage.deleteDownloadedChapter(
        mangaId: chapter.mangaId,
        volume: chapter.volume,
        number: chapter.number,
      );
    } catch (error) {
      debugPrint('Unable to remove broken chapter: $error');
    }
    if (mounted) {
      setState(() => _brokenChapters.remove(_chapterKey(chapter)));
    }
    try {
      await DownloadQueueService.instance.enqueue(
        ref: ref,
        slugUrl: slug,
        mangaId: chapter.mangaId,
        chapters: [
          ChapterDownloadRequest(
            volume: chapter.volume,
            number: chapter.number,
            branchId: chapter.branchId,
          ),
        ],
      );
      _showSnack(s.redownloadQueued);
    } catch (error) {
      debugPrint('Unable to queue broken chapter: $error');
      _showSnack(s.redownloadFailed);
    }
    await _loadDownloaded(silent: true);
  }

  bool _isChapterActive(
    DownloadedMangaGroup group,
    DownloadedChapterInfo chapter,
  ) {
    for (final item in DownloadQueueService.instance.items) {
      if (item.mangaId == chapter.mangaId &&
          item.volume == chapter.volume &&
          item.number == chapter.number &&
          item.status != DownloadQueueStatus.completed &&
          item.status != DownloadQueueStatus.failed) {
        return true;
      }
    }
    final slug = _chapterSlug(group, chapter);
    for (final progress in ref.read(downloadProvider)) {
      if (progress.mangaSlug == slug &&
          progress.chapterVolume == chapter.volume &&
          progress.chapterNumber == chapter.number &&
          progress.state != DownloadState.completed &&
          progress.state != DownloadState.failed) {
        return true;
      }
    }
    return false;
  }

  Future<int?> _pickRecompressLevel(bool isRu) async {
    final s = DownloadsStrings(isRu);
    return showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.tokens.surfaceRaised,
        title: Text(
          s.recompressTitle,
          style: TextStyle(color: context.tokens.textStrong),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              s.recompressMessage,
              style: TextStyle(color: context.tokens.textPrimary, fontSize: 13),
            ),
            const SizedBox(height: 8),
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.compress_rounded, size: 20),
              title: Text(s.recompressBalanced, style: const TextStyle(fontSize: 13)),
              onTap: () => Navigator.pop(ctx, 1),
            ),
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.compress_rounded, size: 20),
              title: Text(s.recompressStrong, style: const TextStyle(fontSize: 13)),
              onTap: () => Navigator.pop(ctx, 2),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.cancel),
          ),
        ],
      ),
    );
  }

  Future<void> _recompressChapters(List<_ChapterEntry> entries, bool isRu) async {
    if (entries.isEmpty) return;
    final s = DownloadsStrings(isRu);
    final targets = <_ChapterEntry>[];
    for (final entry in entries) {
      if (!_isChapterActive(entry.group, entry.chapter)) {
        targets.add(entry);
      }
    }
    final skipped = entries.length - targets.length;
    if (targets.isEmpty) {
      _showSnack(s.recompressNothingActive);
      return;
    }
    final level = await _pickRecompressLevel(isRu);
    if (level == null || !mounted) return;

    final paths = [for (final entry in targets) entry.chapter.downloadPath];
    final progress = ValueNotifier<rust_cbz.RecompressProgress?>(null);
    final cancelRequested = ValueNotifier<bool>(false);
    final navigator = Navigator.of(context, rootNavigator: true);

    unawaited(showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          backgroundColor: context.tokens.surfaceRaised,
          title: Text(
            s.recompressProgressTitle,
            style: TextStyle(color: context.tokens.textStrong),
          ),
          content: ValueListenableBuilder<rust_cbz.RecompressProgress?>(
            valueListenable: progress,
            builder: (_, value, __) {
              final totalChapters = value?.totalChapters ?? targets.length;
              final finished = value?.chapterIndex ?? 0;
              final current = (finished + 1).clamp(1, totalChapters);
              final fraction = totalChapters > 0
                  ? (finished / totalChapters).clamp(0.0, 1.0)
                  : null;
              final pages = value?.done == true ? 0 : (value?.totalPages ?? 0);
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.recompressProgressText(
                      current,
                      totalChapters,
                      value?.currentPage.toInt() ?? 0,
                      pages.toInt(),
                    ),
                    style: TextStyle(
                      color: context.tokens.textPrimary,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    value: fraction,
                    minHeight: 6,
                    backgroundColor: context.tokens.border,
                    color: context.tokens.accent,
                  ),
                ],
              );
            },
          ),
          actions: [
            ValueListenableBuilder<bool>(
              valueListenable: cancelRequested,
              builder: (_, cancelling, __) => TextButton(
                onPressed: cancelling
                    ? null
                    : () {
                        cancelRequested.value = true;
                        rust_cbz.cancelRecompress();
                      },
                child: Text(s.cancel),
              ),
            ),
          ],
        ),
      ),
    ));

    try {
      final done = Completer<rust_cbz.RecompressProgress?>();
      final subscription = rust_cbz
          .recompressDownloadedChapters(cbzPaths: paths, level: level)
          .listen(
            (event) {
              progress.value = event;
              if (event.done && !done.isCompleted) done.complete(event);
            },
            onError: (Object error, StackTrace stackTrace) {
              if (!done.isCompleted) done.completeError(error, stackTrace);
            },
            onDone: () {
              if (!done.isCompleted) done.complete(progress.value);
            },
          );
      final result = await done.future;
      await subscription.cancel();

      if (result != null) {
        final freed = result.bytesBefore - result.bytesAfter;
        final freedText = _formatBytes(freed.toInt());
        String message;
        if (result.cancelled) {
          message = s.recompressCancelled(freedText);
        } else if (freed <= 0) {
          message = s.recompressNoGain;
        } else {
          message = s.recompressDone(freedText);
        }
        if (skipped > 0) {
          message = '$message · ${s.recompressSkippedCount(skipped)}';
        }
        await _loadDownloaded(silent: true);
        _showSnack(message);
      }
    } catch (error) {
      debugPrint('Unable to recompress chapters: $error');
      _showSnack(s.recompressFailed);
    } finally {
      if (navigator.mounted) navigator.pop();
      progress.dispose();
      cancelRequested.dispose();
    }
  }

  Future<void> _cancelQueue() async {
    ref.read(downloadProvider.notifier).cancelAll();
    final pending = [
      ...DownloadQueueService.instance.pendingItems,
      ...DownloadQueueService.instance.waitingForWifiItems,
    ];
    for (final item in pending) {
      await DownloadQueueService.instance.remove(item);
    }
  }

  String _queueStatusLabel(DownloadQueueItem item, bool isRu) {
    final s = DownloadsStrings(isRu);
    final attemptsSuffix =
        item.attempts > 1 ? s.attempt('${item.attempts}') : '';
    switch (item.status) {
      case DownloadQueueStatus.queued:
        if (_queuePaused) return '${s.statusPaused}$attemptsSuffix';
        return '${s.statusQueued}$attemptsSuffix';
      case DownloadQueueStatus.downloading:
        return '${s.statusDownloading}$attemptsSuffix';
      case DownloadQueueStatus.waitingForWifi:
        return '${s.statusWaitingForWifi}$attemptsSuffix';
      case DownloadQueueStatus.failed:
        final error = item.error;
        if (error == null || error.isEmpty) {
          return '${s.statusFailed}$attemptsSuffix';
        }
        return s.failedWithError(error);
      case DownloadQueueStatus.completed:
        return s.statusDone;
    }
  }

  String _downloadStateLabel(DownloadState state, bool isRu) {
    final s = DownloadsStrings(isRu);
    switch (state) {
      case DownloadState.queued:
        return s.stateQueued;
      case DownloadState.downloading:
        return s.stateDownloading;
      case DownloadState.waitingForNetwork:
        return s.stateWaitingForNetwork;
      case DownloadState.paused:
        return s.statePaused;
      case DownloadState.completed:
        return s.stateCompleted;
      case DownloadState.failed:
        return s.stateFailed;
    }
  }

  Widget _buildStorageCard(bool isRu, int limitMb) {
    final s = DownloadsStrings(isRu);
    final limitBytes = limitMb * 1024 * 1024;
    final usage = limitMb > 0
        ? (_usedBytes / limitBytes).clamp(0.0, 1.0)
        : null;
    final nearLimit = usage != null && usage >= 0.9;

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: context.tokens.borderStrong, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.sd_storage_rounded, size: 18, color: context.tokens.textPrimary),
                const SizedBox(width: 8),
                Text(
                  s.storage,
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: context.tokens.textStrong),
                ),
                const Spacer(),
                Text(
                  limitMb > 0
                      ? '${_formatBytes(_usedBytes)} / $limitMb MB'
                      : '${_formatBytes(_usedBytes)} · ${s.noLimit}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: nearLimit ? context.tokens.caution : context.tokens.textSecondary,
                  ),
                ),
              ],
            ),
            if (usage != null) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: usage,
                  minHeight: 6,
                  backgroundColor: context.tokens.border,
                  color: nearLimit ? context.tokens.caution : context.tokens.accent,
                ),
              ),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: _mangaGroups.isEmpty || _checkingFiles
                      ? null
                      : () => _checkDownloadedFiles(isRu),
                  icon: _checkingFiles
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.fact_check_outlined, size: 16),
                  label: Text(
                    s.checkFiles,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => _freeUpSpace(isRu),
                  icon: const Icon(Icons.cleaning_services_rounded, size: 16),
                  label: Text(
                    s.freeUpSpace,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildQueueSection(bool isRu, List<DownloadProgress> downloads) {
    if (_queueItems.isEmpty) return const [];
    final s = DownloadsStrings(isRu);

    final hasCompleted = _queueItems
        .any((item) => item.status == DownloadQueueStatus.completed);
    final activeCount = _queueItems
        .where((item) =>
            item.status == DownloadQueueStatus.queued ||
            item.status == DownloadQueueStatus.downloading)
        .length;
    final resumeAt = DownloadQueueService.instance.scheduleResumeAt;

    return [
      Row(
        children: [
          Expanded(
            child: Text(
              s.downloadQueue,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
          if (activeCount > 0)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: _queuePaused ? s.resumeQueue : s.pauseQueue,
              icon: Icon(
                _queuePaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                size: 20,
              ),
              onPressed: () => _queuePaused
                  ? DownloadQueueService.instance.resumeQueue()
                  : DownloadQueueService.instance.pauseQueue(),
            ),
          if (hasCompleted)
            TextButton(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () => DownloadQueueService.instance.clearCompleted(),
              child: Text(
                s.clearFinished,
                style: const TextStyle(fontSize: 11),
              ),
            ),
        ],
      ),
      const SizedBox(height: 8),
      if (_queuePaused)
        _buildQueueNotice(
          icon: Icons.pause_circle_outline_rounded,
          title: s.queuePaused,
          subtitle: s.queuePausedHint,
          color: context.tokens.textSecondary,
        )
      else if (resumeAt != null)
        _buildQueueNotice(
          icon: Icons.bedtime_rounded,
          title: s.queueScheduledHint,
          subtitle:
              '${resumeAt.hour.toString().padLeft(2, '0')}:${resumeAt.minute.toString().padLeft(2, '0')}',
          color: context.tokens.caution,
        ),
      if (_queuePaused || resumeAt != null) const SizedBox(height: 8),
      for (final item in _queueItems) _buildQueueTile(item, isRu, downloads),
      const Divider(height: 32),
    ];
  }

  Widget _buildQueueNotice({
    required IconData icon,
    required String title,
    required String subtitle,
    required Color color,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
        color: color.withValues(alpha: 0.06),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: color,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11,
                    color: context.tokens.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQueueTile(DownloadQueueItem item, bool isRu, List<DownloadProgress> downloads) {
    final s = DownloadsStrings(isRu);
    DownloadProgress? active;
    for (final progress in downloads) {
      if (progress.state == DownloadState.downloading &&
          progress.mangaSlug == item.slugUrl &&
          progress.chapterVolume == item.volume &&
          progress.chapterNumber == item.number) {
        active = progress;
        break;
      }
    }
    final fraction = active != null && active.totalPages > 0
        ? active.currentPage / active.totalPages
        : null;
    final IconData icon;
    final Color color;
    switch (item.status) {
      case DownloadQueueStatus.queued:
        icon = Icons.schedule_rounded;
        color = context.tokens.textSecondary;
      case DownloadQueueStatus.downloading:
        icon = Icons.downloading_rounded;
        color = context.tokens.accent;
      case DownloadQueueStatus.waitingForWifi:
        icon = Icons.wifi_off_rounded;
        color = context.tokens.caution;
      case DownloadQueueStatus.failed:
        icon = Icons.error_outline_rounded;
        color = context.tokens.error;
      case DownloadQueueStatus.completed:
        icon = Icons.check_circle_outline_rounded;
        color = context.tokens.accent;
    }

    final isFailed = item.status == DownloadQueueStatus.failed;
    final isDownloading = item.status == DownloadQueueStatus.downloading;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isFailed ? context.tokens.error.withValues(alpha: 0.5) : context.tokens.border,
          width: 1,
        ),
      ),
      child: ListTile(
        dense: true,
        leading: Icon(icon, size: 20, color: color),
        title: Text(
          '${item.slugUrl} · ${s.volumeShort} ${item.volume} ${s.chapterShort} ${item.number}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        subtitle: fraction != null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 4),
                  Text(
                    '${(fraction * 100).toInt()}% · ${active!.currentPage} / ${active.totalPages} ${s.pageShort}',
                    style: TextStyle(fontSize: 11, color: context.tokens.textSecondary),
                  ),
                  const SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: fraction,
                      minHeight: 4,
                      backgroundColor: context.tokens.border,
                      color: context.tokens.accent,
                    ),
                  ),
                ],
              )
            : Text(
                _queueStatusLabel(item, isRu),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: isFailed ? context.tokens.error : context.tokens.textSecondary,
                ),
              ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isFailed)
              IconButton(
                icon: const Icon(Icons.refresh_rounded, size: 20),
                tooltip: s.retry,
                onPressed: () => DownloadQueueService.instance.retry(item),
              ),
            if (!isDownloading)
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 18),
                tooltip: s.removeFromQueue,
                onPressed: () => DownloadQueueService.instance.remove(item),
              ),
          ],
        ),
      ),
    );
  }

  @override
  String get shellBackRoute => '/downloads';

  @override
  bool handleShellBack() {
    if (_selectionMode) {
      _exitSelectionMode();
      return true;
    }
    return scrollToTopIfNeeded(_scrollController);
  }

  @override
  Widget build(BuildContext context) {
    final downloads = ref.watch(downloadProvider);
    final isRu = Localizations.localeOf(context).languageCode == 'ru';
    final s = DownloadsStrings.of(context);
    final storageLimitMb = ref.watch(downloadsStorageLimitProvider);

    ref.listen<int>(downloadCompletionTickProvider, (_, __) => _loadDownloaded(silent: true));

    if (isDesktopPlatform) {
      ref.listen<int>(desktopRefreshProvider, (_, __) => _loadDownloaded());
    }

    // Filter & Sort manga groups
    final query = _searchQuery.trim();
    var filteredGroups =
        _mangaGroups.where((g) => _groupMatches(g, query)).toList();

    int relevance(DownloadedMangaGroup group) {
      if (query.isEmpty) return 0;
      return [
        fuzzyScore(group.rusName, query),
        fuzzyScore(group.name, query),
      ].reduce((a, b) => a > b ? a : b);
    }

    filteredGroups.sort((a, b) {
      if (query.isNotEmpty) {
        final byRelevance = relevance(b).compareTo(relevance(a));
        if (byRelevance != 0) return byRelevance;
      }
      if (_sortBy == 'chapters') {
        return b.chapters.length.compareTo(a.chapters.length);
      } else if (_sortBy == 'size') {
        return b.totalSizeBytes.compareTo(a.totalSizeBytes);
      } else if (_sortBy == 'recent') {
        final dateA = a.chapters.map((c) => c.downloadedAt).fold('', (p, e) => e.compareTo(p) > 0 ? e : p);
        final dateB = b.chapters.map((c) => c.downloadedAt).fold('', (p, e) => e.compareTo(p) > 0 ? e : p);
        return dateB.compareTo(dateA);
      } else {
        final titleA = a.rusName.isNotEmpty ? a.rusName : a.name;
        final titleB = b.rusName.isNotEmpty ? b.rusName : b.name;
        return titleA.toLowerCase().compareTo(titleB.toLowerCase());
      }
    });

    final sortOptions = [
      (id: 'title', label: s.sortByTitle),
      (id: 'chapters', label: s.sortByChapters),
      (id: 'size', label: s.sortBySize),
      (id: 'recent', label: s.sortByRecent),
    ];

    final allVisibleSelected = _areAllVisibleSelected(filteredGroups);

    return Scaffold(
        appBar: _selectionMode
            ? AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.close_rounded),
                  tooltip: s.cancel,
                  onPressed: _exitSelectionMode,
                ),
                title: Text(s.selectedCount(_selectedChapterKeys.length)),
                actions: [
                  IconButton(
                    icon: Icon(
                      allVisibleSelected
                          ? Icons.deselect_rounded
                          : Icons.select_all_rounded,
                    ),
                    tooltip: allVisibleSelected ? s.deselectAll : s.selectAll,
                    onPressed: filteredGroups.isEmpty
                        ? null
                        : () => _toggleSelectAllVisible(filteredGroups),
                  ),
                  IconButton(
                    icon: const Icon(Icons.ios_share_rounded),
                    tooltip: s.shareCbz,
                    onPressed: _selectedChapterKeys.isEmpty
                        ? null
                        : () => _shareChaptersAsCbz(_selectedChapterEntries(), isRu),
                  ),
                  IconButton(
                    icon: const Icon(Icons.compress_rounded),
                    tooltip: s.recompressAction,
                    onPressed: _selectedChapterKeys.isEmpty
                        ? null
                        : () => _recompressChapters(_selectedChapterEntries(), isRu),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      color: context.tokens.error,
                    ),
                    tooltip: s.delete,
                    onPressed: _selectedChapterKeys.isEmpty
                        ? null
                        : () => _deleteSelectedChapters(isRu),
                  ),
                ],
              )
            : AppBar(
                title: Text(s.title),
                actions: [
                  if (_mangaGroups.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.checklist_rounded),
                      tooltip: s.selectChapters,
                      onPressed: () => _enterSelectionMode(null),
                    ),
                  IconButton(
                    icon: const Icon(Icons.folder_open_rounded),
                    tooltip: s.openLocalFile,
                    onPressed: _pickLocalFile,
                  ),
                  if (_queueItems.any((item) => item.status == DownloadQueueStatus.failed))
                    IconButton(
                      icon: const Icon(Icons.restart_alt_rounded),
                      tooltip: s.retryAllFailed,
                      onPressed: () => DownloadQueueService.instance.retryAllFailed(),
                    ),
                  if (_queueItems.any((item) =>
                      item.status == DownloadQueueStatus.queued ||
                      item.status == DownloadQueueStatus.downloading))
                    IconButton(
                      icon: Icon(_queuePaused ? Icons.play_arrow_rounded : Icons.pause_rounded),
                      tooltip: _queuePaused ? s.resumeQueue : s.pauseQueue,
                      onPressed: () => _queuePaused
                          ? DownloadQueueService.instance.resumeQueue()
                          : DownloadQueueService.instance.pauseQueue(),
                    ),
                  if (downloads.isNotEmpty ||
                      _queueItems.any((item) =>
                          item.status == DownloadQueueStatus.queued ||
                          item.status == DownloadQueueStatus.downloading ||
                          item.status == DownloadQueueStatus.waitingForWifi))
                    IconButton(
                      icon: const Icon(Icons.cancel_rounded),
                      tooltip: s.cancel,
                      onPressed: _cancelQueue,
                    ),
                ],
              ),
        body: RefreshIndicator(
          onRefresh: _refreshDownloads,
          child: DesktopWidthLimit(
            maxWidth: DesktopLayout.tableMaxWidth,
            child: GlassScrollbar(
              controller: _scrollController,
              child: ListView(
                controller: _scrollController,
                padding: EdgeInsets.all(isDesktopPlatform ? 24 : 16),
                children: [
            _buildStorageCard(isRu, storageLimitMb),

            // Persistent queue: queued, waiting for Wi-Fi, failed and finished rows
            ..._buildQueueSection(isRu, downloads),

            // Active downloads section
            if (downloads.isNotEmpty) ...[
              Text(
                s.activeDownloads,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              ...downloads.map((d) {
                final fraction = d.totalPages > 0 ? d.currentPage / d.totalPages : null;
                return Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  title: Text('${d.mangaSlug} · ${s.volumeShort} ${d.chapterVolume} ${s.chapterShort} ${d.chapterNumber}'),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 6),
                      LinearProgressIndicator(value: fraction),
                      const SizedBox(height: 6),
                      Text(
                        fraction != null
                            ? '${(fraction * 100).toInt()}% · ${d.currentPage} / ${d.totalPages} ${s.pageShort} (${_downloadStateLabel(d.state, isRu)})'
                            : '${d.currentPage} / ${d.totalPages} ${s.pageShort} (${_downloadStateLabel(d.state, isRu)})',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ),
              );
              }),
              const Divider(height: 32),
            ],

            _buildLocalFilesSection(s),

            // Downloaded Manga Section Header with Search and Sort
            Row(
              children: [
                Expanded(
                  child: Text(
                    s.downloadedManga,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                TextButton.icon(
                  onPressed: _pickLocalFile,
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(s.openFile),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // Search and Sort controls
            if (_mangaGroups.isNotEmpty) ...[
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      decoration: InputDecoration(
                        hintText: s.searchHint,
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        filled: true,
                        fillColor: context.tokens.surfaceRaised,
                      ),
                      onChanged: (val) => setState(() => _searchQuery = val),
                    ),
                  ),
                  const SizedBox(width: 8),
                  PopupMenuButton<String>(
                    initialValue: _sortBy,
                    tooltip: s.sort,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    color: context.tokens.surfaceRaised,
                    onSelected: (val) => setState(() => _sortBy = val),
                    itemBuilder: (ctx) => sortOptions.map((opt) {
                      final isSel = _sortBy == opt.id;
                      return PopupMenuItem<String>(
                        value: opt.id,
                        child: Row(
                          children: [
                            Icon(
                              isSel ? Icons.check_circle_rounded : Icons.circle_outlined,
                              size: 16,
                              color: isSel ? context.tokens.accent : context.tokens.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              opt.label,
                              style: TextStyle(
                                color: isSel ? context.tokens.textStrong : context.tokens.textPrimary,
                                fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: context.tokens.surfaceRaised,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: context.tokens.borderStrong),
                      ),
                      child: Icon(Icons.sort_rounded, size: 20, color: context.tokens.textPrimary),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],

            if (_loading)
              const Center(child: Padding(padding: EdgeInsets.all(32), child: CircularProgressIndicator()))
            else if (_mangaGroups.isEmpty)
              Card(
                child: EmptyState(
                  icon: Icons.offline_pin_outlined,
                  title: s.noDownloads,
                  message: s.noDownloadsSubtitle,
                  actionLabel: s.emptyOpenCbz,
                  actionIcon: Icons.folder_open_rounded,
                  onAction: _pickLocalFile,
                  secondaryLabel: s.browseCatalog,
                  secondaryIcon: Icons.explore_rounded,
                  onSecondary: () => context.go('/search'),
                ),
              )
            else if (filteredGroups.isEmpty)
              EmptyState(
                icon: Icons.search_off_rounded,
                title: s.noMatches(_searchQuery),
                message: s.emptyNoMatchesSubtitle,
                actionLabel: s.clearSearch,
                actionIcon: Icons.clear_rounded,
                onAction: () {
                  _searchController.clear();
                  setState(() => _searchQuery = '');
                },
              )
            else if (isDesktopPlatform)
              _buildDesktopGroupsTable(filteredGroups, isRu)
            else
              ...filteredGroups.map((group) {
                final title = group.rusName.isNotEmpty ? group.rusName : group.name;
                final sizeStr = _formatBytes(group.totalSizeBytes.toInt());
                final isAsc = _groupAscending[group.mangaId] ?? true;

                // Sort chapters of this group
                var groupChapters = List<DownloadedChapterInfo>.from(group.chapters);
                groupChapters.sort((a, b) {
                  final volA = double.tryParse(a.volume) ?? 0.0;
                  final volB = double.tryParse(b.volume) ?? 0.0;
                  final numA = double.tryParse(a.number) ?? 0.0;
                  final numB = double.tryParse(b.number) ?? 0.0;
                  final compVol = volA.compareTo(volB);
                  if (compVol != 0) return compVol;
                  return numA.compareTo(numB);
                });

                if (!isAsc) {
                  groupChapters = groupChapters.reversed.toList();
                }

                return Card(
                  margin: const EdgeInsets.only(bottom: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: context.tokens.borderStrong, width: 1),
                  ),
                  child: Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      key: PageStorageKey(group.mangaId),
                      initiallyExpanded: _mangaGroups.length == 1,
                      tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 44,
                          height: 60,
                          child: group.coverUrl.isNotEmpty
                            ? CachedNetworkImage(
                                imageUrl: group.coverUrl,
                                httpHeaders: const {'Referer': 'https://mangalib.org/'},
                                fit: BoxFit.cover,
                                placeholder: (_, __) => Container(color: context.tokens.border),
                                errorWidget: (_, __, ___) => const Icon(Icons.broken_image, size: 20),
                              )
                            : Container(
                                color: context.tokens.border,
                                child: Icon(Icons.menu_book_rounded, color: context.tokens.accent),
                              ),
                        ),
                      ),
                      title: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: context.tokens.accent.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '${group.chapters.length} ${s.chapterCountShort}',
                                style: TextStyle(color: context.tokens.textPrimary, fontSize: 11, fontWeight: FontWeight.bold),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(sizeStr, style: TextStyle(color: context.tokens.textSecondary, fontSize: 12)),
                          ],
                        ),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.more_vert_rounded, size: 20),
                        tooltip: s.actions,
                        onPressed: () => _showMobileGroupSheet(group, isRu),
                      ),
                      children: [
                        const Divider(height: 1),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                          child: Row(
                            children: [
                              Text(
                                s.chaptersInOrder,
                                style: TextStyle(fontSize: 12, color: context.tokens.textSecondary, fontWeight: FontWeight.w600),
                              ),
                              const Spacer(),
                              if (_selectionMode)
                                TextButton(
                                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                                  onPressed: () => _toggleGroupSelection(group),
                                  child: Text(
                                    _areAllGroupChaptersSelected(group)
                                        ? s.deselectAll
                                        : s.selectAll,
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ),
                              TextButton.icon(
                                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                                onPressed: () {
                                  setState(() {
                                    _groupAscending[group.mangaId] = !isAsc;
                                  });
                                },
                                icon: Icon(isAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 14),
                                label: Text(
                                  isAsc ? s.ascending : s.descending,
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            ],
                          ),
                        ),
                        ...groupChapters.map((ch) {
                          final isSelected = _selectedChapterKeys.contains(_chapterKey(ch));
                          final isBroken = _brokenChapters.contains(_chapterKey(ch));
                          return ListTile(
                            dense: true,
                            selected: isSelected,
                            selectedTileColor: context.tokens.accent.withValues(alpha: 0.12),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                            onLongPress: () => _enterSelectionMode(ch),
                            onTap: _selectionMode
                                ? () => _toggleChapterSelection(ch)
                                : () => _openLocalChapter(ch),
                            leading: _selectionMode
                                ? Checkbox(
                                    value: isSelected,
                                    activeColor: context.tokens.accent,
                                    onChanged: (_) => _toggleChapterSelection(ch),
                                  )
                                : Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: isBroken
                                          ? context.tokens.error.withValues(alpha: 0.15)
                                          : context.tokens.accent.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Icon(
                                      isBroken ? Icons.error_outline_rounded : Icons.archive_outlined,
                                      color: isBroken ? context.tokens.error : context.tokens.textPrimary,
                                      size: 18,
                                    ),
                                  ),
                            title: Text(s.chapterLabel(ch.volume, ch.number), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                            subtitle: Text(
                              isBroken
                                  ? '${s.chapterMeta('${ch.pageCount}', ch.downloadedAt.split("T").first)} · ${s.chapterCorrupt}'
                                  : s.chapterMeta('${ch.pageCount}', ch.downloadedAt.split("T").first),
                              style: TextStyle(
                                fontSize: 11,
                                color: isBroken ? context.tokens.error : context.tokens.textSecondary,
                              ),
                            ),
                            trailing: _selectionMode
                                ? null
                                : Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (isBroken)
                                        IconButton(
                                          icon: const Icon(Icons.refresh_rounded, size: 18),
                                          tooltip: s.redownloadChapter,
                                          onPressed: () => _redownloadBroken(group, ch, isRu),
                                        ),
                                      IconButton.filledTonal(
                                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                                        tooltip: s.read,
                                        style: IconButton.styleFrom(
                                          backgroundColor: context.tokens.accent.withValues(alpha: 0.25),
                                          foregroundColor: context.tokens.textPrimary,
                                          minimumSize: const Size(32, 32),
                                          padding: EdgeInsets.zero,
                                        ),
                                        onPressed: () => _openLocalChapter(ch),
                                      ),
                                      const SizedBox(width: 4),
                                      IconButton(
                                        icon: const Icon(Icons.more_vert_rounded, size: 18),
                                        tooltip: s.actions,
                                        onPressed: () =>
                                            _showMobileChapterSheet(group, ch, isRu),
                                      ),
                                    ],
                                  ),
                          );
                        }),
                      ],
                    ),
                  ),
                );
              }),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<DownloadedChapterInfo> _sortedGroupChapters(DownloadedMangaGroup group) {
    final chapters = List<DownloadedChapterInfo>.from(group.chapters);
    chapters.sort((a, b) {
      final volA = double.tryParse(a.volume) ?? 0.0;
      final volB = double.tryParse(b.volume) ?? 0.0;
      final numA = double.tryParse(a.number) ?? 0.0;
      final numB = double.tryParse(b.number) ?? 0.0;
      final byVolume = volA.compareTo(volB);
      if (byVolume != 0) return byVolume;
      return numA.compareTo(numB);
    });
    return (_groupAscending[group.mangaId] ?? true)
        ? chapters
        : chapters.reversed.toList();
  }

  Widget _buildDesktopGroupsTable(
    List<DownloadedMangaGroup> groups,
    bool isRu,
  ) {
    final d = DesktopStrings(isRu);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: context.tokens.borderStrong, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DesktopTableHeader(
            children: [
              const SizedBox(width: 30),
              const SizedBox(width: 50),
              const SizedBox(width: 12),
              DesktopTableHeaderCell(label: d.columnTitle, flex: 5),
              DesktopTableHeaderCell(label: d.columnChapters, flex: 2),
              DesktopTableHeaderCell(label: d.columnSize, flex: 2),
              const SizedBox(width: 112),
            ],
          ),
          for (var index = 0; index < groups.length; index++) ...[
            if (index > 0) Divider(height: 1, color: context.tokens.border),
            _buildDesktopGroupRow(groups[index], isRu),
          ],
        ],
      ),
    );
  }

  Widget _buildDesktopGroupRow(DownloadedMangaGroup group, bool isRu) {
    final s = DownloadsStrings(isRu);
    final title = group.rusName.isNotEmpty ? group.rusName : group.name;
    final expanded = _expandedDesktopGroups.contains(group.mangaId);
    final chapters = _sortedGroupChapters(group);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DesktopHoverSurface(
          onTap: () => setState(() {
            if (!_expandedDesktopGroups.remove(group.mangaId)) {
              _expandedDesktopGroups.add(group.mangaId);
            }
          }),
          onSecondaryTapDown: (details) =>
              _showDesktopGroupMenu(group, details.globalPosition, isRu),
          builder: (context, hovered) {
            return AnimatedContainer(
              duration: AppTokens.fast,
              color: hovered
                  ? context.tokens.hoverSubtle
                  : Colors.transparent,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 30,
                    child: Icon(
                      expanded
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.keyboard_arrow_right_rounded,
                      size: 19,
                      color: context.tokens.textSecondary,
                    ),
                  ),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      width: 38,
                      height: 52,
                      child: group.coverUrl.isNotEmpty
                          ? CachedNetworkImage(
                              imageUrl: group.coverUrl,
                              httpHeaders: const {
                                'Referer': 'https://mangalib.org/',
                              },
                              fit: BoxFit.cover,
                              placeholder: (_, __) =>
                                  Container(color: context.tokens.border),
                              errorWidget: (_, __, ___) => Container(
                                color: context.tokens.border,
                                child: Icon(
                                  Icons.menu_book_rounded,
                                  size: 16,
                                  color: context.tokens.accent,
                                ),
                              ),
                            )
                          : Container(
                              color: context.tokens.border,
                              child: Icon(
                                Icons.menu_book_rounded,
                                size: 16,
                                color: context.tokens.accent,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 5,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: context.tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          group.slugUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: context.tokens.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text(
                      '${group.chapters.length} ${s.chapterCountShort}',
                      style: TextStyle(
                        fontSize: 12,
                        color: context.tokens.textPrimary,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text(
                      _formatBytes(group.totalSizeBytes.toInt()),
                      style: TextStyle(
                        fontSize: 12,
                        color: context.tokens.textSecondary,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 112,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (group.slugUrl.isNotEmpty)
                          IconButton(
                            tooltip: s.openDetails,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                            ),
                            onPressed: () =>
                                context.push('/manga/${group.slugUrl}'),
                          ),
                        IconButton(
                          tooltip: s.deleteAllChapters,
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                            color: context.tokens.error,
                          ),
                          onPressed: () => _deleteManga(group, isRu),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        if (expanded) _buildDesktopChapters(group, chapters, isRu),
      ],
    );
  }

  Widget _buildDesktopChapters(
    DownloadedMangaGroup group,
    List<DownloadedChapterInfo> chapters,
    bool isRu,
  ) {
    final s = DownloadsStrings(isRu);
    final ascending = _groupAscending[group.mangaId] ?? true;
    return Container(
      color: context.tokens.surfaceDeep.withValues(alpha: 0.5),
      padding: const EdgeInsets.fromLTRB(58, 2, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                s.chaptersInOrder,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: context.tokens.textSecondary,
                ),
              ),
              const Spacer(),
              if (_selectionMode)
                TextButton(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => _toggleGroupSelection(group),
                  child: Text(
                    _areAllGroupChaptersSelected(group)
                        ? s.deselectAll
                        : s.selectAll,
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () => setState(() {
                  _groupAscending[group.mangaId] = !ascending;
                }),
                icon: Icon(
                  ascending
                      ? Icons.arrow_upward_rounded
                      : Icons.arrow_downward_rounded,
                  size: 14,
                ),
                label: Text(
                  ascending ? s.ascending : s.descending,
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
          for (final chapter in chapters)
            _buildDesktopChapterRow(group, chapter, isRu),
        ],
      ),
    );
  }

  Widget _buildDesktopChapterRow(
    DownloadedMangaGroup group,
    DownloadedChapterInfo chapter,
    bool isRu,
  ) {
    final s = DownloadsStrings(isRu);
    final date = chapter.downloadedAt.split('T').first;
    final isSelected = _selectedChapterKeys.contains(_chapterKey(chapter));
    final isBroken = _brokenChapters.contains(_chapterKey(chapter));

    return DesktopHoverSurface(
      onTap: _selectionMode
          ? () => _toggleChapterSelection(chapter)
          : () => _openLocalChapter(chapter),
      onSecondaryTapDown: (details) => _showDesktopChapterMenu(
        group,
        chapter,
        details.globalPosition,
        isRu,
      ),
      builder: (context, hovered) {
        return Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: isSelected
                ? context.tokens.accent.withValues(alpha: 0.12)
                : (hovered
                    ? context.tokens.hoverSubtle
                    : Colors.transparent),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 28,
                child: _selectionMode
                    ? Checkbox(
                        value: isSelected,
                        activeColor: context.tokens.accent,
                        visualDensity: VisualDensity.compact,
                        onChanged: (_) => _toggleChapterSelection(chapter),
                      )
                    : Icon(
                        isBroken ? Icons.error_outline_rounded : Icons.archive_outlined,
                        size: 15,
                        color: isBroken ? context.tokens.error : context.tokens.textSecondary,
                      ),
              ),
              Expanded(
                child: Text(
                  s.chapterLabel(chapter.volume, chapter.number),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: context.tokens.textPrimary,
                  ),
                ),
              ),
              SizedBox(
                width: 96,
                child: Text(
                  '${chapter.pageCount} ${s.pageShort}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: context.tokens.textSecondary,
                  ),
                ),
              ),
              SizedBox(
                width: 110,
                child: Text(
                  date,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: context.tokens.textSecondary,
                  ),
                ),
              ),
              if (!_selectionMode) ...[
                if (isBroken)
                  IconButton(
                    tooltip: s.redownloadChapter,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 17,
                      color: context.tokens.caution,
                    ),
                    onPressed: () => _redownloadBroken(group, chapter, isRu),
                  ),
                IconButton(
                  tooltip: s.read,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  onPressed: () => _openLocalChapter(chapter),
                ),
                IconButton(
                  tooltip: s.deleteChapter,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 17,
                    color: context.tokens.error,
                  ),
                  onPressed: () => _deleteChapter(group, chapter, isRu),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  void _openLocalChapter(DownloadedChapterInfo chapter) {
    context.push(
      '/read-local?path=${Uri.encodeComponent(chapter.downloadPath)}',
    );
  }

  Future<void> _showDesktopGroupMenu(
    DownloadedMangaGroup group,
    Offset position,
    bool isRu,
  ) async {
    final s = DownloadsStrings(isRu);
    final d = DesktopStrings(isRu);
    final chapters = _sortedGroupChapters(group);
    final action = await showDesktopMenu<String>(
      context: context,
      globalPosition: position,
      items: [
        if (group.slugUrl.isNotEmpty)
          desktopMenuItem(
            value: 'details',
            icon: Icons.open_in_new_rounded,
            label: d.openDetails,
          ),
        if (chapters.isNotEmpty)
          desktopMenuItem(
            value: 'read',
            icon: Icons.play_arrow_rounded,
            label: d.openReader,
          ),
        if (chapters.isNotEmpty)
          desktopMenuItem(
            value: 'share',
            icon: Icons.ios_share_rounded,
            label: s.shareCbz,
          ),
        if (chapters.isNotEmpty)
          desktopMenuItem(
            value: 'save',
            icon: Icons.save_alt_rounded,
            label: s.saveCbz,
          ),
        if (chapters.isNotEmpty)
          desktopMenuItem(
            value: 'recompress',
            icon: Icons.compress_rounded,
            label: s.recompressAction,
          ),
        const PopupMenuDivider(),
        desktopMenuItem(
          value: 'delete',
          icon: Icons.delete_outline_rounded,
          label: s.deleteAllChapters,
          destructive: true,
        ),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'details') {
      await context.push('/manga/${group.slugUrl}');
    } else if (action == 'read' && chapters.isNotEmpty) {
      _openLocalChapter(chapters.first);
    } else if (action == 'share' && chapters.isNotEmpty) {
      await _shareChaptersAsCbz(_groupEntries(group), isRu);
    } else if (action == 'save' && chapters.isNotEmpty) {
      await _saveChaptersAsCbz(_groupEntries(group), isRu);
    } else if (action == 'recompress' && chapters.isNotEmpty) {
      await _recompressChapters(_groupEntries(group), isRu);
    } else if (action == 'delete') {
      await _deleteManga(group, isRu);
    }
  }

  Future<void> _showDesktopChapterMenu(
    DownloadedMangaGroup group,
    DownloadedChapterInfo chapter,
    Offset position,
    bool isRu,
  ) async {
    final s = DownloadsStrings(isRu);
    final d = DesktopStrings(isRu);
    final action = await showDesktopMenu<String>(
      context: context,
      globalPosition: position,
      items: [
        desktopMenuItem(
          value: 'read',
          icon: Icons.play_arrow_rounded,
          label: d.openReader,
        ),
        desktopMenuItem(
          value: 'select',
          icon: Icons.checklist_rounded,
          label: s.selectChapters,
        ),
        if (_brokenChapters.contains(_chapterKey(chapter)))
          desktopMenuItem(
            value: 'redownload',
            icon: Icons.refresh_rounded,
            label: s.redownloadChapter,
          ),
        desktopMenuItem(
          value: 'share',
          icon: Icons.ios_share_rounded,
          label: s.shareCbz,
        ),
        desktopMenuItem(
          value: 'save',
          icon: Icons.save_alt_rounded,
          label: s.saveCbz,
        ),
        desktopMenuItem(
          value: 'recompress',
          icon: Icons.compress_rounded,
          label: s.recompressAction,
        ),
        desktopMenuItem(
          value: 'delete',
          icon: Icons.delete_outline_rounded,
          label: s.deleteChapter,
          destructive: true,
        ),
      ],
    );
    if (!mounted || action == null) return;
    final entries = [(group: group, chapter: chapter)];
    if (action == 'read') {
      _openLocalChapter(chapter);
    } else if (action == 'select') {
      _enterSelectionMode(chapter);
    } else if (action == 'redownload') {
      await _redownloadBroken(group, chapter, isRu);
    } else if (action == 'share') {
      await _shareChaptersAsCbz(entries, isRu);
    } else if (action == 'save') {
      await _saveChaptersAsCbz(entries, isRu);
    } else if (action == 'recompress') {
      await _recompressChapters(entries, isRu);
    } else if (action == 'delete') {
      await _deleteChapter(group, chapter, isRu);
    }
  }

  Future<String?> _showMobileSheet({
    required String title,
    required List<Widget> Function(BuildContext sheetContext) children,
  }) {
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: context.tokens.surfaceRaised,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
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
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
              ),
              ...children(ctx),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showMobileGroupSheet(
    DownloadedMangaGroup group,
    bool isRu,
  ) async {
    final s = DownloadsStrings(isRu);
    final chapters = _sortedGroupChapters(group);
    final action = await _showMobileSheet(
      title: _groupTitle(group),
      children: (ctx) => [
        if (chapters.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.ios_share_rounded),
            title: Text(s.shareCbz),
            onTap: () => Navigator.pop(ctx, 'share'),
          ),
        if (chapters.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.save_alt_rounded),
            title: Text(s.saveCbz),
            onTap: () => Navigator.pop(ctx, 'save'),
          ),
        if (chapters.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.compress_rounded),
            title: Text(s.recompressAction),
            onTap: () => Navigator.pop(ctx, 'recompress'),
          ),
        if (group.slugUrl.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: Text(s.openDetails),
            onTap: () => Navigator.pop(ctx, 'details'),
          ),
        ListTile(
          leading: Icon(Icons.delete_outline_rounded, color: context.tokens.error),
          title: Text(
            s.deleteAllChapters,
            style: TextStyle(color: context.tokens.error),
          ),
          onTap: () => Navigator.pop(ctx, 'delete'),
        ),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'share') {
      await _shareChaptersAsCbz(_groupEntries(group), isRu);
    } else if (action == 'save') {
      await _saveChaptersAsCbz(_groupEntries(group), isRu);
    } else if (action == 'recompress') {
      await _recompressChapters(_groupEntries(group), isRu);
    } else if (action == 'details') {
      await context.push('/manga/${group.slugUrl}');
    } else if (action == 'delete') {
      await _deleteManga(group, isRu);
    }
  }

  Future<void> _showMobileChapterSheet(
    DownloadedMangaGroup group,
    DownloadedChapterInfo chapter,
    bool isRu,
  ) async {
    final s = DownloadsStrings(isRu);
    final entries = [(group: group, chapter: chapter)];
    final isBroken = _brokenChapters.contains(_chapterKey(chapter));
    final action = await _showMobileSheet(
      title: s.chapterLabel(chapter.volume, chapter.number),
      children: (ctx) => [
        if (isBroken)
          ListTile(
            leading: Icon(Icons.refresh_rounded, color: context.tokens.caution),
            title: Text(
              s.redownloadChapter,
              style: TextStyle(color: context.tokens.caution),
            ),
            onTap: () => Navigator.pop(ctx, 'redownload'),
          ),
        ListTile(
          leading: const Icon(Icons.ios_share_rounded),
          title: Text(s.shareCbz),
          onTap: () => Navigator.pop(ctx, 'share'),
        ),
        ListTile(
          leading: const Icon(Icons.save_alt_rounded),
          title: Text(s.saveCbz),
          onTap: () => Navigator.pop(ctx, 'save'),
        ),
        ListTile(
          leading: const Icon(Icons.compress_rounded),
          title: Text(s.recompressAction),
          onTap: () => Navigator.pop(ctx, 'recompress'),
        ),
        ListTile(
          leading: Icon(Icons.delete_outline_rounded, color: context.tokens.error),
          title: Text(
            s.deleteChapter,
            style: TextStyle(color: context.tokens.error),
          ),
          onTap: () => Navigator.pop(ctx, 'delete'),
        ),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'redownload') {
      await _redownloadBroken(group, chapter, isRu);
    } else if (action == 'share') {
      await _shareChaptersAsCbz(entries, isRu);
    } else if (action == 'save') {
      await _saveChaptersAsCbz(entries, isRu);
    } else if (action == 'recompress') {
      await _recompressChapters(entries, isRu);
    } else if (action == 'delete') {
      await _deleteChapter(group, chapter, isRu);
    }
  }
}
