import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/services/update_checker.dart';
import 'package:mangaloader/services/update_downloader.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/services/achievement_events.dart';
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/models.dart';

/// Single-value notifier that mirrors its state into the Rust settings store.
///
/// [set] updates [state] and, unless `persist: false` is passed, writes
/// [encode] of the new value under [storageKey]. [load] restores a value
/// without writing it back, which is what [loadPersistentSettings] needs.
class PersistedSetting<T> extends StateNotifier<T> {
  PersistedSetting({
    required this.defaultValue,
    required this.storageKey,
    required this.encode,
  }) : super(defaultValue);

  final T defaultValue;
  final String storageKey;
  final String Function(T value) encode;

  void set(T value, {bool persist = true}) {
    state = value;
    if (persist) {
      rust_storage.setSetting(key: storageKey, value: encode(state));
    }
  }

  void load(T value) {
    state = value;
  }
}

String _boolText(bool value) => value.toString();

String _stringText(String value) => value;

String _intText(int value) => value.toString();

String _themeModeText(ThemeMode mode) => switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.system => 'system',
      _ => 'dark',
    };

String _updateChannelText(UpdateChannel channel) =>
    channel == UpdateChannel.beta ? 'beta' : 'stable';

// Helper function to load all settings into providers upon app launch
Future<void> loadPersistentSettings(WidgetRef ref) async {
  try {
    final settings = await rust_storage.getAllSettings();
    final map = {for (var item in settings) item.key: item.value};

    bool flag(String key) => map[key] == 'true';
    int intOr(String key, int fallback) => int.tryParse(map[key] ?? '') ?? fallback;

    bool has(String key) => map.containsKey(key);
    void restoreBool(String key, StateNotifierProvider<PersistedSetting<bool>, bool> provider) {
      if (has(key)) ref.read(provider.notifier).set(flag(key), persist: false);
    }

    void restoreInt(String key, int fallback, StateNotifierProvider<PersistedSetting<int>, int> provider) {
      if (has(key)) ref.read(provider.notifier).set(intOr(key, fallback), persist: false);
    }

    // 1. Theme mode
    if (has('theme_mode')) {
      final mode = switch (map['theme_mode']) {
        'light' => ThemeMode.light,
        'system' => ThemeMode.system,
        _ => ThemeMode.dark,
      };
      ref.read(themeModeProvider.notifier).setThemeMode(mode, persist: false);
    }

    // 2. AMOLED Mode
    restoreBool('amoled_mode', amoledModeProvider);

    // 3. Locale
    if (has('locale')) {
      final code = map['locale']!;
      final locale = code == 'ru' || code == 'en' ? Locale(code) : null;
      ref.read(localeProvider.notifier).setLocale(locale, persist: false);
    }

    // 4. Auto check updates
    restoreBool('auto_check_updates', autoCheckUpdatesProvider);

    // 4.1 Update channel
    if (has('update_channel')) {
      final channel = map['update_channel'] == 'beta' ? UpdateChannel.beta : UpdateChannel.stable;
      ref.read(updateChannelProvider.notifier).setChannel(channel, persist: false);
    }

    // 5. Download Concurrency
    restoreInt('download_concurrency_images', 10, downloadConcurrencyImagesProvider);
    restoreInt('download_concurrency_chapters', 3, downloadConcurrencyChaptersProvider);
    restoreInt('download_compression', 0, downloadCompressionProvider);

    // 6. Auto clear cache days
    restoreInt('auto_clear_cache_days', 7, autoClearCacheDaysProvider);

    // 7. Streak notifications
    restoreBool('streak_notifications_enabled', streakNotificationsEnabledProvider);

    // 8. Smart auto download count
    restoreInt('smart_auto_download_count', 0, smartAutoDownloadCountProvider);

    // 9. Auto delete read chapters
    restoreBool('auto_delete_read_chapters', autoDeleteReadChaptersProvider);

    // 10. Chapter notifications
    restoreBool('chapter_notifications_enabled', chapterNotificationsEnabledProvider);

    // 11. Search history
    if (map.containsKey('search_history')) {
      try {
        final list = List<String>.from(jsonDecode(map['search_history']!));
        ref.read(searchHistoryProvider.notifier).loadHistory(list);
      } catch (_) {}
    }

    // 12. Reader preferences (reading mode, scale, filters)
    if (map.containsKey('reader_prefs')) {
      try {
        final raw = map['reader_prefs']!;
        if (raw.isNotEmpty) {
          final json = jsonDecode(raw) as Map<String, dynamic>;
          ref.read(readerPrefsProvider.notifier).load(ReaderPrefs.fromJson(json));
        }
      } catch (_) {}
    }

    // 12.1 Per-title reader overrides
    if (map.containsKey('reader_prefs_titles')) {
      try {
        final raw = map['reader_prefs_titles']!;
        if (raw.isNotEmpty) {
          final decoded = jsonDecode(raw) as Map<String, dynamic>;
          final overrides = decoded.map(
            (key, value) => MapEntry(
              key,
              ReaderPrefs.fromJson(value as Map<String, dynamic>),
            ),
          );
          ref.read(titleReaderPrefsProvider.notifier).load(overrides);
        }
      } catch (_) {}
    }

    // 12.2 Downloads
    restoreBool('downloads_wifi_only', wifiOnlyDownloadsProvider);
    if (has('downloads_storage_limit_mb')) {
      ref.read(downloadsStorageLimitProvider.notifier).setLimitMb(
            intOr('downloads_storage_limit_mb', 0),
            persist: false,
          );
    }
    if (has('downloads_schedule')) {
      try {
        final raw = map['downloads_schedule']!;
        if (raw.isNotEmpty) {
          ref.read(downloadScheduleProvider.notifier).load(
                DownloadSchedule.fromJson(jsonDecode(raw) as Map<String, dynamic>),
              );
        }
      } catch (_) {}
    }

    // 12.3 Notifications digest and quiet hours
    if (has('quiet_hours')) {
      try {
        final raw = map['quiet_hours']!;
        if (raw.isNotEmpty) {
          ref.read(quietHoursProvider.notifier).load(
                QuietHours.fromJson(jsonDecode(raw) as Map<String, dynamic>),
              );
        }
      } catch (_) {}
    }
    restoreBool('chapter_digest', chapterDigestProvider);
    restoreBool('library_compact', libraryCompactProvider);
    if (has('library_view_mode')) {
      final raw = map['library_view_mode'];
      final mode = LibraryViewMode.values.firstWhere(
        (value) => value.name == raw,
        orElse: () => LibraryViewMode.grid3,
      );
      ref.read(libraryViewModeProvider.notifier).setMode(mode, persist: false);
    } else if (flag('library_compact')) {
      // Older builds used the compact switch for a four-column grid.
      ref
          .read(libraryViewModeProvider.notifier)
          .setMode(LibraryViewMode.grid4, persist: false);
    }
    restoreBool('library_show_progress', libraryShowProgressProvider);
    restoreBool('library_show_unread', libraryShowUnreadProvider);
    restoreBool('library_show_tags', libraryShowTagsProvider);
    restoreBool('library_show_list_type', libraryShowListTypeProvider);

    // UI text scale; values outside the offered range fall back to 100%.
    if (has(uiTextScaleStorageKey)) {
      ref.read(uiTextScaleProvider.notifier).setPercent(
            intOr(uiTextScaleStorageKey, kUiTextScaleDefault),
            persist: false,
          );
    }

    // Home sections: order and visibility.
    if (has(homeSectionsStorageKey)) {
      ref.read(homeSectionsProvider.notifier).load(
            HomeSectionsNotifier.decode(map[homeSectionsStorageKey]!),
          );
    }

    // 12.4 Automatic backup interval
    if (map.containsKey('auto_backup_interval_days')) {
      ref.read(autoBackupIntervalProvider.notifier).setDays(
            intOr('auto_backup_interval_days', 0),
            persist: false,
          );
    }

    // 12.5 Recap card style and layout
    if (has('recap_style')) {
      ref.read(recapStyleProvider.notifier).set(map['recap_style']!, persist: false);
    }
    if (has('recap_layout')) {
      ref.read(recapLayoutProvider.notifier).set(map['recap_layout']!, persist: false);
    }

    // 12.6 Experimental toggles
    restoreBool('experimental_parallax', experimentalParallaxProvider);

    // 13. Cookies & User Profile
    if (map.containsKey('cookies')) {
      final cookies = map['cookies']!;
      ref.read(cookiesProvider.notifier).setCookies(cookies, persist: false);
      if (cookies.isNotEmpty) {
        rust_api.setCookies(cookies: cookies);
      }
    }

    if (map.containsKey('user_profile')) {
      try {
        final json = jsonDecode(map['user_profile']!) as Map<String, dynamic>;
        ref.read(currentUserProfileProvider.notifier).setProfile(UserProfile(
          id: (json['id'] as num).toInt(),
          username: json['username'] as String,
          avatarUrl: json['avatar_url'] as String,
          createdAt: json['created_at'] as String?,
          loginStreak: (json['login_streak'] as num).toInt(),
        ), persist: false);
      } catch (_) {}
    }
  } catch (e) {
    debugPrint("Error loading persistent settings: $e");
  }
}

