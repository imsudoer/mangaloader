import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/l10n/strings/notification_strings.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:path_provider/path_provider.dart';

/// Keeps the Android "Continue reading" home widget in sync with the latest
/// reading progress and forwards taps back into the reader route.
class ContinueReadingWidgetService {
  static const MethodChannel _channel =
      MethodChannel('bshv.mangaloader.app/continue_widget');

  static GoRouter? _router;
  static bool _initialized = false;
  static bool _readyToNavigate = false;
  static bool _syncing = false;
  static bool _resyncRequested = false;
  static String? _lastSignature;
  static Map<String, String>? _pendingTarget;

  static Future<void> init() async {
    if (!Platform.isAndroid || _initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openContinueReading') {
        _receiveTarget(call.arguments);
      }
      return null;
    });
    try {
      final pending = await _channel.invokeMethod<dynamic>('consumePendingOpen');
      final target = _asTarget(pending);
      if (target != null) _pendingTarget = target;
    } catch (error) {
      debugPrint('Unable to read pending continue reading tap: $error');
    }
  }

  static void attachRouter(GoRouter router) {
    _router = router;
  }

  /// Called after the first frame so navigation happens on a mounted router.
  static void processPending() {
    _readyToNavigate = true;
    final target = _pendingTarget;
    if (target == null) return;
    _pendingTarget = null;
    _navigate(target);
  }

  static Future<void> sync({required bool isRu}) async {
    if (!Platform.isAndroid) return;
    if (_syncing) {
      _resyncRequested = true;
      return;
    }
    _syncing = true;
    try {
      await _syncInternal(isRu);
    } catch (error) {
      debugPrint('Unable to sync continue reading widget: $error');
    } finally {
      _syncing = false;
      if (_resyncRequested) {
        _resyncRequested = false;
        unawaited(sync(isRu: isRu));
      }
    }
  }

  static Future<void> _syncInternal(bool isRu) async {
    final rawItems = await rust_storage.getContinueReadingManga();
    final items = ContentFilter.filterContinueReading(rawItems);
    if (items.isEmpty) {
      if (_lastSignature == 'empty') return;
      await _channel.invokeMethod<void>('updateContinueWidget', {
        'hasData': false,
      });
      _lastSignature = 'empty';
      return;
    }

    final item = items.first;
    final title = (item.rusName.trim().isNotEmpty ? item.rusName : item.name).trim();
    final chapter = NotificationStrings(isRu).widgetChapterLabel(
      item.lastReadVolume,
      item.lastReadChapter,
    );
    final signature = [
      item.slugUrl,
      item.lastReadVolume,
      item.lastReadChapter,
      title,
      chapter,
      item.coverUrl,
    ].join('|');
    if (signature == _lastSignature) return;

    final coverPath = await _prepareCover(item.coverUrl);
    await _channel.invokeMethod<void>('updateContinueWidget', {
      'hasData': title.isNotEmpty,
      'slug': item.slugUrl,
      'volume': item.lastReadVolume,
      'number': item.lastReadChapter,
      'title': title,
      'chapter': chapter,
      'coverPath': coverPath ?? '',
    });
    _lastSignature = signature;
  }

  static Future<String?> _prepareCover(String url) async {
    if (url.isEmpty) return null;
    try {
      final cached = await DefaultCacheManager().getSingleFile(
        url,
        headers: const {'Referer': 'https://mangalib.org/'},
      );
      final supportDir = await getApplicationSupportDirectory();
      final dir = Directory('${supportDir.path}/continue_widget');
      if (!await dir.exists()) await dir.create(recursive: true);
      final temp = File('${dir.path}/cover.tmp');
      if (await temp.exists()) await temp.delete();
      await cached.copy(temp.path);
      final target = File('${dir.path}/cover.img');
      if (await target.exists()) await target.delete();
      await temp.rename(target.path);
      return target.path;
    } catch (error) {
      debugPrint('Unable to prepare widget cover: $error');
      return null;
    }
  }

  static void _receiveTarget(dynamic raw) {
    final target = _asTarget(raw);
    if (target == null) return;
    if (!_readyToNavigate || _router == null) {
      _pendingTarget = target;
      return;
    }
    _navigate(target);
  }

  static void _navigate(Map<String, String> target) {
    final slug = target['slug']?.trim() ?? '';
    final volume = target['volume']?.trim() ?? '';
    final number = target['number']?.trim() ?? '';
    if (slug.isEmpty || volume.isEmpty || number.isEmpty) return;
    _router?.push('/read/$slug/$volume/$number');
  }

  static Map<String, String>? _asTarget(dynamic raw) {
    if (raw is! Map) return null;
    final result = <String, String>{};
    raw.forEach((key, value) {
      if (key != null) result[key.toString()] = value?.toString() ?? '';
    });
    if (result.isEmpty) return null;
    return result;
  }
}
