import 'dart:io';
import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'package:mangaloader/services/update_checker.dart';
import 'package:mangaloader/services/download_queue_service.dart';
import 'package:mangaloader/services/update_downloader.dart';
import 'package:mangaloader/services/streak_notification_service.dart';
import 'package:mangaloader/services/backup_service.dart';
import 'package:mangaloader/l10n/strings/settings_strings.dart';
import 'package:mangaloader/l10n/strings/models_strings.dart';
import 'package:mangaloader/services/model_manager_service.dart';
import 'package:mangaloader/src/rust/api/model_manager.dart' show ModelInfo;
import 'package:mangaloader/pages/profile_page.dart' show showMalUrlImportDialog;
import 'package:mangaloader/utils/plural.dart';
import 'package:mangaloader/utils/tab_reselect.dart';
import 'package:mangaloader/widgets/update_bottom_sheet.dart';
import 'package:mangaloader/widgets/manga_recap_modal.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/desktop/desktop_widgets.dart';
import 'package:mangaloader/theme/app_tokens.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});
  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  static const List<int> _storageLimitOptions = [0, 512, 1024, 2048, 5120, 10240];

  String _readerDefaultMode = 'vertical';
  String _readerDefaultBg = 'black';
  bool _smartStatusBar = true;
  bool _cropBorders = false;
  String _sharpeningMode = 'subtle';
  bool _isCheckingUpdates = false;
  bool _isClearingCache = false;
  bool _isBackingUp = false;
  DateTime? _lastBackupAt;
  String? _lastBackupPath;
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _loadLastBackup();
    if (isDesktopPlatform) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final pending = ref.read(desktopSettingsSearchQueryProvider);
        if (pending != null) {
          ref.read(desktopSettingsSearchQueryProvider.notifier).state = null;
          _applyDesktopSettingsQuery(pending);
        }
      });
    }
  }

  void _applyDesktopSettingsQuery(String value) {
    if (!mounted) return;
    _searchController.text = value;
    _searchController.selection = TextSelection.collapsed(offset: value.length);
    _onQueryChanged(value);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  String _normalize(String value) =>
      value.toLowerCase().replaceAll('ё', 'е');

  /// [query] must already be normalized. Empty query keeps every item.
  bool _hit(String query, List<String> texts) {
    if (query.isEmpty) return true;
    for (final text in texts) {
      if (_normalize(text).contains(query)) return true;
    }
    return false;
  }

  void _clearSearch() {
    _searchController.clear();
    _onQueryChanged('');
  }

  void _onQueryChanged(String value) {
    setState(() => _query = value);
    // The filtered list is usually much shorter; without this the old scroll
    // offset can leave the first match off screen.
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  int _storageLimitValue(int current) =>
      _storageLimitOptions.contains(current) ? current : 0;

  Future<void> _loadLastBackup() async {
    final at = await BackupService.lastBackupAt();
    if (mounted) setState(() => _lastBackupAt = at);
  }

  Future<void> _createBackupNow(bool isRu) async {
    final s = SettingsStrings(isRu);
    if (_isBackingUp) return;
    setState(() => _isBackingUp = true);
    final path = await BackupService.backupNow();
    if (!mounted) return;
    setState(() {
      _isBackingUp = false;
      if (path != null) {
        _lastBackupPath = path;
        _lastBackupAt = DateTime.now();
      }
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(path == null ? s.backupFailed : s.backupSaved(path)),
      ),
    );
  }

  Future<void> _importMalFromUrl(bool isRu) async {
    final imported = await showMalUrlImportDialog(context, isRu: isRu);
    if (imported && mounted) {
      await ref.read(libraryProvider.notifier).loadAll();
    }
  }

  String _formatBackupMoment(DateTime at) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(at.day)}.${two(at.month)}.${at.year} ${two(at.hour)}:${two(at.minute)}';
  }

  Future<void> _clearAllCaches(bool isRu) async {
    final s = SettingsStrings(isRu);
    setState(() => _isClearingCache = true);
    try {
      int bytesFreed = 0;

      // 1. In-memory Flutter image cache
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();

      // 2. Temp Directory files
      try {
        final tempDir = await getTemporaryDirectory();
        if (await tempDir.exists()) {
          await for (final entity in tempDir.list(recursive: true, followLinks: false)) {
            if (entity is File) {
              try {
                final len = await entity.length();
                bytesFreed += len;
                await entity.delete();
              } catch (_) {}
            }
          }
        }
      } catch (_) {}

      // 3. Cache directory files
      try {
        final cacheDir = await getApplicationCacheDirectory();
        if (await cacheDir.exists()) {
          await for (final entity in cacheDir.list(recursive: true, followLinks: false)) {
            if (entity is File) {
              try {
                final len = await entity.length();
                bytesFreed += len;
                await entity.delete();
              } catch (_) {}
            }
          }
        }
      } catch (_) {}

      if (!mounted) return;
      setState(() => _isClearingCache = false);

      final mbFreed = (bytesFreed / (1024 * 1024)).toStringAsFixed(1);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.cacheCleared(mbFreed))),
      );
    } catch (e) {
      debugPrint('Cache clear failed: $e');
      if (mounted) {
        setState(() => _isClearingCache = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.cacheClearFailed)),
        );
      }
    }
  }

  Future<void> _checkUpdates(bool isRu) async {
    final s = SettingsStrings(isRu);
    setState(() => _isCheckingUpdates = true);
    try {
      final channel = ref.read(updateChannelProvider);
      final updateInfo = await UpdateChecker.checkForUpdates(channel: channel);
      if (!mounted) return;
      setState(() => _isCheckingUpdates = false);

      if (updateInfo == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.updateCheckFailed)),
        );
        return;
      }

      final currentVer = await UpdateChecker.getCurrentVersion();
      if (!mounted) return;

      if (!updateInfo.hasUpdate) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.latestVersion(currentVer)),
          ),
        );
        return;
      }

      ref.read(availableUpdateProvider.notifier).state = updateInfo;
      StreakNotificationService.showUpdateNotificationOnce(updateInfo, isRu: isRu);
      _showUpdateSheet(context, updateInfo, isRu);
    } catch (e) {
      debugPrint('Update check failed: $e');
      if (mounted) {
        setState(() => _isCheckingUpdates = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.updateCheckFailed)),
        );
      }
    }
  }

  void _showUpdateSheet(BuildContext context, AppUpdateInfo update, bool isRu) {
    AppUpdateBottomSheet.show(context, ref, update, isRu);
  }


  Future<void> _exportBackup(bool isRu) async {
    final s = SettingsStrings(isRu);
    try {
      final jsonStr = await rust_storage.exportBackupJson();
      final tempDir = await getTemporaryDirectory();
      final now = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
      final file = File('${tempDir.path}/mangaloader_backup_$now.json');
      await file.writeAsString(jsonStr);

      if (mounted) {
        await SharePlus.instance.share(ShareParams(
          text: s.backupShareText,
          files: [XFile(file.path)],
        ));
      }
    } catch (e) {
      debugPrint('Backup export failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.backupFailed)),
        );
      }
    }
  }

  Future<void> _importBackup(bool isRu) async {
    final s = SettingsStrings(isRu);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (result != null && result.files.single.path != null) {
        final file = File(result.files.single.path!);
        final content = await file.readAsString();
        final success = await rust_storage.importBackupJson(jsonContent: content);
        if (success) {
          await ref.read(libraryProvider.notifier).loadAll();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(s.backupRestored)),
            );
          }
        }
      }
    } catch (e) {
      debugPrint('Backup restore failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.restoreFailed)),
        );
      }
    }
  }

  Future<void> _exportMalXml(bool isRu) async {
    final s = SettingsStrings(isRu);
    try {
      final xmlStr = await rust_storage.exportMalXml();
      final tempDir = await getTemporaryDirectory();
      final now = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
      final file = File('${tempDir.path}/mal_export_$now.xml');
      await file.writeAsString(xmlStr);

      if (mounted) {
        await SharePlus.instance.share(ShareParams(
          text: s.malExportShareText,
          files: [XFile(file.path)],
        ));
      }
    } catch (e) {
      debugPrint('MAL export failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.malExportFailed)),
        );
      }
    }
  }

  Future<void> _importMalXml(bool isRu) async {
    final s = SettingsStrings(isRu);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xml'],
      );
      if (result != null && result.files.single.path != null) {
        final file = File(result.files.single.path!);
        final content = await file.readAsString();
        final res = await rust_storage.importMalXml(xmlContent: content);
        await ref.read(libraryProvider.notifier).loadAll();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                s.malImportDone(
                  '${res.importedCount}',
                  '${res.updatedCount}',
                ),
              ),
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('MAL import failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.malImportFailed)),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (isDesktopPlatform) {
      ref.listen<String?>(desktopSettingsSearchQueryProvider, (_, value) {
        if (value == null) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (ref.read(desktopSettingsSearchQueryProvider) != value) return;
          ref.read(desktopSettingsSearchQueryProvider.notifier).state = null;
          _applyDesktopSettingsQuery(value);
        });
      });
    }
    final selectedLocale = ref.watch(localeProvider);
    final isRu = (selectedLocale?.languageCode ?? Localizations.localeOf(context).languageCode) == 'ru';
    final s = SettingsStrings(isRu);
    final currentTheme = ref.watch(themeModeProvider);
    final currentLocaleCode = selectedLocale == null ? 'system' : selectedLocale.languageCode;
    final availableUpdate = ref.watch(availableUpdateProvider);
    final downloadState = ref.watch(updateDownloadStateProvider);
    final appVersionAsync = ref.watch(appVersionProvider);
    final currentVersionStr = appVersionAsync.value ?? UpdateChecker.currentVersion;
    final backupInterval = ref.watch(autoBackupIntervalProvider);
    // A persisted value outside the offered set would trip the dropdown assert.
    final selectedBackupInterval =
        const [0, 1, 3, 7, 30].contains(backupInterval) ? backupInterval : 0;

    // Client-side search over the texts already rendered on this page. Matching
    // is case-insensitive and treats "ё" and "е" as the same letter.
    final query = _normalize(_query.trim());

    final showAppearanceSection = _hit(query, [s.appearanceAndLanguage]);
    final showTheme = showAppearanceSection ||
        _hit(query, [s.themeMode, s.themeSystem, s.themeDark, s.themeLight]);
    final showLanguage = showAppearanceSection ||
        _hit(query, [s.interfaceLanguage, s.languageAuto, 'Русский', 'English']);
    final showTextScale = showAppearanceSection ||
        _hit(query, [s.uiTextScale, s.uiTextScaleSubtitle]);
    final showAmoled =
        showAppearanceSection || _hit(query, [s.amoledMode, s.amoledSubtitle]);
    final showStreakReminders = showAppearanceSection ||
        _hit(query, [s.streakReminders, s.streakRemindersSubtitle]);
    final showRecap = showAppearanceSection ||
        _hit(query, [s.mangaRecap, s.mangaRecapSubtitle]);
    final showAchievements = showAppearanceSection ||
        _hit(query, [s.achievements, s.achievementsSubtitle]);
    final showStatistics = showAppearanceSection ||
        _hit(query, [s.readingStatistics, s.readingStatisticsSubtitle]);
    final showChapterNotifications = showAppearanceSection ||
        _hit(query, [s.chapterNotifications, s.chapterNotificationsSubtitle]);
    final showAppearance = showTheme ||
        showLanguage ||
        showTextScale ||
        showAmoled ||
        showStreakReminders ||
        showRecap ||
        showAchievements ||
        showStatistics ||
        showChapterNotifications;

    final showNotificationsSection = _hit(query, [s.notificationsAndQuietHours]);
    final showQuietHours = showNotificationsSection ||
        _hit(query, [s.quietHours, s.quietHoursSubtitle, s.quietHoursStart, s.quietHoursEnd]);
    final showDigest = showNotificationsSection ||
        _hit(query, [s.dailyDigest, s.dailyDigestSubtitle]);
    final showNotifications = showQuietHours || showDigest;

    final showReaderSection = _hit(query, [s.readerDefaults]);
    final showReadingDirection = showReaderSection || _hit(query, [
          s.readingDirection,
          s.readingDirectionVerticalWebtoon,
          s.verticalWebtoon,
          s.readingDirectionRightToLeft,
          s.readingDirectionLeftToRight,
        ]);
    final showReaderBackground = showReaderSection || _hit(query, [
          s.readerBackground,
          s.readerBackgroundBlack,
          s.readerBackgroundDarkGrey,
          s.readerBackgroundWhite,
        ]);
    final showSharpening = showReaderSection ||
        _hit(query, [s.sharpeningFilter, s.sharpeningSubtle, s.sharpeningHigh, s.off]);
    final showCropBorders = showReaderSection ||
        _hit(query, [s.cropBorders, s.cropBordersSubtitle]);
    final showSmartStatusBar = showReaderSection ||
        _hit(query, [s.smartStatusBar, s.smartStatusBarSubtitle]);
    final showReader = showReadingDirection ||
        showReaderBackground ||
        showSharpening ||
        showCropBorders ||
        showSmartStatusBar;

    final showDownloadsSection = _hit(query, [s.downloadEngine]);
    final showConcurrentImages =
        showDownloadsSection || _hit(query, [s.concurrentImages]);
    final showConcurrentChapters =
        showDownloadsSection || _hit(query, [s.concurrentChapters]);
    final showCompression = showDownloadsSection || _hit(query, [
          s.compression,
          s.compressionSubtitle,
          s.compressionOff,
          s.compressionBalanced,
          s.compressionStrong,
        ]);
    final showSmartOffline = showDownloadsSection || _hit(query, [
          s.smartOffline,
          s.smartOfflineSubtitle,
          s.disabled,
          s.smartOfflineOneChapter,
          s.smartOfflineTwoChapters,
          s.smartOfflineThreeChapters,
          s.smartOfflineFiveChapters,
        ]);
    final showAutoDeleteRead = showDownloadsSection ||
        _hit(query, [s.autoDeleteRead, s.autoDeleteReadSubtitle]);
    final showWifiOnly = showDownloadsSection ||
        _hit(query, [s.wifiOnly, s.wifiOnlySubtitle]);
    final showStorageLimit = showDownloadsSection ||
        _hit(query, [s.storageLimit, s.storageLimitSubtitle, s.storageUnlimited]);
    final showDownloadSchedule = showDownloadsSection || _hit(query, [
          s.downloadSchedule,
          s.downloadScheduleSubtitle,
          s.scheduleFrom,
          s.scheduleTo,
          s.scheduleHint,
        ]);
    final showDownloads = showConcurrentImages ||
        showConcurrentChapters ||
        showCompression ||
        showSmartOffline ||
        showAutoDeleteRead ||
        showWifiOnly ||
        showStorageLimit ||
        showDownloadSchedule;

    final showBackupsSection = _hit(query, [s.backupsAndExport]);
    final showAutomaticBackups = showBackupsSection ||
        _hit(query, [s.automaticBackups, s.backupsOff]);
    final showCreateBackup = showBackupsSection ||
        _hit(query, [s.createBackupNow, s.noBackupsYet, s.create]);
    final showExportBackup = showBackupsSection ||
        _hit(query, [s.exportBackupJson, s.exportBackupJsonSubtitle]);
    final showImportBackup = showBackupsSection ||
        _hit(query, [s.importBackupJson, s.importBackupJsonSubtitle]);
    final showExportMal = showBackupsSection ||
        _hit(query, [s.exportMal, s.exportMalSubtitle]);
    final showImportMal = showBackupsSection ||
        _hit(query, [s.importMal, s.importMalSubtitle]);
    final showImportMalUrl = showBackupsSection ||
        _hit(query, [s.importMalUrl, s.importMalUrlSubtitle]);
    final showBackups = showAutomaticBackups ||
        showCreateBackup ||
        showExportBackup ||
        showImportBackup ||
        showExportMal ||
        showImportMal ||
        showImportMalUrl;

    final showStorageSection = _hit(query, [s.storageAndCache]);
    final showAutoClearCache = showStorageSection || _hit(query, [
          s.autoClearCache,
          s.autoClearCacheSubtitle,
          s.cacheThreeDays,
          s.cacheSevenDaysRecommended,
          s.cacheFourteenDays,
          s.cacheThirtyDays,
          s.disabled,
        ]);
    final showClearCache = showStorageSection ||
        _hit(query, [s.clearCache, s.clearCacheSubtitle, s.clear]);
    final showStorage = showAutoClearCache || showClearCache;

    final showExperimentalSection = _hit(query, [s.experimental]);
    final ms = ModelsStrings(isRu);
    final showExperimentalParallax = showExperimentalSection ||
        _hit(query, [s.experimentalParallax, s.experimentalParallaxSubtitle]);
    final showExperimentalModels = showExperimentalSection ||
        _hit(query, [
          ms.sectionTitle,
          ms.sectionSubtitle,
          ms.depthPurpose,
          ms.depthDescription,
          ms.download,
          ms.installed,
          ms.notInstalled,
        ]);
    final showExperimental = showExperimentalParallax || showExperimentalModels;
    final modelService = ref.watch(modelManagerProvider);

    final showUpdatesSection = _hit(query, [s.updates]);
    final showUpdatesStatus = showUpdatesSection || _hit(query, [
          s.versionLabel(currentVersionStr),
          s.versionWithStore(currentVersionStr, fdroid: isFdroidBuild),
          s.checkReleasesNote,
          s.storeUpdatesNote(fdroid: isFdroidBuild),
          s.updateReady,
          s.downloading(''),
          s.update,
          s.check,
        ]);
    final showUpdateChannel = showUpdatesSection ||
        _hit(query, [s.updateChannel, s.updateChannelSubtitle, 'Stable', 'Beta/Dev']);
    final showCheckOnLaunch = showUpdatesSection ||
        _hit(query, [s.checkOnLaunch, s.checkOnLaunchSubtitle]);
    // Store builds display only the store note card, without channel or auto-check rows.
    final showUpdates = isStoreBuild
        ? showUpdatesStatus
        : (showUpdatesStatus || showUpdateChannel || showCheckOnLaunch);

    final showAboutSection = _hit(query, [s.aboutApp]);
    final showAbout = showAboutSection ||
        _hit(query, [s.aboutDescription, 'Manga Loader', s.version(currentVersionStr)]);

    final anyVisible = showAppearance ||
        showNotifications ||
        showReader ||
        showDownloads ||
        showBackups ||
        showStorage ||
        showExperimental ||
        showUpdates ||
        showAbout;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (scrollToTopIfNeeded(_scrollController)) return;
        final navigator = Navigator.of(context);
        if (navigator.canPop()) {
          navigator.pop();
        } else {
          context.go('/');
        }
      },
      child: Scaffold(
      appBar: AppBar(title: Text(s.title)),
      body: DesktopWidthLimit(
        maxWidth: DesktopLayout.formMaxWidth,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                isDesktopPlatform ? 24 : 16,
                isDesktopPlatform ? 16 : 12,
                isDesktopPlatform ? 24 : 16,
                4,
              ),
              child: _buildSearchField(s),
            ),
            Expanded(
              child: ListView(
            controller: _scrollController,
            padding: EdgeInsets.fromLTRB(
              isDesktopPlatform ? 24 : 16,
              isDesktopPlatform ? 12 : 8,
              isDesktopPlatform ? 24 : 16,
              isDesktopPlatform ? 24 : 16,
            ),
            children: [
          if (_query.trim().isNotEmpty && !anyVisible) _buildNoResults(s),
          if (showAppearance) ...[
          // 1. Theme & Appearance
          _buildSectionHeader(s.appearanceAndLanguage, Icons.palette_outlined),
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _withDividers([
                  if (showTheme) ...[
                    Text(
                      s.themeMode,
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: context.tokens.textStrong),
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<ThemeMode>(
                      style: SegmentedButton.styleFrom(
                        selectedBackgroundColor: context.tokens.accent,
                        selectedForegroundColor: context.tokens.onAccent,
                        foregroundColor: context.tokens.textPrimary,
                      ),
                      segments: [
                        ButtonSegment(value: ThemeMode.system, label: Text(s.themeSystem)),
                        ButtonSegment(value: ThemeMode.dark, label: Text(s.themeDark)),
                        ButtonSegment(value: ThemeMode.light, label: Text(s.themeLight)),
                      ],
                      selected: {currentTheme},
                      onSelectionChanged: (val) {
                        ref.read(themeModeProvider.notifier).setThemeMode(val.first);
                      },
                    ),
                  ],
                  if (showLanguage) ...[
                    Text(
                      s.interfaceLanguage,
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: context.tokens.textStrong),
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<String>(
                      style: SegmentedButton.styleFrom(
                        selectedBackgroundColor: context.tokens.accent,
                        selectedForegroundColor: context.tokens.onAccent,
                        foregroundColor: context.tokens.textPrimary,
                      ),
                      segments: [
                        ButtonSegment(value: 'system', label: Text(s.languageAuto)),
                        const ButtonSegment(value: 'ru', label: Text('Русский')),
                        const ButtonSegment(value: 'en', label: Text('English')),
                      ],
                      selected: {currentLocaleCode},
                      onSelectionChanged: (val) {
                        final code = val.first;
                        if (code == 'system') {
                          ref.read(localeProvider.notifier).setLocale(null);
                        } else {
                          ref.read(localeProvider.notifier).setLocale(Locale(code));
                        }
                        final nextIsRu = StreakNotificationService.resolveIsRuFromCode(
                          code == 'system' ? null : code,
                        );
                        StreakNotificationService.scheduleDailyStreakReminder(
                          isRu: nextIsRu,
                          enabled: ref.read(streakNotificationsEnabledProvider),
                        );
                      },
                    ),
                  ],
                  if (showTextScale) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.uiTextScale,
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: context.tokens.textStrong),
                          ),
                        ),
                        Text(
                          s.uiTextScaleValue(ref.watch(uiTextScaleProvider)),
                          style: TextStyle(fontWeight: FontWeight.bold, color: context.tokens.accent),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.uiTextScaleSubtitle,
                      style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                    ),
                    Slider(
                      value: ref.watch(uiTextScaleProvider).toDouble(),
                      min: kUiTextScaleMin.toDouble(),
                      max: kUiTextScaleMax.toDouble(),
                      divisions:
                          (kUiTextScaleMax - kUiTextScaleMin) ~/ kUiTextScaleStep,
                      activeColor: context.tokens.accent,
                      label: s.uiTextScaleValue(ref.watch(uiTextScaleProvider)),
                      onChanged: (value) => ref
                          .read(uiTextScaleProvider.notifier)
                          .setPercent(value.round()),
                    ),
                  ],
                  if (showAmoled)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: Icon(Icons.brightness_2_rounded, color: context.tokens.accent),
                      title: Text(s.amoledMode),
                      subtitle: Text(
                        s.amoledSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      value: ref.watch(amoledModeProvider),
                      onChanged: (val) => ref.read(amoledModeProvider.notifier).setAmoled(val),
                    ),
                  if (showStreakReminders)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: const Icon(Icons.local_fire_department_rounded, color: Color(0xFFFF9800)),
                      title: Text(s.streakReminders),
                      subtitle: Text(
                        s.streakRemindersSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      value: ref.watch(streakNotificationsEnabledProvider),
                      onChanged: (val) {
                        ref.read(streakNotificationsEnabledProvider.notifier).setEnabled(val);
                        if (val) {
                          StreakNotificationService.scheduleDailyStreakReminder(isRu: isRu, enabled: true);
                        } else {
                          StreakNotificationService.cancelReminder();
                        }
                      },
                    ),
                  if (showRecap)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.auto_awesome_rounded, color: context.tokens.accent),
                      title: Text(s.mangaRecap),
                      subtitle: Text(
                        s.mangaRecapSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => MangaRecapModal.show(context),
                    ),
                  if (showAchievements)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.emoji_events_rounded, color: Color(0xFFFFD700)),
                      title: Text(s.achievements),
                      subtitle: Text(
                        s.achievementsSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => GoRouter.of(context).push('/achievements'),
                    ),
                  if (showStatistics)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.bar_chart_rounded, color: Color(0xFF64B5F6)),
                      title: Text(s.readingStatistics),
                      subtitle: Text(
                        s.readingStatisticsSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => GoRouter.of(context).push('/statistics'),
                    ),
                  if (showChapterNotifications)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: Icon(Icons.notifications_active_rounded, color: context.tokens.accent),
                      title: Text(s.chapterNotifications),
                      subtitle: Text(
                        s.chapterNotificationsSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      value: ref.watch(chapterNotificationsEnabledProvider),
                      onChanged: (val) => ref.read(chapterNotificationsEnabledProvider.notifier).setEnabled(val),
                    ),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 20),
          ],

          // 2. Notification timing
          if (showNotifications) ...[
          _buildSectionHeader(
            s.notificationsAndQuietHours,
            Icons.notifications_none_rounded,
          ),
          _buildNotificationTimingCard(
            isRu,
            showQuietHours: showQuietHours,
            showDigest: showDigest,
          ),
          const SizedBox(height: 20),
          ],

          if (showReader) ...[
          // 3. Reader Defaults
          _buildSectionHeader(s.readerDefaults, Icons.chrome_reader_mode_outlined),
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: Column(
              children: _withDividers([
                if (showReadingDirection)
                  ListTile(
                    leading: Icon(Icons.swap_vert_rounded, color: context.tokens.accent),
                    title: Text(s.readingDirection),
                    subtitle: Text(
                      _readerDefaultMode == 'vertical'
                        ? s.readingDirectionVerticalWebtoon
                        : (_readerDefaultMode == 'rtl'
                            ? s.readingDirectionRightToLeft
                            : s.readingDirectionLeftToRight),
                      style: TextStyle(color: context.tokens.textPrimary, fontSize: 12),
                    ),
                    trailing: PopupMenuButton<String>(
                      initialValue: _readerDefaultMode,
                      color: context.tokens.surfaceRaised,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      onSelected: (val) => setState(() => _readerDefaultMode = val),
                      itemBuilder: (ctx) => [
                        PopupMenuItem(value: 'vertical', child: Text(s.verticalWebtoon)),
                        PopupMenuItem(value: 'rtl', child: Text(s.readingDirectionRightToLeft)),
                        PopupMenuItem(value: 'ltr', child: Text(s.readingDirectionLeftToRight)),
                      ],
                    ),
                  ),
                if (showReaderBackground)
                  ListTile(
                    leading: Icon(Icons.format_color_fill_rounded, color: context.tokens.accent),
                    title: Text(s.readerBackground),
                    subtitle: Text(
                      _readerDefaultBg == 'black' ? s.readerBackgroundBlack : (_readerDefaultBg == 'darkGrey' ? s.readerBackgroundDarkGrey : s.readerBackgroundWhite),
                      style: TextStyle(color: context.tokens.textPrimary, fontSize: 12),
                    ),
                    trailing: PopupMenuButton<String>(
                      initialValue: _readerDefaultBg,
                      color: context.tokens.surfaceRaised,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      onSelected: (val) => setState(() => _readerDefaultBg = val),
                      itemBuilder: (ctx) => [
                        PopupMenuItem(value: 'black', child: Text(s.readerBackgroundBlack)),
                        PopupMenuItem(value: 'darkGrey', child: Text(s.readerBackgroundDarkGrey)),
                        PopupMenuItem(value: 'white', child: Text(s.readerBackgroundWhite)),
                      ],
                    ),
                  ),
                if (showSharpening)
                  ListTile(
                    leading: Icon(Icons.auto_awesome_rounded, color: context.tokens.accent),
                    title: Text(s.sharpeningFilter),
                    subtitle: Text(
                      _sharpeningMode == 'subtle' ? s.sharpeningSubtle : (_sharpeningMode == 'high' ? s.sharpeningHigh : s.off),
                      style: TextStyle(color: context.tokens.textPrimary, fontSize: 12),
                    ),
                    trailing: PopupMenuButton<String>(
                      initialValue: _sharpeningMode,
                      color: context.tokens.surfaceRaised,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      onSelected: (val) => setState(() => _sharpeningMode = val),
                      itemBuilder: (ctx) => [
                        PopupMenuItem(value: 'off', child: Text(s.off)),
                        PopupMenuItem(value: 'subtle', child: Text(s.sharpeningSubtle)),
                        PopupMenuItem(value: 'high', child: Text(s.sharpeningHigh)),
                      ],
                    ),
                  ),
                if (showCropBorders)
                  SwitchListTile(
                    secondary: Icon(Icons.crop_free_rounded, color: context.tokens.accent),
                    title: Text(s.cropBorders),
                    subtitle: Text(s.cropBordersSubtitle, style: TextStyle(fontSize: 12, color: context.tokens.textPrimary)),
                    value: _cropBorders,
                    onChanged: (val) => setState(() => _cropBorders = val),
                  ),
                if (showSmartStatusBar)
                  SwitchListTile(
                    secondary: Icon(Icons.battery_charging_full_rounded, color: context.tokens.accent),
                    title: Text(s.smartStatusBar),
                    subtitle: Text(s.smartStatusBarSubtitle, style: TextStyle(fontSize: 12, color: context.tokens.textPrimary)),
                    value: _smartStatusBar,
                    onChanged: (val) => setState(() => _smartStatusBar = val),
                  ),
              ], dividerIndent: 56),
            ),
          ),
          const SizedBox(height: 20),
          ],

          if (showDownloads) ...[
          // 4. Downloads Configuration
          _buildSectionHeader(s.downloadEngine, Icons.downloading_rounded),
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _withDividers([
                  if (showConcurrentImages)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(s.concurrentImages, style: const TextStyle(fontWeight: FontWeight.bold)),
                            ),
                            const SizedBox(width: 8),
                            Text('${ref.watch(downloadConcurrencyImagesProvider)}', style: TextStyle(color: context.tokens.accent, fontWeight: FontWeight.bold, fontSize: 16)),
                          ],
                        ),
                        Slider(
                          value: ref.watch(downloadConcurrencyImagesProvider).toDouble(),
                          min: 1,
                          max: 30,
                          divisions: 29,
                          activeColor: context.tokens.accent,
                          onChanged: (v) => ref.read(downloadConcurrencyImagesProvider.notifier).setConcurrency(v.toInt()),
                        ),
                      ],
                    ),
                  if (showConcurrentChapters)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(s.concurrentChapters, style: const TextStyle(fontWeight: FontWeight.bold)),
                            ),
                            const SizedBox(width: 8),
                            Text('${ref.watch(downloadConcurrencyChaptersProvider)}', style: TextStyle(color: context.tokens.accent, fontWeight: FontWeight.bold, fontSize: 16)),
                          ],
                        ),
                        Slider(
                          value: ref.watch(downloadConcurrencyChaptersProvider).toDouble(),
                          min: 1,
                          max: 5,
                          divisions: 4,
                          activeColor: context.tokens.accent,
                          onChanged: (v) => ref.read(downloadConcurrencyChaptersProvider.notifier).setConcurrency(v.toInt()),
                        ),
                      ],
                    ),
                  if (showCompression)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.compress_rounded, color: context.tokens.accent),
                      title: Text(s.compression),
                      subtitle: Text(
                        s.compressionSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      trailing: DropdownButton<int>(
                        value: ref.watch(downloadCompressionProvider),
                        dropdownColor: context.tokens.surfaceRaised,
                        style: TextStyle(color: context.tokens.textStrong, fontSize: 13),
                        underline: const SizedBox(),
                        items: [
                          DropdownMenuItem(value: 0, child: Text(s.compressionOff)),
                          DropdownMenuItem(value: 1, child: Text(s.compressionBalanced)),
                          DropdownMenuItem(value: 2, child: Text(s.compressionStrong)),
                        ],
                        onChanged: (val) {
                          if (val != null) {
                            ref.read(downloadCompressionProvider.notifier).setLevel(val);
                          }
                        },
                      ),
                    ),
                  if (showSmartOffline)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.offline_pin_outlined, color: context.tokens.accent),
                      title: Text(s.smartOffline),
                      subtitle: Text(
                        s.smartOfflineSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      trailing: DropdownButton<int>(
                        value: ref.watch(smartAutoDownloadCountProvider),
                        dropdownColor: context.tokens.surfaceRaised,
                        style: TextStyle(color: context.tokens.textStrong, fontSize: 13),
                        underline: const SizedBox(),
                        items: [
                          DropdownMenuItem(value: 0, child: Text(s.disabled)),
                          DropdownMenuItem(value: 1, child: Text(s.smartOfflineOneChapter)),
                          DropdownMenuItem(value: 2, child: Text(s.smartOfflineTwoChapters)),
                          DropdownMenuItem(value: 3, child: Text(s.smartOfflineThreeChapters)),
                          DropdownMenuItem(value: 5, child: Text(s.smartOfflineFiveChapters)),
                        ],
                        onChanged: (val) {
                          if (val != null) {
                            ref.read(smartAutoDownloadCountProvider.notifier).setCount(val);
                          }
                        },
                      ),
                    ),
                  if (showAutoDeleteRead)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: Icon(Icons.auto_delete_rounded, color: context.tokens.accent),
                      title: Text(s.autoDeleteRead),
                      subtitle: Text(
                        s.autoDeleteReadSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      value: ref.watch(autoDeleteReadChaptersProvider),
                      onChanged: (val) => ref.read(autoDeleteReadChaptersProvider.notifier).setAutoDelete(val),
                    ),
                  if (showWifiOnly)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: Icon(Icons.wifi_rounded, color: context.tokens.accent),
                      title: Text(s.wifiOnly),
                      subtitle: Text(
                        s.wifiOnlySubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      value: ref.watch(wifiOnlyDownloadsProvider),
                      onChanged: (val) =>
                          ref.read(wifiOnlyDownloadsProvider.notifier).setEnabled(val),
                    ),
                  if (showStorageLimit)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.sd_storage_rounded, color: context.tokens.accent),
                      title: Text(s.storageLimit),
                      subtitle: Text(
                        s.storageLimitSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      trailing: DropdownButton<int>(
                        value: _storageLimitValue(ref.watch(downloadsStorageLimitProvider)),
                        dropdownColor: context.tokens.surfaceRaised,
                        style: TextStyle(color: context.tokens.textStrong, fontSize: 13),
                        underline: const SizedBox(),
                        items: [
                          for (final mb in _storageLimitOptions)
                            DropdownMenuItem(
                              value: mb,
                              child: Text(s.storageLimitOption(mb)),
                            ),
                        ],
                        onChanged: (val) {
                          if (val != null) {
                            ref.read(downloadsStorageLimitProvider.notifier).setLimitMb(val);
                            // Lowering the cap below the current usage should free
                            // space immediately instead of waiting for the next
                            // finished download.
                            unawaited(DownloadQueueService.instance.enforceStorageLimit());
                          }
                        },
                      ),
                    ),
                  if (showDownloadSchedule)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: Icon(Icons.bedtime_rounded, color: context.tokens.accent),
                      title: Text(s.downloadSchedule),
                      subtitle: Text(
                        s.downloadScheduleSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      value: ref.watch(downloadScheduleProvider).enabled,
                      onChanged: (val) => ref.read(downloadScheduleProvider.notifier).update(
                            ref.read(downloadScheduleProvider).copyWith(enabled: val),
                          ),
                    ),
                  if (showDownloadSchedule && ref.watch(downloadScheduleProvider).enabled) ...[
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.nightlight_round, color: context.tokens.accent),
                      title: Text(s.scheduleFrom),
                      trailing: _buildHourDropdown(
                        ref.watch(downloadScheduleProvider).startHour,
                        (hour) => ref.read(downloadScheduleProvider.notifier).update(
                              ref.read(downloadScheduleProvider).copyWith(startHour: hour),
                            ),
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.wb_sunny_rounded, color: context.tokens.accent),
                          title: Text(s.scheduleTo),
                          trailing: _buildHourDropdown(
                            ref.watch(downloadScheduleProvider).endHour,
                            (hour) => ref.read(downloadScheduleProvider.notifier).update(
                                  ref.read(downloadScheduleProvider).copyWith(endHour: hour),
                                ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            s.scheduleHint,
                            style: TextStyle(fontSize: 12, color: context.tokens.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ],
                ]),
              ),
            ),
          ),
          const SizedBox(height: 20),
          ],

          if (showBackups) ...[
          // 5. Backups & Restore
          _buildSectionHeader(s.backupsAndExport, Icons.backup_rounded),
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: Column(
              children: _withDividers([
                if (showAutomaticBackups)
                  ListTile(
                    leading: Icon(Icons.schedule_send_rounded, color: context.tokens.accent),
                    title: Text(s.automaticBackups),
                    subtitle: Text(
                      _backupIntervalLabel(selectedBackupInterval, isRu),
                      style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                    ),
                    trailing: DropdownButton<int>(
                      value: selectedBackupInterval,
                      dropdownColor: context.tokens.surfaceRaised,
                      style: TextStyle(color: context.tokens.textStrong, fontSize: 13),
                      underline: const SizedBox(),
                      items: [
                        for (final days in const [0, 1, 3, 7, 30])
                          DropdownMenuItem(
                            value: days,
                            child: Text(
                              days == 0
                                  ? s.off
                                  : Plural.days(days, isRu ? 'ru' : 'en'),
                            ),
                          ),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          ref.read(autoBackupIntervalProvider.notifier).setDays(val);
                        }
                      },
                    ),
                  ),
                if (showCreateBackup) ...[
                  ListTile(
                    leading: Icon(Icons.save_alt_rounded, color: context.tokens.accent),
                    title: Text(s.createBackupNow),
                    subtitle: Text(
                      _lastBackupAt == null
                          ? s.noBackupsYet
                          : s.lastBackup(_formatBackupMoment(_lastBackupAt!)),
                      style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                    ),
                    trailing: OutlinedButton(
                      onPressed: _isBackingUp ? null : () => _createBackupNow(isRu),
                      child: _isBackingUp
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : Text(s.create),
                    ),
                  ),
                  if (_lastBackupPath != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(56, 10, 16, 12),
                      child: Text(
                        _lastBackupPath!,
                        style: TextStyle(fontSize: 11, color: context.tokens.accent, height: 1.3),
                      ),
                    ),
                ],
                if (showExportBackup)
                  ListTile(
                    leading: Icon(Icons.file_download_outlined, color: context.tokens.accent),
                    title: Text(s.exportBackupJson),
                    subtitle: Text(s.exportBackupJsonSubtitle, style: TextStyle(fontSize: 12, color: context.tokens.textPrimary)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _exportBackup(isRu),
                  ),
                if (showImportBackup)
                  ListTile(
                    leading: Icon(Icons.file_upload_outlined, color: context.tokens.accent),
                    title: Text(s.importBackupJson),
                    subtitle: Text(s.importBackupJsonSubtitle, style: TextStyle(fontSize: 12, color: context.tokens.textPrimary)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _importBackup(isRu),
                  ),
                if (showExportMal)
                  ListTile(
                    leading: const Icon(Icons.import_export_rounded, color: Color(0xFF2E7D32)),
                    title: Text(s.exportMal),
                    subtitle: Text(s.exportMalSubtitle, style: TextStyle(fontSize: 12, color: context.tokens.textPrimary)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _exportMalXml(isRu),
                  ),
                if (showImportMal)
                  ListTile(
                    leading: const Icon(Icons.download_for_offline_outlined, color: Color(0xFF2E7D32)),
                    title: Text(s.importMal),
                    subtitle: Text(s.importMalSubtitle, style: TextStyle(fontSize: 12, color: context.tokens.textPrimary)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _importMalXml(isRu),
                  ),
                if (showImportMalUrl)
                  ListTile(
                    leading: const Icon(Icons.link_rounded, color: Color(0xFF2E7D32)),
                    title: Text(s.importMalUrl),
                    subtitle: Text(
                      s.importMalUrlSubtitle,
                      style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _importMalFromUrl(isRu),
                  ),
              ], dividerIndent: 56),
            ),
          ),
          const SizedBox(height: 20),
          ],

          if (showStorage) ...[
          // 6. Cache & Storage
          _buildSectionHeader(s.storageAndCache, Icons.storage_rounded),
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: Column(
              children: _withDividers([
                if (showAutoClearCache)
                  ListTile(
                    leading: Icon(Icons.auto_delete_outlined, color: context.tokens.accent),
                    title: Text(s.autoClearCache),
                    subtitle: Text(
                      s.autoClearCacheSubtitle,
                      style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                    ),
                    trailing: DropdownButton<int>(
                      value: ref.watch(autoClearCacheDaysProvider),
                      dropdownColor: context.tokens.surfaceRaised,
                      style: TextStyle(color: context.tokens.textStrong, fontSize: 13),
                      underline: const SizedBox(),
                      items: [
                        DropdownMenuItem(value: 0, child: Text(s.disabled)),
                        DropdownMenuItem(value: 3, child: Text(s.cacheThreeDays)),
                        DropdownMenuItem(value: 7, child: Text(s.cacheSevenDaysRecommended)),
                        DropdownMenuItem(value: 14, child: Text(s.cacheFourteenDays)),
                        DropdownMenuItem(value: 30, child: Text(s.cacheThirtyDays)),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          ref.read(autoClearCacheDaysProvider.notifier).setDays(val);
                        }
                      },
                    ),
                  ),
                if (showClearCache)
                  ListTile(
                  leading: Icon(Icons.cleaning_services_rounded, color: context.tokens.accent),
                  title: Text(s.clearCache),
                  subtitle: Text(
                    s.clearCacheSubtitle,
                    style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                  ),
                  trailing: OutlinedButton(
                    onPressed: _isClearingCache ? null : () => _clearAllCaches(isRu),
                    child: _isClearingCache
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(s.clear),
                  ),
                ),
              ], dividerIndent: 56),
            ),
          ),
          const SizedBox(height: 20),
          ],

          // 6.1 Experimental features
          if (showExperimental) ...[
          _buildSectionHeader(s.experimental, Icons.science_outlined),
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: Column(
              children: _withDividers([
                if (showExperimentalParallax)
                  SwitchListTile(
                    secondary: Icon(Icons.view_in_ar_rounded, color: context.tokens.accent),
                    title: Text(s.experimentalParallax),
                    subtitle: Text(
                      s.experimentalParallaxSubtitle,
                      style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                    ),
                    value: ref.watch(experimentalParallaxProvider),
                    onChanged: (val) => ref.read(experimentalParallaxProvider.notifier).setEnabled(val),
                  ),
                if (showExperimentalModels)
                  _buildExperimentalModels(ms, modelService),
              ], dividerIndent: 56),
            ),
          ),
          const SizedBox(height: 20),
          ],

          // 7. Updates
          if (showUpdates) ...[
          _buildSectionHeader(s.updates, Icons.system_update_rounded),
          if (isStoreBuild)
            Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: context.tokens.border),
              ),
              child: ListTile(
                leading: Icon(Icons.storefront_rounded, color: context.tokens.accent),
                title: Text(
                  s.versionWithStore(currentVersionStr, fdroid: isFdroidBuild),
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: context.tokens.textStrong),
                ),
                subtitle: Text(
                  s.storeUpdatesNote(fdroid: isFdroidBuild),
                  style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                ),
              ),
            )
          else
            Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: context.tokens.border),
              ),
              child: Column(
                children: [
                  if (showUpdatesStatus)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    s.versionLabel(currentVersionStr),
                                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: context.tokens.textStrong),
                                  ),
                                  if (availableUpdate != null && availableUpdate.hasUpdate) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: context.tokens.accent,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        availableUpdate.tagName,
                                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: context.tokens.onAccent),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 4),
                              if (downloadState.status == UpdateDownloadStatus.downloading) ...[
                                Text(
                                  s.downloading((downloadState.progress * 100).toStringAsFixed(0)),
                                  style: TextStyle(color: context.tokens.accent, fontSize: 12, fontWeight: FontWeight.bold),
                                ),
                                const SizedBox(height: 6),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: LinearProgressIndicator(
                                    value: downloadState.progress > 0 ? downloadState.progress : null,
                                    backgroundColor: context.tokens.border,
                                    valueColor: AlwaysStoppedAnimation<Color>(context.tokens.accent),
                                    minHeight: 4,
                                  ),
                                ),
                              ] else if (downloadState.status == UpdateDownloadStatus.completed) ...[
                                Text(
                                  s.updateReady,
                                  style: const TextStyle(color: Colors.greenAccent, fontSize: 12, fontWeight: FontWeight.bold),
                                ),
                              ] else ...[
                                Text(
                                  s.checkReleasesNote,
                                  style: TextStyle(color: context.tokens.textSecondary, fontSize: 12),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Builder(
                          builder: (context) {
                            if (downloadState.status == UpdateDownloadStatus.completed && downloadState.downloadedFile != null) {
                              return FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: Colors.green.shade800,
                                  foregroundColor: context.tokens.onAccent,
                                ),
                                onPressed: () => AppUpdateDownloader.installOrOpen(downloadState.downloadedFile!),
                                icon: const Icon(Icons.install_mobile_rounded, size: 18),
                                label: Text(s.install),
                              );
                            }
                            if (downloadState.status == UpdateDownloadStatus.downloading) {
                              return OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: context.tokens.error,
                                  side: BorderSide(color: context.tokens.error),
                                ),
                                onPressed: () {
                                  AppUpdateDownloader.cancel();
                                  ref.read(updateDownloadStateProvider.notifier).state = const UpdateDownloadState();
                                },
                                child: Text(s.cancel),
                              );
                            }
                            if (availableUpdate != null && availableUpdate.hasUpdate) {
                              return FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: context.tokens.accent,
                                  foregroundColor: context.tokens.onAccent,
                                ),
                                onPressed: () => _showUpdateSheet(context, availableUpdate, isRu),
                                icon: const Icon(Icons.system_update_rounded, size: 18),
                                label: Text(s.update),
                              );
                            }
                            return FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: context.tokens.accent,
                                foregroundColor: context.tokens.onAccent,
                              ),
                              onPressed: _isCheckingUpdates ? null : () => _checkUpdates(isRu),
                              icon: _isCheckingUpdates 
                                ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: context.tokens.onAccent))
                                : const Icon(Icons.refresh_rounded, size: 18),
                              label: Text(s.check),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  if (showUpdateChannel) ...[
                  if (showUpdatesStatus) const Divider(height: 1, indent: 16, endIndent: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s.updateChannel, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                              const SizedBox(height: 2),
                              Text(
                                s.updateChannelSubtitle,
                                style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                              ),
                            ],
                          ),
                        ),
                        SegmentedButton<UpdateChannel>(
                          segments: const [
                            ButtonSegment(
                              value: UpdateChannel.stable,
                              label: Text('Stable'),
                            ),
                            ButtonSegment(
                              value: UpdateChannel.beta,
                              label: Text('Beta/Dev'),
                            ),
                          ],
                          selected: {ref.watch(updateChannelProvider)},
                          onSelectionChanged: (Set<UpdateChannel> newSelection) {
                            ref.read(updateChannelProvider.notifier).setChannel(newSelection.first);
                          },
                        ),
                      ],
                    ),
                  ),
                  ],
                  if (showCheckOnLaunch) ...[
                  if (showUpdatesStatus || showUpdateChannel)
                    const Divider(height: 1, indent: 16, endIndent: 16),
                  SwitchListTile(
                    secondary: Icon(Icons.schedule_rounded, color: context.tokens.accent),
                    title: Text(s.checkOnLaunch),
                    subtitle: Text(
                      s.checkOnLaunchSubtitle,
                      style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                    ),
                    value: ref.watch(autoCheckUpdatesProvider),
                    onChanged: (val) => ref.read(autoCheckUpdatesProvider.notifier).setAutoCheck(val),
                  ),
                  ],
                ],
              ),
            ),
          const SizedBox(height: 20),
          ],

          // 8. About
          if (showAbout) ...[
          _buildSectionHeader(s.aboutApp, Icons.info_outline_rounded),
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Manga Loader', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: context.tokens.textStrong)),
                  const SizedBox(height: 4),
                  Text(
                    s.version(currentVersionStr),
                    style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    s.aboutDescription,
                    style: TextStyle(fontSize: 12, color: context.tokens.textSecondary, height: 1.4),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 32),
          ],
          ],
            ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchField(SettingsStrings s) {
    return TextField(
      controller: _searchController,
      onChanged: _onQueryChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: s.searchHint,
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: s.searchClear,
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: _clearSearch,
              ),
        isDense: true,
      ),
    );
  }

  Widget _buildNoResults(SettingsStrings s) {
    final query = _query.trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
      child: Column(
        children: [
          const Icon(Icons.search_off_rounded, size: 48, color: Colors.grey),
          const SizedBox(height: 16),
          Text(
            s.searchNoResultsTitle,
            textAlign: TextAlign.center,
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: context.tokens.textStrong),
          ),
          const SizedBox(height: 6),
          Text(
            s.searchNoResults(query),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: context.tokens.textPrimary, height: 1.35),
          ),
          const SizedBox(height: 4),
          Text(
            s.searchNoResultsHint,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: context.tokens.textSecondary, height: 1.35),
          ),
          const SizedBox(height: 2),
          Text(
            s.searchHintExamples,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: context.tokens.textSecondary, height: 1.35),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _clearSearch,
            icon: const Icon(Icons.close_rounded, size: 18),
            label: Text(s.searchClear),
          ),
        ],
      ),
    );
  }

  /// Puts a divider between present entries and drops nulls, so a filtered card
  /// never starts or ends with a stray separator.
  List<Widget> _withDividers(List<Widget?> items, {double dividerIndent = 0}) {
    final present = items.whereType<Widget>().toList();
    final result = <Widget>[];
    for (var i = 0; i < present.length; i++) {
      if (i > 0) result.add(Divider(height: 1, indent: dividerIndent));
      result.add(present[i]);
    }
    return result;
  }

  Widget _buildNotificationTimingCard(
    bool isRu, {
    required bool showQuietHours,
    required bool showDigest,
  }) {
    final s = SettingsStrings(isRu);
    final quiet = ref.watch(quietHoursProvider);
    final digestEnabled = ref.watch(chapterDigestProvider);

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: context.tokens.border),
      ),
      child: Column(
        children: _withDividers([
          if (showQuietHours) ...[
            SwitchListTile(
              secondary: Icon(Icons.bedtime_rounded, color: context.tokens.accent),
              title: Text(s.quietHours),
              subtitle: Text(
                s.quietHoursSubtitle,
                style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
              ),
              value: quiet.enabled,
              onChanged: (val) =>
                  ref.read(quietHoursProvider.notifier).update(quiet.copyWith(enabled: val)),
            ),
            if (quiet.enabled) ...[
              ListTile(
                leading: Icon(Icons.nightlight_round, color: context.tokens.accent),
                title: Text(s.quietHoursStart),
                trailing: _buildHourDropdown(
                  quiet.startHour,
                  (hour) =>
                      ref.read(quietHoursProvider.notifier).update(quiet.copyWith(startHour: hour)),
                ),
              ),
              ListTile(
                leading: Icon(Icons.wb_sunny_rounded, color: context.tokens.accent),
                title: Text(s.quietHoursEnd),
                trailing: _buildHourDropdown(
                  quiet.endHour,
                  (hour) =>
                      ref.read(quietHoursProvider.notifier).update(quiet.copyWith(endHour: hour)),
                ),
              ),
            ],
          ],
          if (showDigest)
            SwitchListTile(
              secondary: Icon(Icons.mark_email_unread_rounded, color: context.tokens.accent),
              title: Text(s.dailyDigest),
              subtitle: Text(
                s.dailyDigestSubtitle,
                style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
              ),
              value: digestEnabled,
              onChanged: (val) => ref.read(chapterDigestProvider.notifier).setEnabled(val),
            ),
        ], dividerIndent: 56),
      ),
    );
  }

  Widget _buildHourDropdown(int value, ValueChanged<int> onChanged) {
    final safeValue = value.clamp(0, 23);
    return DropdownButton<int>(
      value: safeValue,
      dropdownColor: context.tokens.surfaceRaised,
      style: TextStyle(color: context.tokens.textStrong, fontSize: 13),
      underline: const SizedBox(),
      items: [
        for (var hour = 0; hour < 24; hour++)
          DropdownMenuItem(
            value: hour,
            child: Text('${hour.toString().padLeft(2, '0')}:00'),
          ),
      ],
      onChanged: (val) {
        if (val != null) onChanged(val);
      },
    );
  }

  String _backupIntervalLabel(int days, bool isRu) {
    final s = SettingsStrings(isRu);
    if (days <= 0) {
      return s.backupsOff;
    }
    return s.backupEvery(Plural.days(days, isRu ? 'ru' : 'en'));
  }

  Widget _buildExperimentalModels(
    ModelsStrings ms,
    ModelManagerService service,
  ) {
    final models = service.models;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.memory_rounded, color: context.tokens.accent, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ms.sectionTitle,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: context.tokens.textStrong,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      ms.sectionSubtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.tokens.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (models.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else
            for (var i = 0; i < models.length; i++) ...[
              if (i > 0)
                Divider(height: 20, color: context.tokens.border),
              _buildModelRow(ms, service, models[i]),
            ],
        ],
      ),
    );
  }

  Widget _buildModelRow(
    ModelsStrings ms,
    ModelManagerService service,
    ModelInfo model,
  ) {
    final purpose =
        model.purpose == 'depth' ? ms.depthPurpose : ms.sectionTitle;
    final description =
        model.purpose == 'depth' ? ms.depthDescription : '';
    final downloading = service.isDownloading(model.id);
    final progress = service.progressFor(model.id).clamp(0.0, 1.0);
    final failed = service.hasFailed(model.id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                model.purpose == 'depth'
                    ? Icons.terrain_rounded
                    : Icons.extension_outlined,
                size: 20,
                color: context.tokens.accent,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          purpose,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: context.tokens.textStrong,
                          ),
                        ),
                      ),
                      if (model.installed)
                        const Icon(
                          Icons.check_circle_rounded,
                          size: 16,
                          color: Colors.green,
                        ),
                    ],
                  ),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      description,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.tokens.textPrimary,
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    '${ms.size(model.sizeBytes)} · ${ms.license(model.license)}',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: context.tokens.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (downloading)
          Row(
            children: [
              Expanded(
                child: LinearProgressIndicator(
                  value: progress.toDouble(),
                  minHeight: 4,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                ms.percent((progress * 100).round()),
                style: TextStyle(
                  fontSize: 11.5,
                  color: context.tokens.textSecondary,
                ),
              ),
              const SizedBox(width: 4),
              TextButton(
                onPressed: () => service.cancelDownload(model.id),
                child: Text(ms.cancel),
              ),
            ],
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (failed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    ms.downloadFailed,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: Colors.redAccent,
                    ),
                  ),
                ),
              Row(
                children: [
                  if (model.installed)
                    OutlinedButton.icon(
                      onPressed: () => _confirmDeleteModel(
                        ms,
                        service,
                        model.id,
                        purpose,
                      ),
                      icon: const Icon(Icons.delete_outline_rounded, size: 16),
                      label: Text(ms.delete),
                    )
                  else
                    FilledButton.icon(
                      onPressed: () => service.download(model.id),
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: Text(ms.download),
                    ),
                  const SizedBox(width: 10),
                  Text(
                    model.installed ? ms.installed : ms.notInstalled,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: context.tokens.textSecondary,
                    ),
                  ),
                ],
              ),
            ],
          ),
      ],
    );
  }

  Future<void> _confirmDeleteModel(
    ModelsStrings ms,
    ModelManagerService service,
    String modelId,
    String purpose,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ms.deleteTitle),
        content: Text(ms.deleteConfirm(purpose)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ms.keepAction),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ms.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await service.deleteModel(modelId);
    } catch (error) {
      debugPrint('Model delete failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ms.downloadFailed)),
        );
      }
    }
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: context.tokens.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: context.tokens.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}