// 1. Theme mode provider with SQLite persistence
final themeModeProvider = StateNotifierProvider<ThemeModeNotifier, ThemeMode>(
  (ref) => ThemeModeNotifier(),
);

class ThemeModeNotifier extends PersistedSetting<ThemeMode> {
  ThemeModeNotifier() : super(defaultValue: ThemeMode.dark, storageKey: 'theme_mode', encode: _themeModeText);

  void setThemeMode(ThemeMode mode, {bool persist = true}) {
    if (persist) AchievementEvents.instance.increment('theme_switches');
    set(mode, persist: persist);
  }

  void toggle() {
    final next = state == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    setThemeMode(next);
  }
}

// 2. Pure AMOLED mode provider with persistence
final amoledModeProvider = StateNotifierProvider<AmoledModeNotifier, bool>(
  (ref) => AmoledModeNotifier(),
);

class AmoledModeNotifier extends PersistedSetting<bool> {
  AmoledModeNotifier() : super(defaultValue: false, storageKey: 'amoled_mode', encode: _boolText);

  void setAmoled(bool value, {bool persist = true}) => set(value, persist: persist);
}

// 3. Locale provider with persistence
final localeProvider = StateNotifierProvider<LocaleNotifier, Locale?>(
  (ref) => LocaleNotifier(),
);

