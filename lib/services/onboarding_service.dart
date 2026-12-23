import 'package:flutter/foundation.dart';

import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;

/// Decides whether the first launch flow should be shown.
///
/// The flag alone cannot separate a fresh install from an update: both arrive
/// without it. Any persisted user data therefore marks the install as already
/// configured and the flag is written silently instead of replaying the flow.
class OnboardingService {
  const OnboardingService._();

  static const String completedKey = 'onboarding_completed';
  static const String startedKey = 'onboarding_started';
  static const Set<String> _ownKeys = {completedKey, startedKey};

  static Future<bool> shouldShowOnboarding() async {
    try {
      if (await rust_storage.getSetting(key: completedKey) == 'true') {
        return false;
      }
      // An interrupted onboarding resumes even though it may have written a
      // language or theme preference already.
      if (await rust_storage.getSetting(key: startedKey) == 'true') {
        return true;
      }
      if (await _hasExistingData()) {
        await rust_storage.setSetting(key: completedKey, value: 'true');
        return false;
      }
      await rust_storage.setSetting(key: startedKey, value: 'true');
      return true;
    } catch (e) {
      debugPrint('OnboardingService: start check failed: $e');
      return false;
    }
  }

  static Future<void> markCompleted() async {
    try {
      await rust_storage.setSetting(key: completedKey, value: 'true');
    } catch (e) {
      debugPrint('OnboardingService: failed to persist completion: $e');
    }
  }

  /// Unreadable storage counts as existing data: a returning user must never
  /// see the first launch flow, while a missed onboarding costs nothing.
  static Future<bool> _hasExistingData() async {
    try {
      final settings = await rust_storage.getAllSettings();
      if (settings.any((item) => !_ownKeys.contains(item.key))) return true;
    } catch (_) {
      return true;
    }
    try {
      if ((await rust_storage.getAllLibraryManga()).isNotEmpty) return true;
    } catch (_) {
      return true;
    }
    try {
      if ((await rust_storage.getAllDownloadedChapters()).isNotEmpty) return true;
    } catch (_) {
      return true;
    }
    try {
      final history = await rust_storage.getReadingHistory(limit: 1, offset: 0);
      if (history.isNotEmpty) return true;
    } catch (_) {
      return true;
    }
    return false;
  }
}
