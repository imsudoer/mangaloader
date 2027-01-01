import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/services/model_manager_service.dart';
import 'package:mangaloader/src/rust/api/coloring.dart' as rust_coloring;

class ColoringPageJob {
  const ColoringPageJob({required this.loadBytes});

  final Future<Uint8List?> Function() loadBytes;
}

/// Runs code-based coloring in a sequential background queue and keeps the
/// on-disk page-hash cache indexable for reader overlays.
class ColoringService extends ChangeNotifier {
  static const int _memoryLimit = 24;

  String? _cacheDir;
  int revision = 0;
  bool running = false;
  bool cancelled = false;
  int completed = 0;
  int total = 0;
  int cacheSizeBytes = 0;
  bool hadErrors = false;

  bool _cancelRequested = false;
  bool _disposed = false;
  final Map<String, Uint8List> _memory = {};
  final List<String> _memoryOrder = [];

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<String> ensureCacheDir() async {
    final existing = _cacheDir;
    if (existing != null) return existing;
    final dir = await appColoringCacheDirectory();
    _cacheDir = dir;
    return dir;
  }

  void _remember(String path, Uint8List bytes) {
    _memory[path] = bytes;
    _memoryOrder.remove(path);
    _memoryOrder.add(path);
    while (_memoryOrder.length > _memoryLimit) {
      final evicted = _memoryOrder.removeAt(0);
      _memory.remove(evicted);
    }
  }

  Future<void> refreshCacheSize() async {
    try {
      final dir = await ensureCacheDir();
      final size = await rust_coloring.coloringCacheSize(cacheDir: dir);
      cacheSizeBytes = size.toInt();
    } catch (_) {
      cacheSizeBytes = 0;
    }
    _notify();
  }

  Future<Uint8List?> readCached({
    required Uint8List pageBytes,
    required List<rust_coloring.PaletteColor> palette,
  }) async {
    try {
      final dir = await ensureCacheDir();
      final path = await rust_coloring.coloringCachePath(
        cacheDir: dir,
        palette: palette,
        imageBytes: pageBytes,
      );
      final inMemory = _memory[path];
      if (inMemory != null) return inMemory;
      final file = File(path);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      _remember(path, bytes);
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List> colorizePreview({
    required Uint8List pageBytes,
    required List<rust_coloring.PaletteColor> palette,
  }) {
    return rust_coloring.colorizePage(
      imageBytes: pageBytes,
      palette: palette,
    );
  }

  Future<void> startQueue({
    required List<ColoringPageJob> jobs,
    required List<rust_coloring.PaletteColor> palette,
  }) async {
    if (running || jobs.isEmpty) return;
    running = true;
    cancelled = false;
    hadErrors = false;
    _cancelRequested = false;
    completed = 0;
    total = jobs.length;
    _notify();
    unawaited(_processQueue(jobs, palette));
  }

  Future<void> _processQueue(
    List<ColoringPageJob> jobs,
    List<rust_coloring.PaletteColor> palette,
  ) async {
    try {
      final dir = await ensureCacheDir();
      for (final job in jobs) {
        if (_cancelRequested) {
          cancelled = true;
          break;
        }
        Uint8List? original;
        try {
          original = await job.loadBytes();
        } catch (_) {
          original = null;
        }
        if (_cancelRequested) {
          cancelled = true;
          break;
        }
        if (original != null && original.isNotEmpty) {
          try {
            final path = await rust_coloring.coloringCachePath(
              cacheDir: dir,
              palette: palette,
              imageBytes: original,
            );
            Uint8List? colored = _memory[path];
            if (colored == null) {
              final file = File(path);
              if (await file.exists()) {
                final cached = await file.readAsBytes();
                if (cached.isNotEmpty) colored = cached;
              }
            }
            if (colored == null) {
              colored = await rust_coloring.colorizePageCached(
                cacheDir: dir,
                palette: palette,
                imageBytes: original,
              );
              _remember(path, colored);
            }
            revision++;
          } catch (error) {
            hadErrors = true;
            debugPrint('Coloring page failed: $error');
          }
        }
        completed++;
        _notify();
      }
    } finally {
      running = false;
      cancelled = _cancelRequested && completed < total;
      _cancelRequested = false;
      try {
        final dir = await ensureCacheDir();
        final size = await rust_coloring.coloringCacheSize(cacheDir: dir);
        cacheSizeBytes = size.toInt();
      } catch (_) {}
      _notify();
    }
  }

  void cancelQueue() {
    if (!running) return;
    _cancelRequested = true;
    _notify();
  }

  Future<void> clearCache() async {
    revision++;
    try {
      final dir = await ensureCacheDir();
      await rust_coloring.clearColoringCache(cacheDir: dir);
    } catch (_) {}
    _memory.clear();
    _memoryOrder.clear();
    cacheSizeBytes = 0;
    revision++;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

final coloringServiceProvider =
    ChangeNotifierProvider<ColoringService>((ref) {
  final service = ColoringService();
  unawaited(service.refreshCacheSize());
  ref.onDispose(service.dispose);
  return service;
});