class LocaleNotifier extends StateNotifier<Locale?> {
  LocaleNotifier() : super(null);

  void setLocale(Locale? locale, {bool persist = true}) {
    if (persist) AchievementEvents.instance.increment('language_switches');
    state = locale;
    if (persist) {
      rust_storage.setSetting(key: 'locale', value: locale?.languageCode ?? 'system');
    }
  }
}

// 4. Auto update check provider
final autoCheckUpdatesProvider = StateNotifierProvider<AutoCheckUpdatesNotifier, bool>(
  (ref) => AutoCheckUpdatesNotifier(),
);

class AutoCheckUpdatesNotifier extends PersistedSetting<bool> {
  AutoCheckUpdatesNotifier() : super(defaultValue: true, storageKey: 'auto_check_updates', encode: _boolText);

  void setAutoCheck(bool val, {bool persist = true}) => set(val, persist: persist);
}

// 4.1. Update channel provider (Stable / Beta/Dev)
final updateChannelProvider = StateNotifierProvider<UpdateChannelNotifier, UpdateChannel>(
  (ref) => UpdateChannelNotifier(),
);

class UpdateChannelNotifier extends PersistedSetting<UpdateChannel> {
  UpdateChannelNotifier()
      : super(defaultValue: UpdateChannel.stable, storageKey: 'update_channel', encode: _updateChannelText);

  void setChannel(UpdateChannel channel, {bool persist = true}) => set(channel, persist: persist);
}

final availableUpdateProvider = StateProvider<AppUpdateInfo?>((ref) => null);
final updateDownloadStateProvider = StateProvider<UpdateDownloadState>((ref) => const UpdateDownloadState());
final appVersionProvider = FutureProvider<String>((ref) async {
  return await UpdateChecker.getCurrentVersion();
});

// 5. Download Concurrency Providers with persistence
final downloadConcurrencyImagesProvider = StateNotifierProvider<ConcurrencyImagesNotifier, int>(
  (ref) => ConcurrencyImagesNotifier(),
);

class ConcurrencyImagesNotifier extends PersistedSetting<int> {
  ConcurrencyImagesNotifier()
      : super(defaultValue: 10, storageKey: 'download_concurrency_images', encode: _intText);

  void setConcurrency(int val, {bool persist = true}) => set(val, persist: persist);
}

final downloadConcurrencyChaptersProvider = StateNotifierProvider<ConcurrencyChaptersNotifier, int>(
  (ref) => ConcurrencyChaptersNotifier(),
);

class ConcurrencyChaptersNotifier extends PersistedSetting<int> {
  ConcurrencyChaptersNotifier()
      : super(defaultValue: 3, storageKey: 'download_concurrency_chapters', encode: _intText);

  void setConcurrency(int val, {bool persist = true}) => set(val, persist: persist);
}

/// 0 keeps source pages, 1 re-encodes with a 1600 px width cap, 2 with 1080 px.
final downloadCompressionProvider =
    StateNotifierProvider<DownloadCompressionNotifier, int>(
  (ref) => DownloadCompressionNotifier(),
);

class DownloadCompressionNotifier extends PersistedSetting<int> {
  DownloadCompressionNotifier()
      : super(defaultValue: 0, storageKey: 'download_compression', encode: _intText);

  void setLevel(int val, {bool persist = true}) =>
      set(val.clamp(0, 2), persist: persist);
}

// 6. Auto clear cache duration in days with persistence
final autoClearCacheDaysProvider = StateNotifierProvider<AutoClearCacheNotifier, int>(
  (ref) => AutoClearCacheNotifier(),
);

class AutoClearCacheNotifier extends PersistedSetting<int> {
  AutoClearCacheNotifier() : super(defaultValue: 7, storageKey: 'auto_clear_cache_days', encode: _intText);

  void setDays(int val, {bool persist = true}) => set(val, persist: persist);
}

// 7. Streak push notifications toggle with persistence
final streakNotificationsEnabledProvider = StateNotifierProvider<StreakNotificationsNotifier, bool>(
  (ref) => StreakNotificationsNotifier(),
);

class StreakNotificationsNotifier extends PersistedSetting<bool> {
  StreakNotificationsNotifier()
      : super(defaultValue: true, storageKey: 'streak_notifications_enabled', encode: _boolText);

  void setEnabled(bool val, {bool persist = true}) => set(val, persist: persist);
}

// 8. Smart Offline Auto-Download count with persistence
final smartAutoDownloadCountProvider = StateNotifierProvider<SmartAutoDownloadNotifier, int>(
  (ref) => SmartAutoDownloadNotifier(),
);

