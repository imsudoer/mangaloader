import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/src/rust/api/model_manager.dart' as rust_models;
import 'package:path_provider/path_provider.dart';

Future<String> appModelsDirectory() async {
  final dir = await getApplicationDocumentsDirectory();
  return '${dir.path}/models';
}

Future<String> appColoringCacheDirectory() async {
  final dir = await getApplicationDocumentsDirectory();
  return '${dir.path}/coloring_cache';
}

class ModelManagerService extends ChangeNotifier {
  String? modelsDir;
  List<rust_models.ModelInfo> models = const [];

  final Map<String, double> _progress = {};
  final Map<String, bool> _downloading = {};
  final Map<String, bool> _failed = {};
  final Map<String, bool> _cancelRequested = {};
  final Map<String, StreamSubscription<rust_models.ModelDownloadProgress>>
      _subscriptions = {};

  Future<void>? _loadFuture;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> ensureLoaded() {
    return _loadFuture ??= _loadInternal();
  }

  Future<void> _loadInternal() async {
    try {
      final dir = modelsDir ?? await appModelsDirectory();
      modelsDir = dir;
      final loaded = await rust_models.listModels(modelsDir: dir);
      models = loaded;
    } catch (error) {
      debugPrint('Model list unavailable: $error');
    }
    _notify();
  }

  Future<void> refresh() async {
    _loadFuture = null;
    await ensureLoaded();
  }

  rust_models.ModelInfo? infoFor(String modelId) {
    for (final model in models) {
      if (model.id == modelId) return model;
    }
    return null;
  }

  bool isInstalled(String modelId) => infoFor(modelId)?.installed == true;
  bool isDownloading(String modelId) => _downloading[modelId] == true;
  bool hasFailed(String modelId) => _failed[modelId] == true;
  double progressFor(String modelId) => _progress[modelId] ?? 0.0;

  Future<void> download(String modelId) async {
    if (_downloading[modelId] == true) return;
    final dir = modelsDir ?? await appModelsDirectory();
    modelsDir = dir;
    _failed.remove(modelId);
    _cancelRequested[modelId] = false;
    _progress[modelId] = 0.0;
    _downloading[modelId] = true;
    _notify();

    final completer = Completer<void>();
    _subscriptions[modelId] = rust_models
        .downloadModel(modelsDir: dir, modelId: modelId)
        .listen(
      (progress) {
        final total = progress.totalBytes.toDouble();
        final downloaded = progress.downloadedBytes.toDouble();
        _progress[modelId] = total <= 0
            ? 0.0
            : (downloaded / total).clamp(0.0, 1.0).toDouble();
        if (progress.done) _progress[modelId] = 1.0;
        _notify();
      },
      onError: (Object error) {
        if (_cancelRequested[modelId] != true) {
          _failed[modelId] = true;
        }
        _downloading.remove(modelId);
        _progress.remove(modelId);
        _subscriptions.remove(modelId);
        _notify();
        if (!completer.isCompleted) completer.complete();
      },
      onDone: () async {
        _downloading.remove(modelId);
        _progress.remove(modelId);
        _subscriptions.remove(modelId);
        await refresh();
        if (!completer.isCompleted) completer.complete();
      },
      cancelOnError: false,
    );
    await completer.future;
  }

  void cancelDownload(String modelId) {
    _cancelRequested[modelId] = true;
    rust_models.cancelModelDownload(modelId: modelId);
  }

  Future<void> deleteModel(String modelId) async {
    final dir = modelsDir ?? await appModelsDirectory();
    modelsDir = dir;
    rust_models.deleteModel(modelsDir: dir, modelId: modelId);
    _failed.remove(modelId);
    await refresh();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final subscription in _subscriptions.values) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    super.dispose();
  }
}

final modelManagerProvider = ChangeNotifierProvider<ModelManagerService>((ref) {
  final service = ModelManagerService();
  unawaited(service.ensureLoaded());
  ref.onDispose(service.dispose);
  return service;
});

