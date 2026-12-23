import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mangaloader/src/rust/api/cbz_export.dart' as rust_cbz;
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;

/// A loose CBZ/ZIP opened from file picker or another app.
class LocalCbzFile {
  const LocalCbzFile({
    required this.path,
    required this.title,
    required this.author,
    required this.pageIndex,
    required this.pageCount,
    required this.lastOpenedAt,
  });

  final String path;
  final String title;
  final String author;

  /// Zero-based page where the reader was left, zero when never scrolled.
  final int pageIndex;
  final int pageCount;
  final String lastOpenedAt;

  Map<String, dynamic> toJson() => {
        'path': path,
        'title': title,
        'author': author,
        'pageIndex': pageIndex,
        'pageCount': pageCount,
        'lastOpenedAt': lastOpenedAt,
      };

  factory LocalCbzFile.fromJson(Map<String, dynamic> json) {
    return LocalCbzFile(
      path: json['path'] is String ? json['path'] as String : '',
      title: json['title'] is String ? json['title'] as String : '',
      author: json['author'] is String ? json['author'] as String : '',
      pageIndex: json['pageIndex'] is num ? (json['pageIndex'] as num).toInt() : 0,
      pageCount: json['pageCount'] is num ? (json['pageCount'] as num).toInt() : 0,
      lastOpenedAt:
          json['lastOpenedAt'] is String ? json['lastOpenedAt'] as String : '',
    );
  }
}

/// Recently opened loose archives and their reading position, stored in the
/// settings table as one JSON array. Cached in memory because the reader writes
/// progress on every page change and the downloads list reads it back.
class LocalFileShelf {
  static const String _storageKey = 'local_cbz_files';
  static const int _maxEntries = 20;

  static final ValueNotifier<int> changes = ValueNotifier<int>(0);
  static List<LocalCbzFile>? _cache;

  static Future<List<LocalCbzFile>> load() async {
    final cached = _cache;
    if (cached != null) return List<LocalCbzFile>.unmodifiable(cached);

    final result = <LocalCbzFile>[];
    try {
      final raw = await rust_storage.getSetting(key: _storageKey);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! Map) continue;
            try {
              final entry =
                  LocalCbzFile.fromJson(Map<String, dynamic>.from(item));
              if (entry.path.isEmpty) continue;
              if (!File(entry.path).existsSync()) continue;
              result.add(entry);
            } catch (error) {
              debugPrint('Skipping unreadable local file entry: $error');
            }
          }
        }
      }
    } catch (error) {
      debugPrint('Unable to read local files shelf: $error');
    }
    result.sort((a, b) => b.lastOpenedAt.compareTo(a.lastOpenedAt));
    final trimmed =
        result.length > _maxEntries ? result.sublist(0, _maxEntries) : result;
    _cache = trimmed;
    return List<LocalCbzFile>.unmodifiable(trimmed);
  }

  /// Records the open before navigation, refreshing ComicInfo metadata and
  /// keeping the page where the file was last left.
  static Future<LocalCbzFile> registerOpen(String path) async {
    final current = await load();
    final existing = current.where((entry) => entry.path == path).toList();

    var title = '';
    var author = '';
    try {
      final info = await rust_cbz.getCbzComicInfo(cbzPath: path);
      title = info.title.trim();
      author = info.author.trim();
    } catch (error) {
      debugPrint('Unable to read ComicInfo for $path: $error');
    }
    if (title.isEmpty) title = _titleFromPath(path);

    final entry = LocalCbzFile(
      path: path,
      title: title.isEmpty ? path : title,
      author: author,
      pageIndex: existing.isNotEmpty ? existing.first.pageIndex : 0,
      pageCount: existing.isNotEmpty ? existing.first.pageCount : 0,
      lastOpenedAt: DateTime.now().toIso8601String(),
    );
    final next = <LocalCbzFile>[
      entry,
      for (final item in current)
        if (item.path != path) item,
    ];
    _cache = next.length > _maxEntries ? next.sublist(0, _maxEntries) : next;
    await _persist();
    return entry;
  }

  /// Ignored for files that were never registered, such as downloaded chapters
  /// opened through the reader route.
  static Future<void> saveProgress(
    String path,
    int pageIndex,
    int pageCount,
  ) async {
    final current = await load();
    final index = current.indexWhere((entry) => entry.path == path);
    if (index < 0) return;
    final entry = current[index];
    final clampedPage = pageCount > 0
        ? pageIndex.clamp(0, pageCount - 1).toInt()
        : pageIndex;
    if (entry.pageIndex == clampedPage && entry.pageCount == pageCount) {
      return;
    }
    final updated = LocalCbzFile(
      path: entry.path,
      title: entry.title,
      author: entry.author,
      pageIndex: clampedPage,
      pageCount: pageCount,
      lastOpenedAt: DateTime.now().toIso8601String(),
    );
    final next = List<LocalCbzFile>.from(current)..[index] = updated;
    _cache = next;
    await _persist();
  }

  static Future<void> remove(String path) async {
    final current = await load();
    final next = [
      for (final entry in current)
        if (entry.path != path) entry,
    ];
    if (next.length == current.length) return;
    _cache = next;
    await _persist();
  }

  static String routeFor(LocalCbzFile file) {
    final encoded = Uri.encodeComponent(file.path);
    return file.pageIndex > 0
        ? '/read-local?path=$encoded&page=${file.pageIndex}'
        : '/read-local?path=$encoded';
  }

  static String _titleFromPath(String path) {
    final base = path.replaceAll('\\', '/').split('/').last;
    final dot = base.lastIndexOf('.');
    final title = (dot > 0 ? base.substring(0, dot) : base).trim();
    return title.isEmpty ? base : title;
  }

  static Future<void> _persist() async {
    final list = _cache ?? const <LocalCbzFile>[];
    try {
      await rust_storage.setSetting(
        key: _storageKey,
        value: jsonEncode([for (final entry in list) entry.toJson()]),
      );
    } catch (error) {
      debugPrint('Unable to save local files shelf: $error');
    }
    changes.value++;
  }
}