class SmartAutoDownloadNotifier extends PersistedSetting<int> {
  SmartAutoDownloadNotifier() : super(defaultValue: 0, storageKey: 'smart_auto_download_count', encode: _intText);

  void setCount(int val, {bool persist = true}) => set(val, persist: persist);
}

// 9. Auto-delete read downloaded chapters toggle with persistence
final autoDeleteReadChaptersProvider = StateNotifierProvider<AutoDeleteReadNotifier, bool>(
  (ref) => AutoDeleteReadNotifier(),
);

class AutoDeleteReadNotifier extends PersistedSetting<bool> {
  AutoDeleteReadNotifier() : super(defaultValue: false, storageKey: 'auto_delete_read_chapters', encode: _boolText);

  void setAutoDelete(bool val, {bool persist = true}) => set(val, persist: persist);
}

// 10. Background Chapter Updates Notifications toggle with persistence
final chapterNotificationsEnabledProvider = StateNotifierProvider<ChapterNotificationsNotifier, bool>(
  (ref) => ChapterNotificationsNotifier(),
);

class ChapterNotificationsNotifier extends PersistedSetting<bool> {
  ChapterNotificationsNotifier()
      : super(defaultValue: true, storageKey: 'chapter_notifications_enabled', encode: _boolText);

  void setEnabled(bool val, {bool persist = true}) => set(val, persist: persist);
}

// 11. Search History Provider with persistence
final searchHistoryProvider = StateNotifierProvider<SearchHistoryNotifier, List<String>>(
  (ref) => SearchHistoryNotifier(),
);

class SearchHistoryNotifier extends StateNotifier<List<String>> {
  SearchHistoryNotifier() : super(const []);

  void loadHistory(List<String> list) {
    state = list;
  }

  void addQuery(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final updated = [trimmed, ...state.where((q) => q.toLowerCase() != trimmed.toLowerCase())];
    if (updated.length > 12) {
      state = updated.sublist(0, 12);
    } else {
      state = updated;
    }
    rust_storage.setSetting(key: 'search_history', value: jsonEncode(state));
  }

  void removeQuery(String query) {
    state = state.where((q) => q != query).toList();
    rust_storage.setSetting(key: 'search_history', value: jsonEncode(state));
  }

  void clearAll() {
    state = const [];
    rust_storage.setSetting(key: 'search_history', value: '[]');
  }
}

// 13. Reader preferences (mode, scale, filters) persisted as a single JSON blob
class ReaderPrefs {
  final String mode;
  final String background;
  final String boxFit;
  final String dualPage;
  final String tapZones;
  final String colorFilter;
  final String sharpen;
  final bool upscale;
  final bool cropBorders;
  final double cropPercent;
  final double brightness;
  final double autoScrollSpeed;

  /// How many pages ahead of the current one are preloaded (1-12).
  final int preloadRadius;

  /// Prepares the next chapter while the end of the current one is in view.
  final bool autoNextChapter;

  /// Warms the first pages of the previous and next chapters right after a
  /// chapter opens, so switching back and forth does not hit the network.
  final bool prefetchNeighbours;

  /// Keeps the display awake while the reader is open in the foreground.
  final bool keepScreenOn;

  /// Screen-space atmosphere particles over reader pages.
  final String atmosphere;
  final double atmosphereIntensity;

  /// Experimental 2.5D shift during page turns; gated by the global
  /// experimental settings switch before the reader exposes it.
  final bool parallax;

  const ReaderPrefs({
    this.mode = 'vertical',
    this.background = 'black',
    this.boxFit = 'contain',
    this.dualPage = 'auto',
    this.tapZones = 'standard',
    this.colorFilter = 'none',
    this.sharpen = 'off',
    this.upscale = false,
    this.cropBorders = false,
    this.cropPercent = 3.0,
    this.brightness = 1.0,
    this.autoScrollSpeed = 1.0,
    this.preloadRadius = 4,
    this.autoNextChapter = false,
    this.prefetchNeighbours = true,
    this.keepScreenOn = false,
    this.atmosphere = 'off',
    this.atmosphereIntensity = 0.6,
    this.parallax = false,
  });

  ReaderPrefs copyWith({
    String? mode,
    String? background,
    String? boxFit,
    String? dualPage,
    String? tapZones,
    String? colorFilter,
    String? sharpen,
    bool? upscale,
    bool? cropBorders,
    double? cropPercent,
    double? brightness,
    double? autoScrollSpeed,
    int? preloadRadius,
    bool? autoNextChapter,
    bool? prefetchNeighbours,
    bool? keepScreenOn,
    String? atmosphere,
    double? atmosphereIntensity,
    bool? parallax,
  }) {
    return ReaderPrefs(
      mode: mode ?? this.mode,
      background: background ?? this.background,
      boxFit: boxFit ?? this.boxFit,
      dualPage: dualPage ?? this.dualPage,
      tapZones: tapZones ?? this.tapZones,
      colorFilter: colorFilter ?? this.colorFilter,
      sharpen: sharpen ?? this.sharpen,
      upscale: upscale ?? this.upscale,
      cropBorders: cropBorders ?? this.cropBorders,
      cropPercent: cropPercent ?? this.cropPercent,
      brightness: brightness ?? this.brightness,
      autoScrollSpeed: autoScrollSpeed ?? this.autoScrollSpeed,
      preloadRadius: preloadRadius ?? this.preloadRadius,
      autoNextChapter: autoNextChapter ?? this.autoNextChapter,
      prefetchNeighbours: prefetchNeighbours ?? this.prefetchNeighbours,
      keepScreenOn: keepScreenOn ?? this.keepScreenOn,
      atmosphere: atmosphere ?? this.atmosphere,
      atmosphereIntensity: atmosphereIntensity ?? this.atmosphereIntensity,
      parallax: parallax ?? this.parallax,
    );
  }

