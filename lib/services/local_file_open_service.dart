import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/services/local_file_shelf.dart';

/// Receives CBZ/ZIP archives handed over by Android through ACTION_VIEW or
/// ACTION_SEND. MainActivity copies the content URI into app storage first, so
/// the path stays readable after the temporary URI permission expires.
class LocalFileOpenService {
  static const MethodChannel _channel =
      MethodChannel('bshv.mangaloader.app/files');

  static GoRouter? _router;
  static bool _initialized = false;
  static bool _readyToNavigate = false;
  static final List<String> _pendingPaths = [];

  static Future<void> init() async {
    if (!Platform.isAndroid || _initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openFile' && call.arguments is String) {
        _enqueue(call.arguments as String);
      }
      return null;
    });
    try {
      final pending =
          await _channel.invokeListMethod<String>('consumePendingOpenFiles');
      if (pending != null) {
        for (final path in pending) {
          if (path.isNotEmpty) _pendingPaths.add(path);
        }
      }
    } catch (error) {
      debugPrint('Unable to read pending archive intents: $error');
    }
  }

  static void attachRouter(GoRouter router) {
    _router = router;
  }

  /// Called after the first frame so the router already drives a mounted app.
  static void processPending() {
    _readyToNavigate = true;
    _flush();
  }

  static void _enqueue(String path) {
    if (!_readyToNavigate || _router == null) {
      _pendingPaths.add(path);
      return;
    }
    _open(path);
  }

  static void _flush() {
    if (!_readyToNavigate || _router == null) return;
    while (_pendingPaths.isNotEmpty) {
      _open(_pendingPaths.removeAt(0));
    }
  }

  static void _open(String path) {
    final router = _router;
    if (router == null) {
      _pendingPaths.insert(0, path);
      return;
    }
    unawaited(_openAndNavigate(path, router));
  }

  static Future<void> _openAndNavigate(String path, GoRouter router) async {
    try {
      final file = await LocalFileShelf.registerOpen(path);
      router.push(LocalFileShelf.routeFor(file));
    } catch (error) {
      debugPrint('Unable to open local archive $path: $error');
    }
  }
}