  Map<String, dynamic> toJson() => {
        'mode': mode,
        'background': background,
        'boxFit': boxFit,
        'dualPage': dualPage,
        'tapZones': tapZones,
        'colorFilter': colorFilter,
        'sharpen': sharpen,
        'upscale': upscale,
        'cropBorders': cropBorders,
        'cropPercent': cropPercent,
        'brightness': brightness,
        'autoScrollSpeed': autoScrollSpeed,
        'preloadRadius': preloadRadius,
        'autoNextChapter': autoNextChapter,
        'prefetchNeighbours': prefetchNeighbours,
        'keepScreenOn': keepScreenOn,
        'atmosphere': atmosphere,
        'atmosphereIntensity': atmosphereIntensity,
        'parallax': parallax,
      };

  factory ReaderPrefs.fromJson(Map<String, dynamic> json) {
    double readDouble(String key, double fallback) {
      final value = json[key];
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value) ?? fallback;
      return fallback;
    }

    String readString(String key, String fallback) {
      final value = json[key];
      return value is String && value.isNotEmpty ? value : fallback;
    }

    return ReaderPrefs(
      mode: readString('mode', 'vertical'),
      background: readString('background', 'black'),
      boxFit: readString('boxFit', 'contain'),
      dualPage: readString('dualPage', 'auto'),
      tapZones: readString('tapZones', 'standard'),
      colorFilter: readString('colorFilter', 'none'),
      sharpen: readString('sharpen', 'off'),
      upscale: json['upscale'] == true,
      cropBorders: json['cropBorders'] == true,
      cropPercent: readDouble('cropPercent', 3.0),
      brightness: readDouble('brightness', 1.0),
      autoScrollSpeed: readDouble('autoScrollSpeed', 1.0),
      preloadRadius: (json['preloadRadius'] is num
              ? (json['preloadRadius'] as num).toInt()
              : 4)
          .clamp(1, 12),
      autoNextChapter: json['autoNextChapter'] == true,
      prefetchNeighbours: json['prefetchNeighbours'] != false,
      keepScreenOn: json['keepScreenOn'] == true,
      atmosphere: readString('atmosphere', 'off'),
      atmosphereIntensity: readDouble('atmosphereIntensity', 0.6).clamp(0.2, 1.0),
      parallax: json['parallax'] == true,
    );
  }
}

final readerPrefsProvider = StateNotifierProvider<ReaderPrefsNotifier, ReaderPrefs>(
  (ref) => ReaderPrefsNotifier(),
);

class ReaderPrefsNotifier extends StateNotifier<ReaderPrefs> {
  ReaderPrefsNotifier() : super(const ReaderPrefs());

  void update(ReaderPrefs prefs, {bool persist = true}) {
    state = prefs;
    if (persist) {
      rust_storage.setSetting(key: 'reader_prefs', value: jsonEncode(prefs.toJson()));
    }
  }

  void load(ReaderPrefs prefs) {
    state = prefs;
  }
}

/// Per-title reader overrides keyed by slugUrl. Manga (RTL) and webtoon titles need
/// different defaults, which a single global profile cannot express.
final titleReaderPrefsProvider =
    StateNotifierProvider<TitleReaderPrefsNotifier, Map<String, ReaderPrefs>>(
  (ref) => TitleReaderPrefsNotifier(),
);

class TitleReaderPrefsNotifier extends StateNotifier<Map<String, ReaderPrefs>> {
  TitleReaderPrefsNotifier() : super(const {});

  void load(Map<String, ReaderPrefs> overrides) {
    state = overrides;
  }

  ReaderPrefs? forTitle(String slugUrl) =>
      slugUrl.isEmpty ? null : state[slugUrl];

  void setForTitle(String slugUrl, ReaderPrefs prefs) {
    if (slugUrl.isEmpty) return;
    state = {...state, slugUrl: prefs};
    _persist();
  }

  void clearForTitle(String slugUrl) {
    if (!state.containsKey(slugUrl)) return;
    final next = Map<String, ReaderPrefs>.from(state)..remove(slugUrl);
    state = next;
    _persist();
  }

  void _persist() {
    final encoded = jsonEncode(
      state.map((key, value) => MapEntry(key, value.toJson())),
    );
    rust_storage.setSetting(key: 'reader_prefs_titles', value: encoded);
  }
}

/// Experimental features stay hidden in reader settings until switched on here.
final experimentalParallaxProvider =
    StateNotifierProvider<ExperimentalParallaxNotifier, bool>(
  (ref) => ExperimentalParallaxNotifier(),
);

class ExperimentalParallaxNotifier extends PersistedSetting<bool> {
  ExperimentalParallaxNotifier()
      : super(
          defaultValue: false,
          storageKey: 'experimental_parallax',
          encode: _boolText,
        );

  void setEnabled(bool value, {bool persist = true}) => set(value, persist: persist);
}

/// Download over Wi-Fi only.
final wifiOnlyDownloadsProvider =
    StateNotifierProvider<WifiOnlyDownloadsNotifier, bool>(
  (ref) => WifiOnlyDownloadsNotifier(),
);

class WifiOnlyDownloadsNotifier extends PersistedSetting<bool> {
  WifiOnlyDownloadsNotifier() : super(defaultValue: false, storageKey: 'downloads_wifi_only', encode: _boolText);

  void setEnabled(bool value, {bool persist = true}) => set(value, persist: persist);
}

/// Storage cap for downloaded chapters in megabytes (0 = unlimited).
final downloadsStorageLimitProvider =
    StateNotifierProvider<DownloadsStorageLimitNotifier, int>(
  (ref) => DownloadsStorageLimitNotifier(),
);

class DownloadsStorageLimitNotifier extends PersistedSetting<int> {
  DownloadsStorageLimitNotifier()
      : super(defaultValue: 0, storageKey: 'downloads_storage_limit_mb', encode: _intText);

  void setLimitMb(int value, {bool persist = true}) => set(value < 0 ? 0 : value, persist: persist);
}

/// Night window during which the download queue is allowed to run. Downloads
/// started in the evening continue until the window closes; the queue then
/// parks and resumes by itself when the window opens again.
class DownloadSchedule {
  final bool enabled;
  final int startHour;
  final int endHour;

  const DownloadSchedule({
    this.enabled = false,
    this.startHour = 1,
    this.endHour = 7,
  });

  DownloadSchedule copyWith({bool? enabled, int? startHour, int? endHour}) {
    return DownloadSchedule(
      enabled: enabled ?? this.enabled,
      startHour: startHour ?? this.startHour,
      endHour: endHour ?? this.endHour,
    );
  }

  /// Handles ranges that wrap over midnight (23:00 - 07:00).
  bool contains(DateTime time) {
    if (!enabled) return false;
    final hour = time.hour;
    if (startHour == endHour) return false;
    return startHour < endHour
        ? hour >= startHour && hour < endHour
        : hour >= startHour || hour < endHour;
  }

  /// Next moment the window opens, or `null` when it is open right now.
  DateTime? nextOpening(DateTime now) {
    if (!enabled) return null;
    if (contains(now)) return null;
    final start = DateTime(now.year, now.month, now.day, startHour);
    return start.isAfter(now) ? start : start.add(const Duration(days: 1));
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'startHour': startHour,
        'endHour': endHour,
      };

  factory DownloadSchedule.fromJson(Map<String, dynamic> json) {
    return DownloadSchedule(
      enabled: json['enabled'] == true,
      startHour: json['startHour'] is num ? (json['startHour'] as num).toInt() : 1,
      endHour: json['endHour'] is num ? (json['endHour'] as num).toInt() : 7,
    );
  }
}

final downloadScheduleProvider =
    StateNotifierProvider<DownloadScheduleNotifier, DownloadSchedule>(
  (ref) => DownloadScheduleNotifier(),
);

class DownloadScheduleNotifier extends StateNotifier<DownloadSchedule> {
  DownloadScheduleNotifier() : super(const DownloadSchedule());

  void update(DownloadSchedule value, {bool persist = true}) {
    state = value;
    if (persist) {
      rust_storage.setSetting(
        key: 'downloads_schedule',
        value: jsonEncode(value.toJson()),
      );
    }
  }

  void load(DownloadSchedule value) {
    state = value;
  }
}

/// Quiet hours suppress per-chapter notifications during the night.
class QuietHours {
  final bool enabled;
  final int startHour;
  final int endHour;

  const QuietHours({
    this.enabled = false,
    this.startHour = 23,
    this.endHour = 8,
  });

  QuietHours copyWith({bool? enabled, int? startHour, int? endHour}) {
    return QuietHours(
      enabled: enabled ?? this.enabled,
      startHour: startHour ?? this.startHour,
      endHour: endHour ?? this.endHour,
    );
  }

  /// Handles ranges that wrap over midnight (23:00 - 08:00).
  bool contains(DateTime time) {
    if (!enabled) return false;
    final hour = time.hour;
    if (startHour == endHour) return false;
    return startHour < endHour
        ? hour >= startHour && hour < endHour
        : hour >= startHour || hour < endHour;
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'startHour': startHour,
        'endHour': endHour,
      };

  factory QuietHours.fromJson(Map<String, dynamic> json) {
    return QuietHours(
      enabled: json['enabled'] == true,
      startHour: json['startHour'] is num ? (json['startHour'] as num).toInt() : 23,
      endHour: json['endHour'] is num ? (json['endHour'] as num).toInt() : 8,
    );
  }
}

final quietHoursProvider = StateNotifierProvider<QuietHoursNotifier, QuietHours>(
  (ref) => QuietHoursNotifier(),
);

class QuietHoursNotifier extends StateNotifier<QuietHours> {
  QuietHoursNotifier() : super(const QuietHours());

  void update(QuietHours value, {bool persist = true}) {
    state = value;
    if (persist) {
      rust_storage.setSetting(key: 'quiet_hours', value: jsonEncode(value.toJson()));
    }
  }

  void load(QuietHours value) {
    state = value;
  }
}

/// One digest per day instead of a notification for every released chapter.
final chapterDigestProvider =
    StateNotifierProvider<ChapterDigestNotifier, bool>(
  (ref) => ChapterDigestNotifier(),
);

class ChapterDigestNotifier extends PersistedSetting<bool> {
  ChapterDigestNotifier() : super(defaultValue: false, storageKey: 'chapter_digest', encode: _boolText);

  void setEnabled(bool value, {bool persist = true}) => set(value, persist: persist);
}

/// Automatic JSON backup interval in days (0 = disabled).
final autoBackupIntervalProvider =
    StateNotifierProvider<AutoBackupIntervalNotifier, int>(
  (ref) => AutoBackupIntervalNotifier(),
);

class AutoBackupIntervalNotifier extends PersistedSetting<int> {
  AutoBackupIntervalNotifier()
      : super(defaultValue: 0, storageKey: 'auto_backup_interval_days', encode: _intText);

  void setDays(int value, {bool persist = true}) => set(value < 0 ? 0 : value, persist: persist);
}

// 12. Cookies & User Profile with persistence
final cookiesProvider = StateNotifierProvider<CookiesNotifier, String>(
  (ref) => CookiesNotifier(),
);

class CookiesNotifier extends StateNotifier<String> {
  CookiesNotifier() : super('');

  void setCookies(String cookies, {bool persist = true}) {
    state = cookies;
    if (persist) {
      rust_storage.setSetting(key: 'cookies', value: cookies);
    }
    rust_api.setCookies(cookies: cookies);
  }
}

final currentUserProfileProvider = StateNotifierProvider<UserProfileNotifier, UserProfile?>(
  (ref) => UserProfileNotifier(),
);

class UserProfileNotifier extends StateNotifier<UserProfile?> {
  UserProfileNotifier() : super(null);

  void setProfile(UserProfile? profile, {bool persist = true}) {
    state = profile;
    if (persist) {
      if (profile != null) {
        final map = {
          'id': profile.id,
          'username': profile.username,
          'avatar_url': profile.avatarUrl,
          'created_at': profile.createdAt,
          'login_streak': profile.loginStreak,
        };
        rust_storage.setSetting(key: 'user_profile', value: jsonEncode(map));
      } else {
        rust_storage.setSetting(key: 'user_profile', value: '');
      }
    }
  }
}
// Recap card style and layout
final recapStyleProvider = StateNotifierProvider<StringSettingNotifier, String>(
  (ref) => StringSettingNotifier(defaultValue: 'night', storageKey: 'recap_style'),
);

final recapLayoutProvider = StateNotifierProvider<StringSettingNotifier, String>(
  (ref) => StringSettingNotifier(defaultValue: 'poster', storageKey: 'recap_layout'),
);

/// Compact library layout: denser grid and list rows.
final libraryCompactProvider =
    StateNotifierProvider<LibraryCompactNotifier, bool>(
  (ref) => LibraryCompactNotifier(),
);

class LibraryCompactNotifier extends PersistedSetting<bool> {
  LibraryCompactNotifier()
      : super(defaultValue: false, storageKey: 'library_compact', encode: _boolText);

  void setCompact(bool value, {bool persist = true}) => set(value, persist: persist);

  void toggle() => set(!state);
}

enum LibraryViewMode { grid3, grid2, grid4, list }

final libraryViewModeProvider =
    StateNotifierProvider<LibraryViewModeNotifier, LibraryViewMode>(
  (ref) => LibraryViewModeNotifier(),
);

class LibraryViewModeNotifier extends PersistedSetting<LibraryViewMode> {
  LibraryViewModeNotifier()
      : super(
          defaultValue: LibraryViewMode.grid3,
          storageKey: 'library_view_mode',
          encode: (mode) => mode.name,
        );

  void setMode(LibraryViewMode mode, {bool persist = true}) =>
      set(mode, persist: persist);
}

class _LibraryDisplayNotifier extends PersistedSetting<bool> {
  _LibraryDisplayNotifier({required super.storageKey})
      : super(defaultValue: true, encode: _boolText);

  void setEnabled(bool value, {bool persist = true}) => set(value, persist: persist);

  void toggle() => set(!state);
}

final libraryShowProgressProvider =
    StateNotifierProvider<_LibraryDisplayNotifier, bool>(
  (ref) => _LibraryDisplayNotifier(storageKey: 'library_show_progress'),
);

final libraryShowUnreadProvider =
    StateNotifierProvider<_LibraryDisplayNotifier, bool>(
  (ref) => _LibraryDisplayNotifier(storageKey: 'library_show_unread'),
);

final libraryShowTagsProvider =
    StateNotifierProvider<_LibraryDisplayNotifier, bool>(
  (ref) => _LibraryDisplayNotifier(storageKey: 'library_show_tags'),
);

final libraryShowListTypeProvider =
    StateNotifierProvider<_LibraryDisplayNotifier, bool>(
  (ref) => _LibraryDisplayNotifier(storageKey: 'library_show_list_type'),
);

class StringSettingNotifier extends PersistedSetting<String> {
  StringSettingNotifier({required super.defaultValue, required super.storageKey})
      : super(encode: _stringText);
}

const String uiTextScaleStorageKey = 'ui_text_scale';
const int kUiTextScaleMin = 90;
const int kUiTextScaleMax = 130;
const int kUiTextScaleStep = 5;
const int kUiTextScaleDefault = 100;

/// UI text scale in percent for labels, buttons and lists. Manga pages keep
/// their own zoom and are rendered from images, so they are not affected.
final uiTextScaleProvider =
    StateNotifierProvider<UiTextScaleNotifier, int>(
  (ref) => UiTextScaleNotifier(),
);

class UiTextScaleNotifier extends PersistedSetting<int> {
  UiTextScaleNotifier()
      : super(
          defaultValue: kUiTextScaleDefault,
          storageKey: uiTextScaleStorageKey,
          encode: _intText,
        );

  void setPercent(int percent, {bool persist = true}) =>
      set(_sanitize(percent), persist: persist);

  static int _sanitize(int percent) {
    if (percent < kUiTextScaleMin || percent > kUiTextScaleMax) {
      return kUiTextScaleDefault;
    }
    final steps = ((percent - kUiTextScaleMin) / kUiTextScaleStep).round();
    return (kUiTextScaleMin + steps * kUiTextScaleStep)
        .clamp(kUiTextScaleMin, kUiTextScaleMax);
  }
}

/// Blocks of the home tab. [id] is the persisted identifier and must stay
/// stable even if the enum entry is renamed.
enum HomeSection {
  continueReading('continue'),
  recommendations('recommendations'),
  popular('popular'),
  topViews('topViews'),
  latestUpdates('latestUpdates'),
  newReleases('newReleases');

  const HomeSection(this.id);

  final String id;

  static HomeSection? fromId(String id) {
    for (final section in HomeSection.values) {
      if (section.id == id) return section;
    }
    return null;
  }
}

class HomeSectionPref {
  const HomeSectionPref(this.section, {this.visible = true});

  final HomeSection section;
  final bool visible;

  HomeSectionPref copyWith({bool? visible}) =>
      HomeSectionPref(section, visible: visible ?? this.visible);
}

List<HomeSectionPref> defaultHomeSections() =>
    [for (final section in HomeSection.values) HomeSectionPref(section)];

const String homeSectionsStorageKey = 'home_sections';

final homeSectionsProvider =
    StateNotifierProvider<HomeSectionsNotifier, List<HomeSectionPref>>(
  (ref) => HomeSectionsNotifier(),
);

class HomeSectionsNotifier extends StateNotifier<List<HomeSectionPref>> {
  HomeSectionsNotifier() : super(defaultHomeSections());

  void load(List<HomeSectionPref> prefs) {
    state = prefs;
  }

  void toggle(HomeSection section) {
    state = [
      for (final pref in state)
        pref.section == section ? pref.copyWith(visible: !pref.visible) : pref,
    ];
    _persist();
  }

  /// [newIndex] is the final position after the dragged item is removed.
  void move(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= state.length) return;
    final target = newIndex.clamp(0, state.length - 1);
    if (target == oldIndex) return;
    final list = [...state];
    list.insert(target, list.removeAt(oldIndex));
    state = list;
    _persist();
  }

  void reset() {
    state = defaultHomeSections();
    _persist();
  }

  void _persist() {
    final payload = jsonEncode({
      'sections': [
        for (final pref in state) {'id': pref.section.id, 'visible': pref.visible},
      ],
    });
    rust_storage.setSetting(key: homeSectionsStorageKey, value: payload);
  }

  static List<HomeSectionPref> decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return defaultHomeSections();
      final rawSections = decoded['sections'];
      if (rawSections is! List) return defaultHomeSections();

      final result = <HomeSectionPref>[];
      final seen = <HomeSection>{};
      for (final item in rawSections) {
        if (item is! Map) continue;
        final id = item['id'];
        if (id is! String) continue;
        final section = HomeSection.fromId(id);
        if (section == null || !seen.add(section)) continue;
        result.add(HomeSectionPref(section, visible: item['visible'] != false));
      }
      // A section added in a later version is appended visible instead of
      // vanishing for users who saved an older layout.
      for (final section in HomeSection.values) {
        if (seen.add(section)) result.add(HomeSectionPref(section));
      }
      return result;
    } catch (_) {
      return defaultHomeSections();
    }
  }
}
