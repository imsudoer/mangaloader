import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/l10n/strings/reader_strings.dart';
import 'package:mangaloader/l10n/strings/error_strings.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/providers/download_provider.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/providers/continue_reading_provider.dart';
import 'package:mangaloader/providers/reading_history_provider.dart';
import 'package:mangaloader/providers/streak_provider.dart';
import 'package:mangaloader/src/rust/api/download_engine.dart' as rust_download;
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/cbz_export.dart' as rust_cbz;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/services/streak_notification_service.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/services/achievement_events.dart';
import 'package:mangaloader/services/reader_bookmarks.dart';
import 'package:mangaloader/services/local_file_shelf.dart';
import 'package:mangaloader/services/screen_wake_lock.dart';
import 'package:mangaloader/services/model_manager_service.dart';
import 'package:mangaloader/services/coloring_service.dart';
import 'package:mangaloader/src/rust/api/coloring.dart' as rust_coloring;
import 'package:mangaloader/widgets/manga_comments_modal.dart';
import 'package:mangaloader/widgets/error_placeholder.dart';
import 'package:mangaloader/widgets/reader_tiled_page.dart';
import 'package:mangaloader/widgets/reader_parallax_page.dart';
import 'package:mangaloader/widgets/reader_color_layer.dart';
import 'package:mangaloader/utils/reader_metrics.dart';
import 'package:mangaloader/utils/chapter_order.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/theme/app_theme.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';

enum ReadMode { ltr, rtl, vertical }
enum ReadBgColor { black, darkGrey, white }
enum ReadBoxFit { contain, cover, fitWidth }
enum ReadColorFilter { none, invert, sepia }
enum ReadSharpenMode { off, subtle, high }
enum DualPageMode { auto, single, dual }
enum TapZoneLayout { standard, inverted, horizontal, edgesOnly }

enum _ReaderMenuAction {
  previousChapter,
  nextChapter,
  chapterList,
  pageGrid,
  bookmarks,
  autoScroll,
  comments,
  reload,
  fullscreen,
}

enum _ReaderPreset { webtoon, mangaRtl, comicLtr }

class _StreamChapter {
  _StreamChapter({
    required this.chapter,
    required this.isDownloaded,
    required this.cbzPath,
    required this.onlinePages,
    required this.aspects,
    required this.pageCount,
  });

  final Chapter chapter;
  final bool isDownloaded;
  final String cbzPath;
  final List<ChapterPage> onlinePages;
  final List<double> aspects;
  final int pageCount;
}

const double _chapterTileExtent = 72;

class ReaderPage extends ConsumerStatefulWidget {
  final String slugUrl;
  final String volume;
  final String number;
  final int? branchId;
  final String? localCbzPath;

  /// Page the chapter should open on, used when a bookmark points into another
  /// chapter. Overrides the saved reading progress for that chapter.
  final int? initialPageIndex;
  
  const ReaderPage({
    super.key, 
    required this.slugUrl, 
    required this.volume, 
    required this.number,
    this.branchId,
    this.localCbzPath,
    this.initialPageIndex,
  });

  @override
  ConsumerState<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends ConsumerState<ReaderPage>
    with WidgetsBindingObserver {
  static const ReaderPrefs _defaultReaderPrefs = ReaderPrefs(
    mode: 'vertical',
    background: 'black',
    boxFit: 'contain',
    dualPage: 'auto',
    tapZones: 'standard',
    colorFilter: 'none',
    sharpen: 'off',
    cropBorders: false,
    cropPercent: 3.0,
    brightness: 1.0,
    autoScrollSpeed: 1.5,
    preloadRadius: 3,
    seamlessChapters: true,
  );

  final ValueNotifier<bool> _showControlsNotifier = ValueNotifier<bool>(false);
  ReadMode _readMode = ReadMode.vertical;
  ReadBgColor _bgColor = ReadBgColor.black;
  ReadBoxFit _boxFit = ReadBoxFit.contain;
  ReadColorFilter _filterMode = ReadColorFilter.none;
  ReadSharpenMode _sharpenMode = ReadSharpenMode.off;
  bool _upscaleEnabled = false;
  DualPageMode _dualPageMode = DualPageMode.auto;
  TapZoneLayout _tapZoneLayout = TapZoneLayout.standard;
  
  // Reading Time & Break Tracking
  DateTime _sessionStartTime = DateTime.now();
  int _continuousReadingMinutes = 0;
  Timer? _sessionTimer;
  
  // Crop borders
  bool _cropBorders = false;
  double _cropPercent = 3.0; // 3% margin crop
  
  // Smart HUD
  final bool _showHud = true;
  final ValueNotifier<int> _pageIndexNotifier = ValueNotifier<int>(0);

  double _zoomLevel = 1.0;
  final ValueNotifier<Matrix4> _verticalZoomTransform =
      ValueNotifier<Matrix4>(Matrix4.identity());
  final GlobalKey _verticalViewportKey = GlobalKey();
  final Map<int, Offset> _pinchPointers = {};
  double _pinchStartDistance = 0.0;
  double _pinchStartScale = 1.0;
  Offset _pinchStartFocal = Offset.zero;
  Offset _pinchStartTranslation = Offset.zero;
  bool _pinching = false;
  double _brightness = 1.0;
  bool _isFullscreen = false;
  bool _isAutoScrolling = false;
  double _autoScrollSpeed = 1.0;
  double _autoScrollMilestone = 0;
  int _preloadRadius = 4;
  Timer? _autoScrollTimer;
  
  bool _isLoading = true;
  bool _isDownloaded = false;
  String? _errorMessage;
  int _totalPages = 0;
  String _cbzPath = "";
  
  // For online reading
  List<ChapterPage> _onlinePages = [];
  
  // Memory cache for CBZ page bytes
  final Map<int, Uint8List> _pageCache = {};
  final Map<int, rust_cbz.CbzPageSlices> _pageSliceCache = {};
  int get _maxPageSliceHeight => Platform.isAndroid ? 4096 : 8192;

  // Exact page geometry: the reader reserves every page height from the image
  // aspect ratio before the first decode, so scrolling and jumping never depend
  // on estimates that change while images load.
  List<double> _pageAspects = [];
  List<double> _pageExtents = [];
  List<double> _pageStarts = [];
  int _aspectVersion = 0;
  int _metricsAspectVersion = -1;
  int _metricsPageCount = -1;
  double _metricsWidth = -1;
  double _metricsZoom = -1;
  double _metricsTopInset = 0;

  int _currentPageIndex = 0;
  PageController? _pageController;
  // Paged slides lock horizontal paging while one of them is zoomed; otherwise
  // PageView wins the gesture arena and the bitmap can never be dragged.
  int? _zoomedPageIndex;
  int _pageZoomResetToken = 0;
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();
  
  bool _isScrubbing = false;
  double _titleDragDx = 0;
  DateTime _lastPageWheel = DateTime.fromMillisecondsSinceEpoch(0);

  bool _seamlessChapters = true;
  bool _nextLookupPending = true;
  final List<_StreamChapter> _streamChapters = [];
  Chapter? _streamNextChapter;
  bool _streamLoadingNext = false;
  int _streamGeneration = 0;
  String _lastStreamProgressKey = '';
  _StreamChapter? _streamActiveChapter;
  int _streamActivePage = 0;
  bool _prefetchNeighbours = true;
  int _neighbourJob = 0;
  bool _keepScreenOn = false;
  bool _wakeLockHeld = false;
  bool _isAppForeground = true;
  bool _parallaxEnabled = false;
  final ValueNotifier<double> _pagePosition = ValueNotifier<double>(0);
  String _colorMode = 'off';
  double _colorIntensity = 0.85;
  List<rust_coloring.PaletteColor>? _colorPalette;
  Future<List<rust_coloring.PaletteColor>>? _paletteFuture;
  String _mangaCoverUrl = '';
  bool _coloringBuildingQueue = false;

  bool? _appliedDualLayout;
  
  Timer? _saveTimer;
  Future<void> _progressSave = Future<void>.value();
  bool _isExiting = false;
  bool _progressFlushed = false;
  int _mangaId = 0;
  String _lastNotifiedProgress = '';
  bool _updateMarkCleared = false;
  String _chapterTitle = "";
  
  // Chapter info for navigation & seamless transition
  Chapter? _prevChapter;
  Chapter? _nextChapter;
  String? _prevLocalCbzPath;
  String? _nextLocalCbzPath;
  List<Chapter> _allChapters = [];
  bool _isNextChapterPrefetched = false;
  List<ReaderBookmark> _bookmarks = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isAppForeground = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _restorePreferences();
    if (isDesktopPlatform) _showControlsNotifier.value = true;
    _sessionStartTime = DateTime.now();
    _sessionTimer = Timer.periodic(const Duration(minutes: 1), (timer) {
      _continuousReadingMinutes++;
      final now = DateTime.now();
      final elapsed = now.difference(_sessionStartTime).inSeconds;
      if (elapsed >= 30 && _mangaId > 0) {
        rust_storage.recordReadingSession(mangaId: _mangaId, seconds: elapsed);
        _sessionStartTime = now;
      }
      if (_continuousReadingMinutes == 120 && mounted) {
        final s = ReaderStrings.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppTokens.surfaceRaised,
            content: Row(
              children: [
                const Icon(Icons.timer_outlined, color: Colors.orangeAccent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s.breakReminder,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
            action: SnackBarAction(
              label: s.snooze,
              textColor: AppTokens.accent,
              onPressed: () {
                _continuousReadingMinutes = 90;
              },
            ),
            duration: const Duration(seconds: 8),
          ),
        );
      }
    });

    _scrollController.addListener(_onVerticalScroll);
    _chapterTitle = widget.localCbzPath != null
        ? widget.localCbzPath!
            .split(Platform.pathSeparator)
            .last
            .replaceAll(RegExp(r'\.(cbz|zip)$', caseSensitive: false), '')
            .replaceAll('_', ' ')
        : ReaderStrings(ref.read(localeProvider)?.languageCode != 'en')
            .chapterTitle(widget.volume, widget.number);
    _updateWindowTitle();
    // Localizations are not readable during initState, so the first load waits
    // for the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadChapter();
    });
  }

  void _restorePreferences() {
    final override = ref.read(titleReaderPrefsProvider)[widget.slugUrl];
    _applyReaderPrefs(override ?? ref.read(readerPrefsProvider));
  }

  void _resyncPreferencesWhileLoading() {
    if (!mounted || !_isLoading) return;
    _restorePreferences();
    setState(() {});
  }

  void _applyReaderPrefs(ReaderPrefs prefs) {
    _readMode = switch (prefs.mode) {
      'ltr' => ReadMode.ltr,
      'rtl' => ReadMode.rtl,
      _ => ReadMode.vertical,
    };
    _bgColor = switch (prefs.background) {
      'darkGrey' => ReadBgColor.darkGrey,
      'white' => ReadBgColor.white,
      _ => ReadBgColor.black,
    };
    _boxFit = switch (prefs.boxFit) {
      'cover' => ReadBoxFit.cover,
      'fitWidth' => ReadBoxFit.fitWidth,
      _ => ReadBoxFit.contain,
    };
    _dualPageMode = switch (prefs.dualPage) {
      'single' => DualPageMode.single,
      'dual' => DualPageMode.dual,
      _ => DualPageMode.auto,
    };
    _tapZoneLayout = switch (prefs.tapZones) {
      'inverted' => TapZoneLayout.inverted,
      'horizontal' => TapZoneLayout.horizontal,
      'edgesOnly' => TapZoneLayout.edgesOnly,
      _ => TapZoneLayout.standard,
    };
    _filterMode = switch (prefs.colorFilter) {
      'invert' => ReadColorFilter.invert,
      'sepia' => ReadColorFilter.sepia,
      _ => ReadColorFilter.none,
    };
    _sharpenMode = switch (prefs.sharpen) {
      'subtle' => ReadSharpenMode.subtle,
      'high' => ReadSharpenMode.high,
      _ => ReadSharpenMode.off,
    };
    _upscaleEnabled = prefs.upscale;
    _cropBorders = prefs.cropBorders;
    _cropPercent = prefs.cropPercent.clamp(1.0, 10.0);
    _brightness = prefs.brightness.clamp(0.2, 1.0);
    _autoScrollSpeed = prefs.autoScrollSpeed.clamp(0.5, 5.0);
    _preloadRadius = prefs.preloadRadius.clamp(1, 12);
    _seamlessChapters = prefs.seamlessChapters;
    _prefetchNeighbours = prefs.prefetchNeighbours;
    _keepScreenOn = prefs.keepScreenOn;
    _parallaxEnabled = prefs.parallax;
    _colorMode = prefs.colorMode == 'code' ? 'code' : 'off';
    _colorIntensity = prefs.colorIntensity.clamp(0.2, 1.0);
    _syncWakeLock();
    AchievementEvents.instance.addToSet(
      '${_readMode.name}_days',
      achievementDayKey(DateTime.now()),
    );
  }

  /// Snapshot of the live reader state in the persisted [ReaderPrefs] format.
  ReaderPrefs get _currentPrefs => ReaderPrefs(
        mode: _readMode.name,
        background: _bgColor.name,
        boxFit: _boxFit.name,
        dualPage: _dualPageMode.name,
        tapZones: _tapZoneLayout.name,
        colorFilter: _filterMode.name,
        sharpen: _sharpenMode.name,
        upscale: _upscaleEnabled,
        cropBorders: _cropBorders,
        cropPercent: _cropPercent,
        brightness: _brightness,
        autoScrollSpeed: _autoScrollSpeed,
        preloadRadius: _preloadRadius,
        seamlessChapters: _seamlessChapters,
        prefetchNeighbours: _prefetchNeighbours,
        keepScreenOn: _keepScreenOn,
        parallax: _parallaxEnabled,
        colorMode: _colorMode,
        colorIntensity: _colorIntensity,
      );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _isAppForeground) return;
    _isAppForeground = foreground;
    _syncWakeLock();
  }

  /// The wake lock is attached to the foreground window, so it is dropped when
  /// the app leaves the foreground and re-acquired when the reader returns.
  void _syncWakeLock() {
    final want = _keepScreenOn && _isAppForeground;
    if (want == _wakeLockHeld) return;
    _wakeLockHeld = want;
    if (want) {
      ScreenWakeLock.acquire();
    } else {
      ScreenWakeLock.release();
    }
  }

  /// Titles get their own override so manga (RTL) and webtoon entries can keep
  /// different profiles; locally opened CBZ files have no slug and only have the
  /// global profile to write to.
  void _persistPreferences() {
    final prefs = _currentPrefs;
    if (widget.slugUrl.isEmpty) {
      ref.read(readerPrefsProvider.notifier).update(prefs);
    } else {
      ref.read(titleReaderPrefsProvider.notifier).setForTitle(widget.slugUrl, prefs);
    }
  }

  bool get _hasTitleOverride =>
      widget.slugUrl.isNotEmpty &&
      ref.read(titleReaderPrefsProvider).containsKey(widget.slugUrl);

  /// Rebuilds the whole layout state from [prefs] while staying on the page the
  /// reader is currently showing, including across a vertical/paged switch.
  void _applyReaderPrefsKeepingPage(ReaderPrefs prefs) {
    final wasVertical = _readMode == ReadMode.vertical;
    setState(() {
      _applyReaderPrefs(prefs);
      final modeChanged = wasVertical != (_readMode == ReadMode.vertical);
      if (modeChanged) {
        _pageController?.dispose();
        _pageController = null;
        _pagePosition.value = 0;
        _appliedDualLayout = null;
        _zoomedPageIndex = null;
        _verticalZoomTransform.value = Matrix4.identity();
      }
      if (modeChanged || !_seamlessChapters) _resetStreamFeed();
      if (!_prefetchNeighbours) _neighbourJob++;
    });

    final isVertical = _readMode == ReadMode.vertical;
    if (!isVertical) _stopAutoScroll();
    if (isVertical && !wasVertical) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _jumpToPageIndex(_currentPageIndex);
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _maybeLoadStreamNextNearEnd();
    });
    if (_colorMode == 'code') {
      unawaited(_ensureColorPalette());
    }
  }

  void _updatePrefs(ReaderPrefs next) {
    _applyReaderPrefsKeepingPage(next);
    _persistPreferences();
  }

  void _resetReaderSettings() {
    _applyReaderPrefsKeepingPage(_defaultReaderPrefs);
    _persistPreferences();
  }

  void _clearTitleOverride() {
    if (!_hasTitleOverride) return;
    final global = ref.read(readerPrefsProvider);
    ref.read(titleReaderPrefsProvider.notifier).clearForTitle(widget.slugUrl);
    _applyReaderPrefsKeepingPage(global);
  }

  ReaderPrefs _prefsForPreset(_ReaderPreset preset) => switch (preset) {
        _ReaderPreset.webtoon => _currentPrefs.copyWith(
            mode: ReadMode.vertical.name,
            boxFit: ReadBoxFit.fitWidth.name,
            tapZones: TapZoneLayout.standard.name,
            autoScrollSpeed: 1.5,
          ),
        _ReaderPreset.mangaRtl => _currentPrefs.copyWith(
            mode: ReadMode.rtl.name,
            boxFit: ReadBoxFit.contain.name,
            dualPage: DualPageMode.auto.name,
            tapZones: TapZoneLayout.standard.name,
          ),
        _ReaderPreset.comicLtr => _currentPrefs.copyWith(
            mode: ReadMode.ltr.name,
            boxFit: ReadBoxFit.contain.name,
            dualPage: DualPageMode.single.name,
          ),
      };

  void _applyPreset(_ReaderPreset preset) {
    AchievementEvents.instance.addToSet('reader_presets', preset.name);
    _updatePrefs(_prefsForPreset(preset));
  }

  bool get _seamlessFeedActive =>
      _seamlessChapters &&
      _readMode == ReadMode.vertical &&
      widget.slugUrl.isNotEmpty;

  Chapter? get _pendingStreamChapter =>
      _streamChapters.isEmpty ? _nextChapter : _streamNextChapter;

  String _chapterKey(Chapter chapter) =>
      '${chapter.volume}|${chapter.number}|${chapter.branchId ?? ''}';

  void _resetStreamFeed() {
    _streamGeneration++;
    _streamChapters.clear();
    _streamNextChapter = null;
    _streamLoadingNext = false;
    _lastStreamProgressKey = '';
    _streamActiveChapter = null;
    _streamActivePage = 0;
  }

  bool _isVerticalNearBottom() {
    if (!_scrollController.hasClients) return false;
    final position = _scrollController.position;
    if (position.maxScrollExtent <= 0) return true;
    return position.maxScrollExtent - position.pixels <=
        MediaQuery.sizeOf(context).height * 1.5;
  }

  void _maybeLoadStreamNextNearEnd() {
    if (!_seamlessFeedActive || _streamLoadingNext) return;
    if (!_isVerticalNearBottom()) return;
    unawaited(_loadNextStreamChapter());
  }

  Future<void> _loadNextStreamChapter() async {
    if (!_seamlessFeedActive || _streamLoadingNext) return;
    final next = _pendingStreamChapter;
    if (next == null) return;
    final key = _chapterKey(next);
    if (_streamChapters.any((chapter) => _chapterKey(chapter.chapter) == key)) {
      return;
    }
    _streamLoadingNext = true;
    final generation = _streamGeneration;
    if (mounted) setState(() {});
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final cbzPath =
          '${appDir.path}/manga/${widget.slugUrl}/v${next.volume}_c${next.number}.cbz';
      final hasCbz = await File(cbzPath).exists();
      var fromCbz = false;
      List<ChapterPage> onlinePages = const [];
      List<double> aspects = [];
      var pageCount = 0;
      if (hasCbz) {
        try {
          final sizes = await rust_cbz.getCbzPageSizes(cbzPath: cbzPath);
          aspects = [
            for (final size in sizes)
              (size.width > 0 && size.height > 0)
                  ? size.width.toDouble() / size.height.toDouble()
                  : 0.0,
          ];
          pageCount = sizes.length;
          fromCbz = pageCount > 0;
        } catch (_) {}
      }
      if (!fromCbz) {
        onlinePages = await rust_api.getChapterPages(
          slugUrl: widget.slugUrl,
          volume: next.volume,
          number: next.number,
          branchId: next.branchId,
        );
        aspects = [
          for (final page in onlinePages)
            (page.width != null &&
                    page.height != null &&
                    page.width! > 0 &&
                    page.height! > 0)
                ? page.width!.toDouble() / page.height!.toDouble()
                : 0.0,
        ];
        pageCount = onlinePages.length;
      }
      if (!mounted || generation != _streamGeneration) return;
      if (pageCount <= 0) return;
      setState(() {
        _streamChapters.add(_StreamChapter(
          chapter: next,
          isDownloaded: fromCbz,
          cbzPath: fromCbz ? cbzPath : '',
          onlinePages: onlinePages,
          aspects: aspects,
          pageCount: pageCount,
        ));
        _streamNextChapter = chapterAfter(_allChapters, next);
      });
    } catch (error) {
      debugPrint('Stream next chapter failed: $error');
    } finally {
      _streamLoadingNext = false;
      if (mounted) setState(() {});
    }
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeLoadStreamNextNearEnd();
      });
    }
  }
  /// Aspect ratio used when a page has no usable image header. A portrait page is
  /// the safest estimate: a wrong short box is more visible than a slightly long one.
  static const double _fallbackAspect = 0.72;
  static const double _minAspect = 0.005;
  static const double _maxAspect = 50.0;
  static const double _pageGap = 1.0;

  double _aspectFor(int index) {
    if (index < _pageAspects.length) {
      final aspect = _pageAspects[index];
      if (aspect.isFinite && aspect > _minAspect && aspect < _maxAspect) return aspect;
    }
    return _fallbackAspect;
  }

  /// Recomputes page extents when the viewport width, zoom or page list changes.
  /// The result is what the vertical sliver uses for layout, so page offsets and
  /// the current page index are always exact instead of being guessed from the
  /// items that happen to be mounted.
  void _ensureVerticalMetrics(double width, double topInset) {
    if (_metricsWidth == width &&
        _metricsZoom == _zoomLevel &&
        _metricsPageCount == _totalPages &&
        _metricsAspectVersion == _aspectVersion &&
        _metricsTopInset == topInset) {
      return;
    }
    _metricsWidth = width;
    _metricsZoom = _zoomLevel;
    _metricsPageCount = _totalPages;
    _metricsAspectVersion = _aspectVersion;
    _metricsTopInset = topInset;

    _pageExtents = List<double>.generate(_totalPages, (index) {
      return width * _zoomLevel / _aspectFor(index) + _pageGap;
    });
    _pageStarts = computeReaderPageStarts(
      extents: _pageExtents,
      topInset: topInset,
    );
  }

  int _pageIndexAtOffset(double offset) {
    if (_pageStarts.isEmpty) return 0;
    final focus = offset + MediaQuery.sizeOf(context).height * 0.35;
    var low = 0;
    var high = _pageStarts.length - 1;
    while (low < high) {
      final mid = (low + high + 1) >> 1;
      if (_pageStarts[mid] <= focus) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  /// Online pages occasionally come without dimensions. The first decoded frame
  /// then reports the real aspect ratio, and the reserved extent is corrected once.
  void _onMeasuredAspect(int index, double aspect) {
    if (index < 0 || index >= _totalPages) return;
    if (!aspect.isFinite || aspect <= _minAspect || aspect >= _maxAspect) return;
    while (_pageAspects.length <= index) {
      _pageAspects.add(0);
    }
    if ((_pageAspects[index] - aspect).abs() < 0.001) return;
    _pageAspects[index] = aspect;
    _aspectVersion++;
    if (mounted) setState(() {});
  }

  double _pageOffsetFor(int index) {
    return readerPageOffset(
      starts: _pageStarts,
      topInset: _metricsTopInset,
      index: index,
    );
  }

  int _slideForPageIndex(int pageIndex, bool isDual) =>
      isDual ? pageIndex ~/ 2 : pageIndex;

  int _slideCount(bool isDual) =>
      isDual ? (_totalPages + 1) ~/ 2 : _totalPages;

  /// The slide mapping depends on the viewport (auto dual-page mode kicks in on wide
  /// screens), so the controller has to be rebuilt when that mapping changes.
  void _syncDualLayout(bool isDual) {
    if (_appliedDualLayout == isDual) return;
    final hadLayout = _appliedDualLayout != null;
    _appliedDualLayout = isDual;
    if (!hadLayout) return;

    final slide = _slideForPageIndex(_currentPageIndex, isDual)
        .clamp(0, _slideCount(isDual) > 0 ? _slideCount(isDual) - 1 : 0);
    final previous = _pageController;
    _pageController = _newPageController(slide);
    if (previous != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
  }

  PageController _newPageController(int initialPage) {
    final controller = PageController(initialPage: initialPage);
    controller.addListener(_syncPagePosition);
    _pagePosition.value = initialPage.toDouble();
    return controller;
  }

  void _onVerticalScroll() {
    if (_readMode != ReadMode.vertical || !_scrollController.hasClients) return;
    if (_isScrubbing) return;

    if (_totalPages > 1) {
      final currentVisible = _pageIndexAtOffset(_scrollController.offset);

      if (currentVisible != _currentPageIndex) {
        _currentPageIndex = currentVisible;
        _pageIndexNotifier.value = currentVisible;
        if (!_isDownloaded) _preloadImages(currentVisible);
        _scheduleSaveProgress();
      }
      if (_streamActiveChapter != null && currentVisible < _totalPages - 1) {
        _streamActiveChapter = null;
      }

      // Smart Next Chapter Preload (trigger when near end of chapter)
      if (_nextChapter != null && !_isNextChapterPrefetched) {
        final offset = _scrollController.offset;
        final maxExtent = _scrollController.position.maxScrollExtent;
        if (maxExtent > 0 && (offset >= maxExtent * 0.75 || maxExtent - offset < 2500)) {
          _isNextChapterPrefetched = true;
          _prefetchNextChapter(_nextChapter!);
        }
      }
    }

    _maybeLoadStreamNextNearEnd();
  }

  void _updateWindowTitle() {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      windowManager.setTitle("Manga Loader - $_chapterTitle");
    }
  }

  @override
  void dispose() {
    _sessionTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (_wakeLockHeld) {
      _wakeLockHeld = false;
      ScreenWakeLock.release();
    }
    final now = DateTime.now();
    final elapsed = now.difference(_sessionStartTime).inSeconds;
    if (elapsed > 0 && _mangaId > 0) {
      rust_storage.recordReadingSession(mangaId: _mangaId, seconds: elapsed);
    }
    _neighbourJob++;
    _streamGeneration++;
    _scrollController.removeListener(_onVerticalScroll);
    _verticalZoomTransform.dispose();
    _stopAutoScroll();
    _saveTimer?.cancel();
    _showControlsNotifier.dispose();
    _pageIndexNotifier.dispose();
    _pagePosition.dispose();
    if (!_progressFlushed && _mangaId > 0 && _totalPages > 0) {
      final activeStream = _streamActiveChapter;
      if (activeStream != null) {
        unawaited(_persistStreamProgress(activeStream, _streamActivePage));
      } else {
        rust_storage.saveReadingProgress(
          progress: ReadingPosition(
            mangaId: _mangaId,
            chapterVolume: widget.volume,
            chapterNumber: widget.number,
            pageIndex: _currentPageIndex,
            scrollPosition: 0.0,
            lastReadAt: DateTime.now().toIso8601String(),
          ),
        );
      }
    }
    if (widget.localCbzPath != null &&
        widget.localCbzPath!.isNotEmpty &&
        _totalPages > 0) {
      unawaited(LocalFileShelf.saveProgress(
        widget.localCbzPath!,
        _currentPageIndex,
        _totalPages,
      ));
    }
    _pageController?.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      windowManager.setTitle("Manga Loader");
      if (_isFullscreen) {
        windowManager.setFullScreen(false);
      }
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  /// Opening the reader counts as seeing the new chapters of a title, whichever
  /// screen led here (home, history, bookmarks, notifications, widget, deep link).
  Future<void> _clearUpdateMark() async {
    final mangaId = _mangaId;
    if (_updateMarkCleared || mangaId <= 0 || !mounted) return;
    try {
      await rust_storage.clearMangaUpdateMark(mangaId: mangaId);
    } catch (_) {
      return;
    }
    _updateMarkCleared = true;
    if (mounted) ref.invalidate(libraryUpdateMarksProvider);
  }

  Future<void> _loadChapter() async {
    if (ContentFilter.isBlockedText(widget.slugUrl) ||
        (widget.localCbzPath != null && ContentFilter.isBlockedText(widget.localCbzPath))) {
      setState(() {
        _isLoading = false;
        _errorMessage = ReaderStrings(
          ref.read(localeProvider)?.languageCode != 'en',
        ).contentBlocked;
      });
      return;
    }

    setState(() { _isLoading = true; _errorMessage = null; });
    _verticalZoomTransform.value = Matrix4.identity();
    _pinchPointers.clear();
    _pinching = false;
    _pageCache.clear();
    _pageSliceCache.clear();
    _onlinePages = [];
    _pageAspects = [];
    _aspectVersion++;
    _colorPalette = null;
    _paletteFuture = null;
    _nextLookupPending = true;
    _resetStreamFeed();
    _nextChapter = null;
    _prevChapter = null;
    _allChapters = [];

    final isRu = Localizations.localeOf(context).languageCode == 'ru';

    try {
      if (widget.localCbzPath != null && widget.localCbzPath!.isNotEmpty) {
        _cbzPath = widget.localCbzPath!;
        _isDownloaded = true;
        _totalPages = await rust_cbz.getCbzPageCount(cbzPath: _cbzPath);
        if (_totalPages == 0) {
          throw Exception(ReaderStrings(isRu).cbzReadFailed);
        }
        await _loadCbzAspects(_cbzPath);
      } else {
        if (widget.slugUrl.isNotEmpty) {
          var cached = await rust_storage.getCachedManga(slugUrl: widget.slugUrl);
          if (cached == null) {
            try {
              final remote = await rust_api.getMangaDetails(slugUrl: widget.slugUrl);
              _mangaId = remote.id;
              _mangaCoverUrl = remote.coverUrl;
            } catch (_) {}
          } else {
            _mangaId = cached.id;
            _mangaCoverUrl = cached.coverUrl;
          }

          if (_mangaId > 0) {
            unawaited(_clearUpdateMark());
            // Auto-enroll into library as reading if not already in any category
            try {
              final existingType = await rust_storage.getMangaListType(mangaId: _mangaId);
              if (existingType == null || existingType.isEmpty) {
                await rust_storage.addToList(mangaId: _mangaId, listType: 'reading');
              }
            } catch (e) {
              debugPrint("Auto add to library error: $e");
            }

            _isDownloaded = await rust_storage.isChapterDownloaded(
              mangaId: _mangaId, volume: widget.volume, number: widget.number
            );
            
            final progress = await rust_storage.getReadingProgress(mangaId: _mangaId);
            if (progress != null && progress.chapterVolume == widget.volume && progress.chapterNumber == widget.number) {
              _currentPageIndex = progress.pageIndex.toInt();
            }
          }
        }

        final appDir = await getApplicationDocumentsDirectory();
        _cbzPath = '${appDir.path}/manga/${widget.slugUrl}/v${widget.volume}_c${widget.number}.cbz';

        if (File(_cbzPath).existsSync()) {
          try {
            _totalPages = await rust_cbz.getCbzPageCount(cbzPath: _cbzPath);
            if (_totalPages > 0) {
              _isDownloaded = true;
            } else {
              _isDownloaded = false;
            }
          } catch (_) {
            _isDownloaded = false;
          }
        } else {
          _isDownloaded = false;
        }

        if (_isDownloaded) {
          await _loadCbzAspects(_cbzPath);
        }
        
        if (!_isDownloaded) {
          _onlinePages = await rust_api.getChapterPages(
            slugUrl: widget.slugUrl, 
            volume: widget.volume, 
            number: widget.number,
            branchId: widget.branchId,
          );
          _totalPages = _onlinePages.length;
          _pageAspects = [
            for (final page in _onlinePages)
              (page.width != null && page.height != null && page.width! > 0 && page.height! > 0)
                  ? page.width!.toDouble() / page.height!.toDouble()
                  : 0.0,
          ];
          _aspectVersion++;
          if (_totalPages > 0) {
            _preloadImages(_currentPageIndex);
          }
        }
        
        _findNextChapter();
      }
    } catch (e) {
      _errorMessage = e.toString();
      debugPrint("Error loading chapter: $e");
    }

    // A bookmark opened from another chapter wins over the saved progress,
    // otherwise the jump would land on the wrong page.
    final initialPage = widget.initialPageIndex;
    if (initialPage != null && initialPage >= 0 && initialPage < _totalPages) {
      _currentPageIndex = initialPage;
    }

    if (_currentPageIndex >= _totalPages) {
      _currentPageIndex = 0;
    }

    _zoomedPageIndex = null;

    // The paged controller is created on the first layout pass, once the viewport
    // (and therefore the single/dual page mapping) is known.
    _pageController?.dispose();
    _pageController = null;
    _appliedDualLayout = null;
    _pageIndexNotifier.value = _currentPageIndex;

    if (_isDownloaded && _totalPages > 0) {
      AchievementEvents.instance.increment('offline_reads');
    }

    setState(() => _isLoading = false);
    if (_totalPages > 0) _scheduleSaveProgress();
    if (_colorMode == 'code') unawaited(_ensureColorPalette());
    
    // For vertical mode, scroll to saved position after first frame
    if (_totalPages > 0 && _currentPageIndex > 0 && _readMode == ReadMode.vertical) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _jumpToPageIndex(_currentPageIndex);
      });
    }
    unawaited(_loadBookmarks());
  }

  void _jumpToPageIndex(int targetIndex) {
    if (targetIndex < 0 || targetIndex >= _totalPages) return;
    if (targetIndex == _totalPages - 1 && _totalPages > 1) {
      AchievementEvents.instance.increment('jump_to_end');
    }
    _streamActiveChapter = null;
    _currentPageIndex = targetIndex;
    _pageIndexNotifier.value = targetIndex;

    if (_readMode != ReadMode.vertical) {
      final controller = _pageController;
      if (controller != null && controller.hasClients) {
        final slide = _slideForPageIndex(targetIndex, _appliedDualLayout ?? false);
        controller.jumpToPage(slide.clamp(0, _slideCount(_appliedDualLayout ?? false) - 1));
      }
    } else if (_scrollController.hasClients) {
      _ensureVerticalMetrics(
        _verticalContentWidth(context),
        _verticalTopInset(context),
      );
      final maxExtent = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(_pageOffsetFor(targetIndex).clamp(0.0, maxExtent));
    }
    _scheduleSaveProgress();
  }

  Future<void> _findNextChapter() async {
    final generation = _streamGeneration;
    try {
      if (widget.slugUrl.isNotEmpty) {
        List<Chapter> chapters = const [];
        try {
          chapters = await rust_api.getChapters(slugUrl: widget.slugUrl);
        } catch (_) {
          if (_mangaId > 0) {
            chapters = await rust_storage.getCachedChapters(mangaId: _mangaId);
          }
        }
        if (chapters.isEmpty && _mangaId > 0) {
          chapters = await rust_storage.getCachedChapters(mangaId: _mangaId);
        }
        if (!mounted || generation != _streamGeneration) return;
        final sorted = sortedChapters(chapters);
        _allChapters = sorted;
        _prevChapter = chapterAdjacentTo(
          sorted,
          volume: widget.volume,
          number: widget.number,
          step: -1,
        );
        _nextChapter = chapterAdjacentTo(
          sorted,
          volume: widget.volume,
          number: widget.number,
          step: 1,
        );
        if (_prevChapter != null) {
          unawaited(_prefetchPreviousChapter(_prevChapter!));
        }
        if (_nextChapter != null) {
          _prefetchNextChapter(_nextChapter!);
        }
      } else if (widget.localCbzPath != null && widget.localCbzPath!.isNotEmpty) {
        final file = File(widget.localCbzPath!);
        final dir = file.parent;
        if (dir.existsSync()) {
          final files = dir.listSync().whereType<File>().where((f) {
            final ext = f.path.split('.').last.toLowerCase();
            return ext == 'cbz' || ext == 'zip';
          }).toList();

          files.sort((a, b) => a.path.compareTo(b.path));
          final idx = files.indexWhere((f) => f.path == file.path);
          if (idx != -1) {
            if (idx > 0) {
              _prevLocalCbzPath = files[idx - 1].path;
            }
            if (idx + 1 < files.length) {
              _nextLocalCbzPath = files[idx + 1].path;
            }
          }
        }
      }
    } catch (error) {
      debugPrint('Chapter adjacency lookup failed: $error');
    } finally {
      if (mounted && generation == _streamGeneration) {
        _nextLookupPending = false;
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _maybeLoadStreamNextNearEnd();
        });
      }
    }
  }
  bool _smartDownloadTriggered = false;

  Future<void> _checkSmartAutoDownload() async {
    if (_smartDownloadTriggered || widget.slugUrl.isEmpty || _mangaId == 0) return;
    final autoCount = ref.read(smartAutoDownloadCountProvider);
    if (autoCount <= 0) return;

    _smartDownloadTriggered = true;
    try {
      final currentIndex = findChapterIndex(
        _allChapters,
        volume: widget.volume,
        number: widget.number,
      );
      if (currentIndex == -1) return;

      final requests = <ChapterDownloadRequest>[];
      for (int i = currentIndex + 1; i < _allChapters.length && requests.length < autoCount; i++) {
        final ch = _allChapters[i];
        if (ch.isPaid) continue;
        final isDownloaded = await rust_storage.isChapterDownloaded(
          mangaId: _mangaId,
          volume: ch.volume,
          number: ch.number,
        );
        if (!isDownloaded) {
          requests.add(ChapterDownloadRequest(
            volume: ch.volume,
            number: ch.number,
            branchId: ch.branchId,
          ));
        }
      }

      if (requests.isNotEmpty) {
        final appDir = await getApplicationDocumentsDirectory();
        final stream = rust_download.startChapterDownload(
          slugUrl: widget.slugUrl,
          mangaId: _mangaId,
          chapters: requests,
          appDir: appDir.path,
          concurrentImages: ref.read(downloadConcurrencyImagesProvider),
          compression: ref.read(downloadCompressionProvider),
        );
        stream.listen((p) {
          ref.read(downloadProvider.notifier).addProgress(p);
        });
      }
    } catch (_) {}
  }

  Future<void> _prefetchNextChapter(Chapter next) async {
    _checkSmartAutoDownload();
    if (!_prefetchNeighbours) return;
    await _warmChapterPages(next);
  }

  /// Previous chapters are opened less often than the next one, so they get a
  /// shallower warm-up: the page list and the first couple of images.
  Future<void> _prefetchPreviousChapter(Chapter previous) async {
    if (!_prefetchNeighbours) return;
    await _warmChapterPages(previous, maxPages: 2);
  }

  /// Loads the page list of [chapter] and caches its first screens. Nothing is
  /// written to the visible reader state, so a failure is silent.
  Future<void> _warmChapterPages(Chapter chapter, {int? maxPages}) async {
    final job = _neighbourJob;
    try {
      if (widget.slugUrl.isEmpty || _mangaId <= 0) return;
      final isDownloaded = await rust_storage.isChapterDownloaded(
        mangaId: _mangaId,
        volume: chapter.volume,
        number: chapter.number,
      );
      if (!mounted || job != _neighbourJob) return;
      if (isDownloaded) return;

      final pages = await rust_api.getChapterPages(
        slugUrl: widget.slugUrl,
        volume: chapter.volume,
        number: chapter.number,
        branchId: chapter.branchId,
      );
      if (!mounted || job != _neighbourJob) return;

      if (pages.isEmpty) return;
      final prefetchCount = (maxPages ?? _preloadRadius.clamp(1, 6))
          .clamp(1, pages.length);
      for (var i = 0; i < prefetchCount && i < pages.length; i++) {
        if (!mounted || job != _neighbourJob) return;
        unawaited(
          precacheImage(
            CachedNetworkImageProvider(
              _resolveImageUrl(pages[i].url),
              headers: const {'Referer': 'https://mangalib.org/'},
            ),
            context,
          ).catchError((_) {}),
        );
      }
    } catch (_) {}
  }

  String _pageSourceKey(int index) {
    if (_isDownloaded) return 'cbz:$index:$_cbzPath';
    if (index < _onlinePages.length) {
      return 'url:${_resolveImageUrl(_onlinePages[index].url)}';
    }
    return 'page:$index';
  }

  String _streamSourceKey(_StreamChapter chapter, int index) {
    if (chapter.isDownloaded) return 'cbz:$index:${chapter.cbzPath}';
    if (index < chapter.onlinePages.length) {
      return 'url:${_resolveImageUrl(chapter.onlinePages[index].url)}';
    }
    return 'stream:${chapter.chapter.volume}:${chapter.chapter.number}:$index';
  }

  String _parallaxKey(String sourceKey, bool hasDepthModel) =>
      '$sourceKey:${hasDepthModel ? 'model' : 'heuristic'}';

  Future<Uint8List?> _loadPageBytes(int index) async {
    if (_isDownloaded) return _getCbzPage(index);
    if (index < 0 || index >= _onlinePages.length) return null;
    final url = _resolveImageUrl(_onlinePages[index].url);
    try {
      final file = await DefaultCacheManager().getSingleFile(
        url,
        headers: const {'Referer': 'https://mangalib.org/'},
      );
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _loadStreamPageBytes(
    _StreamChapter chapter,
    int index,
  ) async {
    if (chapter.isDownloaded) {
      try {
        return Uint8List.fromList(
          await rust_cbz.readCbzPage(
            cbzPath: chapter.cbzPath,
            pageIndex: index,
          ),
        );
      } catch (_) {
        return null;
      }
    }
    if (index < 0 || index >= chapter.onlinePages.length) return null;
    final url = _resolveImageUrl(chapter.onlinePages[index].url);
    try {
      final file = await DefaultCacheManager().getSingleFile(
        url,
        headers: const {'Referer': 'https://mangalib.org/'},
      );
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _loadExternalChapterPage(
    String? cbzPath,
    List<ChapterPage>? pages,
    int index,
  ) async {
    if (cbzPath != null) {
      try {
        return Uint8List.fromList(
          await rust_cbz.readCbzPage(cbzPath: cbzPath, pageIndex: index),
        );
      } catch (_) {
        return null;
      }
    }
    if (pages == null || index < 0 || index >= pages.length) return null;
    final url = _resolveImageUrl(pages[index].url);
    try {
      final file = await DefaultCacheManager().getSingleFile(
        url,
        headers: const {'Referer': 'https://mangalib.org/'},
      );
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<rust_cbz.CbzPageSlices?> _loadStreamCbzSlices(
    _StreamChapter chapter,
    int index,
  ) async {
    try {
      return await rust_cbz.readCbzPageForDisplay(
        cbzPath: chapter.cbzPath,
        pageIndex: index,
        maxSliceHeight: _maxPageSliceHeight,
      );
    } catch (_) {
      return null;
    }
  }

  void _onStreamMeasuredAspect(
    _StreamChapter chapter,
    int index,
    double aspect,
  ) {
    if (!aspect.isFinite || aspect <= 0) return;
    while (chapter.aspects.length <= index) {
      chapter.aspects.add(0);
    }
    if ((chapter.aspects[index] - aspect).abs() < 0.001) return;
    chapter.aspects[index] = aspect;
    if (mounted) setState(() {});
  }

  void _onStreamPageFocus(_StreamChapter chapter, int pageIndex) {
    final key = '${chapter.chapter.volume}|${chapter.chapter.number}|$pageIndex';
    _streamActiveChapter = chapter;
    _streamActivePage = pageIndex;
    if (_lastStreamProgressKey == key) return;
    _lastStreamProgressKey = key;
    unawaited(_persistStreamProgress(chapter, pageIndex));
  }

  Future<void> _persistStreamProgress(
    _StreamChapter chapter,
    int pageIndex,
  ) async {
    if (_mangaId <= 0) return;
    try {
      final total = chapter.pageCount;
      final threshold = total <= 1 ? 1 : (total * 0.9).ceil();
      final completed = total > 0 && (pageIndex + 1) >= threshold;
      await rust_storage.saveReadingProgress(
        progress: ReadingPosition(
          mangaId: _mangaId,
          chapterVolume: chapter.chapter.volume,
          chapterNumber: chapter.chapter.number,
          pageIndex: pageIndex,
          scrollPosition: 0.0,
          lastReadAt: DateTime.now().toIso8601String(),
        ),
      );
      await rust_storage.markChapterRead(
        mangaId: _mangaId,
        volume: chapter.chapter.volume,
        number: chapter.chapter.number,
        pageIndex: pageIndex,
        totalPages: total,
        isCompleted: completed,
      );
    } catch (_) {}
  }

  Future<List<rust_coloring.PaletteColor>> _ensureColorPalette() {
    final existing = _colorPalette;
    if (existing != null) return Future.value(existing);
    return _paletteFuture ??= _buildColorPalette();
  }

  Future<List<rust_coloring.PaletteColor>> _buildColorPalette() async {
    var palette = <rust_coloring.PaletteColor>[];
    try {
      var coverUrl = _mangaCoverUrl;
      if (coverUrl.isEmpty && widget.slugUrl.isNotEmpty) {
        final cached = await rust_storage.getCachedManga(slugUrl: widget.slugUrl);
        coverUrl = cached?.coverUrl ?? '';
      }
      if (coverUrl.isNotEmpty) {
        final file = await DefaultCacheManager().getSingleFile(
          coverUrl,
          headers: const {'Referer': 'https://mangalib.org/'},
        );
        final bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) {
          palette = await rust_coloring.extractPalette(coverBytes: bytes);
        }
      }
    } catch (error) {
      debugPrint('Cover palette unavailable: $error');
    }
    if (palette.isEmpty) {
      palette = await rust_coloring.defaultPalette();
    }
    _colorPalette = palette;
    if (mounted) setState(() {});
    return palette;
  }

  bool _sameVolume(String a, String b) {
    final parsedA = double.tryParse(a.trim().replaceAll(',', '.'));
    final parsedB = double.tryParse(b.trim().replaceAll(',', '.'));
    if (parsedA != null && parsedB != null) return parsedA == parsedB;
    return a.trim() == b.trim();
  }

  Future<void> _showColoringPreviewDialog({required bool isRu}) async {
    final pageFuture = _loadPageBytes(_currentPageIndex);
    final paletteFuture = _ensureColorPalette();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _ColoringPreviewDialog(
        isRu: isRu,
        pageBytes: pageFuture,
        palette: paletteFuture,
        colorize: (bytes, palette) => ref
            .read(coloringServiceProvider)
            .colorizePreview(pageBytes: bytes, palette: palette),
        initialIntensity: _colorIntensity,
      ),
    );
  }

  Future<void> _startColoring({
    required bool volume,
    required bool isRu,
  }) async {
    if (_coloringBuildingQueue) return;
    _coloringBuildingQueue = true;
    final s = ReaderStrings(isRu);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final palette = await _ensureColorPalette();
      final jobs = <ColoringPageJob>[];
      if (!volume) {
        for (var i = 0; i < _totalPages; i++) {
          final pageIndex = i;
          jobs.add(ColoringPageJob(loadBytes: () => _loadPageBytes(pageIndex)));
        }
      } else {
        final chapters = _allChapters
            .where((chapter) => _sameVolume(chapter.volume, widget.volume))
            .toList();
        if (chapters.isEmpty) {
          for (var i = 0; i < _totalPages; i++) {
            final pageIndex = i;
            jobs.add(ColoringPageJob(loadBytes: () => _loadPageBytes(pageIndex)));
          }
        } else {
          Directory? appDir;
          try {
            appDir = await getApplicationDocumentsDirectory();
          } catch (_) {}
          final currentKey = '${widget.volume}|${widget.number}';
          final addedCurrent = <String>{};
          for (final chapter in chapters) {
            final matchesCurrent =
                '${chapter.volume}|${chapter.number}' == currentKey ||
                    chapterMatches(
                      chapter,
                      volume: widget.volume,
                      number: widget.number,
                    );
            if (matchesCurrent) {
              if (!addedCurrent.add(currentKey)) continue;
              for (var i = 0; i < _totalPages; i++) {
                final pageIndex = i;
                jobs.add(
                  ColoringPageJob(loadBytes: () => _loadPageBytes(pageIndex)),
                );
              }
              continue;
            }
            if (widget.slugUrl.isEmpty) continue;
            String? cbzPath;
            if (appDir != null) {
              final candidate =
                  '${appDir.path}/manga/${widget.slugUrl}/v${chapter.volume}_c${chapter.number}.cbz';
              if (await File(candidate).exists()) cbzPath = candidate;
            }
            List<ChapterPage>? pages;
            if (cbzPath == null) {
              try {
                pages = await rust_api.getChapterPages(
                  slugUrl: widget.slugUrl,
                  volume: chapter.volume,
                  number: chapter.number,
                  branchId: chapter.branchId,
                );
              } catch (_) {
                pages = null;
              }
            }
            var pageCount = pages?.length ?? 0;
            if (cbzPath != null) {
              try {
                pageCount =
                    (await rust_cbz.getCbzPageCount(cbzPath: cbzPath)).toInt();
              } catch (_) {
                pageCount = 0;
              }
            }
            for (var i = 0; i < pageCount; i++) {
              final pageIndex = i;
              final capturedCbz = cbzPath;
              final capturedPages = pages;
              jobs.add(
                ColoringPageJob(
                  loadBytes: () => _loadExternalChapterPage(
                    capturedCbz,
                    capturedPages,
                    pageIndex,
                  ),
                ),
              );
            }
          }
        }
      }
      if (jobs.isEmpty) {
        messenger.showSnackBar(SnackBar(content: Text(s.coloringNoPages)));
        return;
      }
      await ref
          .read(coloringServiceProvider)
          .startQueue(jobs: jobs, palette: palette);
    } catch (error) {
      debugPrint('Coloring queue start failed: $error');
    } finally {
      _coloringBuildingQueue = false;
    }
  }

  Color get _resolvedBgColor {
    switch (_bgColor) {
      case ReadBgColor.black: return Colors.black;
      case ReadBgColor.darkGrey: return AppTokens.surfaceDeep;
      case ReadBgColor.white: return Colors.white;
    }
  }

  BoxFit get _resolvedBoxFit {
    switch (_boxFit) {
      case ReadBoxFit.contain: return BoxFit.contain;
      case ReadBoxFit.cover: return BoxFit.cover;
      case ReadBoxFit.fitWidth: return BoxFit.fitWidth;
    }
  }

  String _resolveImageUrl(String rawUrl) {
    if (rawUrl.startsWith('http://') || rawUrl.startsWith('https://')) {
      return rawUrl;
    }
    if (rawUrl.startsWith('//manga')) {
      return 'https://img3.cdnlibs.org${rawUrl.substring(1)}';
    }
    if (rawUrl.startsWith('//')) {
      return 'https:$rawUrl';
    }
    if (rawUrl.startsWith('/')) {
      return 'https://img3.cdnlibs.org$rawUrl';
    }
    return 'https://img3.cdnlibs.org/$rawUrl';
  }

  void _preloadImages(int startIndex) {
    if (_isDownloaded || _onlinePages.isEmpty) return;
    final start = (startIndex - 1).clamp(0, _onlinePages.length - 1);
    final end = (startIndex + _preloadRadius).clamp(0, _onlinePages.length);
    for (int i = start; i < end; i++) {
      final url = _resolveImageUrl(_onlinePages[i].url);
      precacheImage(
        CachedNetworkImageProvider(url, headers: const {'Referer': 'https://mangalib.org/'}), 
        context
      );
    }
  }

  /// Reads page headers once, so the vertical reader knows every extent up front.
  /// A chapter whose headers cannot be read still opens with the portrait fallback.
  Future<void> _loadCbzAspects(String path) async {
    try {
      final sizes = await rust_cbz.getCbzPageSizes(cbzPath: path);
      _pageAspects = [
        for (final size in sizes)
          (size.width > 0 && size.height > 0)
              ? size.width.toDouble() / size.height.toDouble()
              : 0.0,
      ];
    } catch (e) {
      debugPrint("Error reading CBZ page sizes: $e");
      _pageAspects = [];
    }
    _aspectVersion++;
  }

  Future<Uint8List?> _getCbzPage(int index) async {
    if (_pageCache.containsKey(index)) return _pageCache[index];
    try {
      final bytes = await rust_cbz.readCbzPage(cbzPath: _cbzPath, pageIndex: index);
      final data = Uint8List.fromList(bytes);
      // Keep a small window of decoded archive entries so page flips feel instant
      // without pinning a full chapter of bytes in memory.
      _pageCache[index] = data;
      _pageCache.removeWhere((k, _) => (k - index).abs() > 6);
      return data;
    } catch (e) {
      debugPrint("Error reading CBZ page $index: $e");
      return null;
    }
  }

  Future<rust_cbz.CbzPageSlices?> _getCbzPageSlices(int index) async {
    final cached = _pageSliceCache[index];
    if (cached != null) return cached;
    try {
      final slices = await rust_cbz.readCbzPageForDisplay(
        cbzPath: _cbzPath,
        pageIndex: index,
        maxSliceHeight: _maxPageSliceHeight,
      );
      _pageSliceCache[index] = slices;
      _pageSliceCache.removeWhere((k, _) => (k - index).abs() > 2);
      return slices;
    } catch (e) {
      debugPrint("Error splitting CBZ page $index: $e");
      return null;
    }
  }

  void _syncPagePosition() {
    final controller = _pageController;
    if (controller == null || !controller.hasClients) return;
    final page = controller.page;
    if (page == null || !page.isFinite) return;
    _pagePosition.value = page;
  }

  void _onPageChanged(int index) {
    _currentPageIndex = index.clamp(0, _totalPages > 0 ? _totalPages - 1 : 0);
    _pageIndexNotifier.value = _currentPageIndex;
    if (_isAutoScrolling) AchievementEvents.instance.increment('autoscroll_pages');
    if (!_isDownloaded && index < _totalPages) _preloadImages(index);
    _scheduleSaveProgress();

    if (_nextChapter != null && !_isNextChapterPrefetched && index >= _totalPages - 3) {
      _isNextChapterPrefetched = true;
      _prefetchNextChapter(_nextChapter!);
    }
  }

  void _scheduleSaveProgress() {
    if (_totalPages <= 0) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 1), () {
      _progressSave = _progressSave
          .then((_) => _persistProgress())
          .catchError((Object e) {
        debugPrint("Error saving reading progress: $e");
      });
    });
  }

  Future<void> _flushProgress() async {
    _saveTimer?.cancel();
    await _progressSave;
    await _persistProgress();
  }

  void _notifyReadingProgressChanged({
    bool completed = false,
    bool force = false,
  }) {
    if (!mounted || _mangaId <= 0) return;
    final key = '$_mangaId|${widget.volume}/${widget.number}|${completed ? 1 : 0}';
    if (!force && key == _lastNotifiedProgress) return;
    _lastNotifiedProgress = key;
    // A chapter replaced with pushReplacement completes the parent route's push
    // future immediately, so the reader owns refreshing every screen that shows
    // progress instead of relying on callers to reload after the reader closes.
    ref.invalidate(mangaHistoryProvider(_mangaId));
    ref.invalidate(historyProvider);
    ref.invalidate(continueReadingProvider);
    unawaited(ref.read(libraryProvider.notifier).loadAll());
    unawaited(ref.read(streakProvider.notifier).loadStreak());
  }

  Future<void> _persistProgress() async {
    if (_totalPages <= 0) return;
    if (_mangaId == 0 && widget.slugUrl.isNotEmpty) {
      final cached = await rust_storage.getCachedManga(slugUrl: widget.slugUrl);
      if (cached != null) {
        _mangaId = cached.id;
      } else {
        try {
          final remote = await rust_api.getMangaDetails(slugUrl: widget.slugUrl);
          _mangaId = remote.id;
          _mangaCoverUrl = remote.coverUrl;
          await rust_storage.saveManga(manga: remote);
        } catch (_) {}
      }
    }
    if (_mangaId > 0) unawaited(_clearUpdateMark());
    final activeStream = _streamActiveChapter;
    if (activeStream != null && _mangaId > 0) {
      await _persistStreamProgress(activeStream, _streamActivePage);
      _notifyReadingProgressChanged(completed: true);
      return;
    }
    if (_mangaId == 0) {
      if (widget.localCbzPath != null &&
          widget.localCbzPath!.isNotEmpty &&
          _totalPages > 0) {
        await LocalFileShelf.saveProgress(
          widget.localCbzPath!,
          _currentPageIndex,
          _totalPages,
        );
      }
      return;
    }

    try {
      final existingType = await rust_storage.getMangaListType(mangaId: _mangaId);
      if (existingType == null || existingType.isEmpty) {
        await rust_storage.addToList(mangaId: _mangaId, listType: "reading");
      }
    } catch (_) {}

    await rust_storage.saveReadingProgress(
      progress: ReadingPosition(
        mangaId: _mangaId,
        chapterVolume: widget.volume,
        chapterNumber: widget.number,
        pageIndex: _currentPageIndex,
        scrollPosition: 0.0,
        lastReadAt: DateTime.now().toIso8601String(),
      )
    );
    // A chapter counts as read once the reader reached 90% of the pages, so the
    // last spread does not have to be opened for the chapter to be marked read.
    final threshold = _totalPages <= 1 ? 1 : (_totalPages * 0.9).ceil();
    final isCompleted = _totalPages > 0 && (_currentPageIndex + 1) >= threshold;
    await rust_storage.markChapterRead(
      mangaId: _mangaId,
      volume: widget.volume,
      number: widget.number,
      pageIndex: _currentPageIndex,
      totalPages: _totalPages,
      isCompleted: isCompleted,
    );
    _notifyReadingProgressChanged(completed: isCompleted);
    if (isCompleted) {
      if (mounted) {
        StreakNotificationService.scheduleDailyStreakReminder(
          isRu: Localizations.localeOf(context).languageCode == 'ru',
        );
      }
      if (ref.read(autoDeleteReadChaptersProvider) && _isDownloaded) {
        try {
          await rust_storage.deleteDownloadedChapter(
            mangaId: _mangaId,
            volume: widget.volume,
            number: widget.number,
          );
          _isDownloaded = false;
          if (mounted) {
            ref.read(downloadCompletionTickProvider.notifier).state++;
            ref.invalidate(downloadedMangaIdsProvider);
          }
        } catch (e) {
          debugPrint("Auto-delete read chapter error: $e");
        }
      }
    }
  }

  Future<void> _handleExit() async {
    if (_isExiting) return;
    _isExiting = true;
    try {
      await _flushProgress();
      _progressFlushed = true;
      _notifyReadingProgressChanged(force: true);
    } catch (e) {
      debugPrint("Error flushing reading progress: $e");
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
  }

  Future<void> _replaceChapter(String location) async {
    try {
      await _flushProgress();
      _progressFlushed = true;
      _notifyReadingProgressChanged(force: true);
    } catch (e) {
      debugPrint("Error flushing reading progress: $e");
    }
    if (!mounted) return;
    context.pushReplacement(location);
  }

  Widget _guardExit(Widget child) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_handleExit());
      },
      child: child,
    );
  }

  bool _isDualPageActive(BuildContext context) {
    if (_readMode == ReadMode.vertical) return false;
    if (_dualPageMode == DualPageMode.single) return false;
    if (_dualPageMode == DualPageMode.dual) return true;
    final size = MediaQuery.of(context).size;
    return size.width >= 850 && size.width > size.height;
  }

  /// Webtoon pages stay a readable column on wide windows instead of scaling
  /// every bitmap to the full desktop width.
  double _verticalContentWidth(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (!isDesktopPlatform) return width;
    return width > DesktopLayout.readerVerticalMaxWidth
        ? DesktopLayout.readerVerticalMaxWidth
        : width;
  }

  double _verticalTopInset(BuildContext context) {
    if (isDesktopPlatform) return 0;
    return readerVerticalTopInset(MediaQuery.paddingOf(context));
  }

  void _setDesktopPageLayout({required bool dual}) {
    final direction = _readMode == ReadMode.ltr ? ReadMode.ltr : ReadMode.rtl;
    _updatePrefs(
      _currentPrefs.copyWith(
        mode: direction.name,
        dualPage: (dual ? DualPageMode.dual : DualPageMode.single).name,
      ),
    );
  }

  void _toggleDesktopDirection() {
    final next = _readMode == ReadMode.rtl ? ReadMode.ltr : ReadMode.rtl;
    _updatePrefs(_currentPrefs.copyWith(mode: next.name));
  }

  void _enableContinuousMode() {
    _updatePrefs(_currentPrefs.copyWith(mode: ReadMode.vertical.name));
  }

  Widget _buildDesktopLayoutToggle(ReaderStrings s) {
    final isVertical = _readMode == ReadMode.vertical;
    final isDual = !isVertical && _isDualPageActive(context);
    final showLabels = MediaQuery.sizeOf(context).width >= 900;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: SegmentedButton<bool>(
        style: SegmentedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          selectedBackgroundColor: AppTokens.accent,
          selectedForegroundColor: Colors.white,
          foregroundColor: Colors.white70,
          side: const BorderSide(color: Colors.white12),
          textStyle: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        showSelectedIcon: false,
        emptySelectionAllowed: true,
        segments: [
          ButtonSegment<bool>(
            value: false,
            icon: const Icon(Icons.crop_portrait_rounded, size: 16),
            label: showLabels ? Text(s.layoutSingle) : null,
            tooltip: s.layoutSingle,
          ),
          ButtonSegment<bool>(
            value: true,
            icon: const Icon(Icons.auto_stories_rounded, size: 16),
            label: showLabels ? Text(s.layoutDual) : null,
            tooltip: s.layoutDual,
          ),
        ],
        selected: {if (!isVertical) isDual},
        onSelectionChanged: (selection) {
          if (selection.isEmpty) return;
          _setDesktopPageLayout(dual: selection.first);
        },
      ),
    );
  }

  Widget _buildDesktopDirectionButton(ReaderStrings s) {
    final isVertical = _readMode == ReadMode.vertical;
    final isRtl = _readMode == ReadMode.rtl;
    final color = isVertical ? Colors.white38 : Colors.white;
    return Tooltip(
      message:
          '${s.readingDirection}: ${isRtl ? s.modeRtl : s.modeLtr}',
      child: TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: color,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        onPressed: isVertical ? null : _toggleDesktopDirection,
        icon: Icon(Icons.swap_horiz_rounded, size: 17, color: color),
        label: Text(
          isRtl ? s.directionShortRtl : s.directionShortLtr,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ),
    );
  }

  Widget _compactReaderIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    Color color = Colors.white70,
  }) {
    return IconButton(
      icon: Icon(icon, size: 18, color: color),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      onPressed: onPressed,
    );
  }

  Widget _buildDesktopReaderBar(
    ReaderStrings s, {
    required bool hasPrev,
    required bool hasNext,
  }) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: DesktopLayout.readerChromeMaxWidth,
            ),
            child: Container(
              height: 50,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.12),
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black45,
                    blurRadius: 18,
                    offset: Offset(0, 6),
                  ),
                ],
              ),
              child: ValueListenableBuilder<int>(
                valueListenable: _pageIndexNotifier,
                builder: (context, pageIndex, _) {
                  return Row(
                    children: [
                      if (hasPrev)
                        _compactReaderIcon(
                          icon: Icons.skip_previous_rounded,
                          tooltip: s.previousChapter,
                          onPressed: _navigateToPrevChapter,
                        ),
                      _compactReaderIcon(
                        icon: Icons.chevron_left_rounded,
                        tooltip: s.previousPage,
                        onPressed: _prevPageAction,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: _totalPages > 1
                            ? SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 2,
                            activeTrackColor: AppTokens.accent,
                            inactiveTrackColor: Colors.white24,
                            thumbColor: Colors.white,
                            overlayColor:
                                AppTokens.accent.withValues(alpha: 0.12),
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 12,
                            ),
                          ),
                          child: Slider(
                            value: pageIndex.toDouble().clamp(
                              0.0,
                              (_totalPages - 1).toDouble(),
                            ),
                            min: 0,
                            max: (_totalPages - 1).toDouble(),
                            onChangeStart: (_) => _isScrubbing = true,
                            onChanged: (val) {
                              _pageIndexNotifier.value = val.round();
                            },
                            onChangeEnd: (val) {
                              _isScrubbing = false;
                              final target = val.round();
                              if (target != _currentPageIndex) {
                                _jumpToPageIndex(target);
                              }
                            },
                          ),
                        )
                            : const SizedBox.shrink(),
                      ),
                      const SizedBox(width: 4),
                      TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          visualDensity: VisualDensity.compact,
                          minimumSize: Size.zero,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: _showPageJumperDialog,
                        child: Text(
                          s.pageIndicator(
                            '${pageIndex + 1}',
                            '$_totalPages',
                          ),
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      _compactReaderIcon(
                        icon: Icons.chevron_right_rounded,
                        tooltip: s.nextPage,
                        onPressed: _nextPageAction,
                      ),
                      if (hasNext)
                        _compactReaderIcon(
                          icon: Icons.skip_next_rounded,
                          tooltip: s.nextChapter,
                          onPressed: _navigateToNextChapter,
                        ),
                      Container(
                        width: 1,
                        height: 22,
                        margin: const EdgeInsets.symmetric(horizontal: 6),
                        color: Colors.white24,
                      ),
                      _compactReaderIcon(
                        icon: Icons.format_list_bulleted_rounded,
                        tooltip: s.selectChapter,
                        onPressed: _showChapterListDialog,
                      ),
                      Tooltip(
                        message: _isDownloaded
                            ? s.downloadedChapter
                            : s.onlineChapter,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Icon(
                            _isDownloaded
                                ? Icons.offline_pin_rounded
                                : Icons.cloud_rounded,
                            size: 18,
                            color: _isDownloaded
                                ? Colors.green
                                : AppTokens.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Mouse wheel flips one page per gesture burst. Horizontal trackpad deltas are
  /// left to the PageView's own horizontal scrollable so the gesture is not
  /// applied twice.
  void _handleDesktopPagePointerSignal(PointerSignalEvent event) {
    if (!isDesktopPlatform || event is! PointerScrollEvent) return;
    if (_zoomedPageIndex != null) return;
    if (event.scrollDelta.dx.abs() >= event.scrollDelta.dy.abs()) return;
    final delta = event.scrollDelta.dy;
    if (delta.abs() < 1) return;
    final now = DateTime.now();
    if (now.difference(_lastPageWheel) < const Duration(milliseconds: 180)) {
      return;
    }
    _lastPageWheel = now;
    if (delta > 0) {
      _nextPageAction();
    } else {
      _prevPageAction();
    }
  }

  void _handlePageZoomChanged(int index, bool zoomed) {
    if (zoomed) {
      if (_zoomedPageIndex == index) return;
      setState(() => _zoomedPageIndex = index);
    } else if (_zoomedPageIndex == index) {
      setState(() => _zoomedPageIndex = null);
    }
  }

  /// Zoom is applied to the whole reader surface with a matrix transform, while
  /// one-finger drags stay with the scroll view, so reading continues at any scale.
  void _resetVerticalZoom() {
    if (_verticalZoomTransform.value.getMaxScaleOnAxis() <= 1.001) return;
    _verticalZoomTransform.value = Matrix4.identity();
    if (_pinchPointers.isNotEmpty) {
      _pinchPointers.clear();
      if (mounted) setState(() => _pinching = false);
    }
  }

  void _onPinchPointerDown(PointerDownEvent event) {
    _pinchPointers[event.pointer] = event.localPosition;
    if (_pinchPointers.length != 2) return;
    final points = _pinchPointers.values.toList();
    final distance = (points[0] - points[1]).distance;
    if (distance < 1) return;
    _pinchStartDistance = distance;
    _pinchStartFocal = (points[0] + points[1]) / 2;
    _pinchStartScale = _verticalZoomTransform.value.getMaxScaleOnAxis();
    final translation = _verticalZoomTransform.value.getTranslation();
    _pinchStartTranslation = Offset(translation.x, translation.y);
    setState(() => _pinching = true);
  }

  Size _verticalViewportSize() {
    final box = _verticalViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) return box.size;
    return MediaQuery.sizeOf(context);
  }

  /// One finger keeps scrolling the list vertically; when the reader is magnified,
  /// horizontal movement of that same finger pans the zoomed surface sideways.
  void _panZoomedHorizontal(double dx) {
    if (dx == 0) return;
    final matrix = _verticalZoomTransform.value;
    final scale = matrix.getMaxScaleOnAxis();
    if (scale <= 1.01) return;
    final translation = matrix.getTranslation();
    final size = _verticalViewportSize();
    final minX = size.width - size.width * scale;
    final tx = (translation.x + dx).clamp(minX, 0.0);
    if ((tx - translation.x).abs() < 0.01) return;
    _verticalZoomTransform.value = Matrix4.identity()
      ..translateByDouble(tx, translation.y, 0.0, 1.0)
      ..scaleByDouble(scale, scale, 1.0, 1.0);
  }

  void _onPinchPointerMove(PointerMoveEvent event) {
    if (!_pinchPointers.containsKey(event.pointer)) return;
    _pinchPointers[event.pointer] = event.localPosition;
    if (!_pinching) {
      if (_pinchPointers.length == 1) _panZoomedHorizontal(event.delta.dx);
      return;
    }
    if (_pinchPointers.length != 2 || _pinchStartDistance < 1) return;

    final points = _pinchPointers.values.toList();
    final distance = (points[0] - points[1]).distance;
    if (distance < 1) return;
    final focal = (points[0] + points[1]) / 2;
    final scale = (_pinchStartScale * distance / _pinchStartDistance).clamp(1.0, 4.0);
    final ratio = scale / _pinchStartScale;

    var tx = focal.dx - ratio * (_pinchStartFocal.dx - _pinchStartTranslation.dx);
    var ty = focal.dy - ratio * (_pinchStartFocal.dy - _pinchStartTranslation.dy);
    final size = _verticalViewportSize();
    tx = tx.clamp(size.width - size.width * scale, 0.0);
    ty = ty.clamp(size.height - size.height * scale, 0.0);

    _verticalZoomTransform.value = Matrix4.identity()
      ..translateByDouble(tx, ty, 0.0, 1.0)
      ..scaleByDouble(scale, scale, 1.0, 1.0);
  }

  void _onPinchPointerUp(PointerEvent event) {
    _pinchPointers.remove(event.pointer);
    if (_pinchPointers.length >= 2 || !_pinching) return;
    if (_verticalZoomTransform.value.getMaxScaleOnAxis() <= 1.02) {
      _verticalZoomTransform.value = Matrix4.identity();
    }
    setState(() => _pinching = false);
  }

  /// The zoom toolbar only changes the fitted page width; a page that was pinched
  /// or double tapped keeps its own transform, so both have to reset together.
  void _resetPageZoom() {
    if (_zoomedPageIndex == null) return;
    setState(() {
      _pageZoomResetToken++;
      _zoomedPageIndex = null;
    });
  }

  void _handleTap(TapUpDetails details) {
    final size = MediaQuery.of(context).size;
    final dx = details.globalPosition.dx;
    final dy = details.globalPosition.dy;
    final isRtl = _readMode == ReadMode.rtl;
    final isVertical = _readMode == ReadMode.vertical;

    if (_tapZoneLayout == TapZoneLayout.horizontal) {
      if (dy < size.height * 0.25) {
        _prevPageAction();
      } else if (dy > size.height * 0.75) {
        _nextPageAction();
      } else {
        _showControlsNotifier.value = !_showControlsNotifier.value;
      }
      return;
    }

    // In the continuous webtoon layout there is nothing to page through, so every tap
    // toggles the overlays instead of leaving dead zones on the screen edges.
    if (isVertical) {
      _showControlsNotifier.value = !_showControlsNotifier.value;
      return;
    }

    final edgeFraction = _tapZoneLayout == TapZoneLayout.edgesOnly ? 0.15 : 0.25;
    // "Inverted" swaps which edge advances; RTL already advances towards the left.
    final leftIsNext =
        _tapZoneLayout == TapZoneLayout.inverted ? !isRtl : isRtl;

    if (dx < size.width * edgeFraction) {
      if (leftIsNext) {
        _nextPageAction();
      } else {
        _prevPageAction();
      }
    } else if (dx > size.width * (1.0 - edgeFraction)) {
      if (leftIsNext) {
        _prevPageAction();
      } else {
        _nextPageAction();
      }
    } else {
      _showControlsNotifier.value = !_showControlsNotifier.value;
    }
  }

  void _prevPageAction() {
    if (_readMode == ReadMode.vertical) {
      if (_currentPageIndex > 0) _jumpToPageIndex(_currentPageIndex - 1);
      return;
    }
    final controller = _pageController;
    if (controller != null && controller.hasClients && (controller.page ?? 0) > 0) {
      controller.previousPage(duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    }
  }

  void _nextPageAction() {
    if (_readMode == ReadMode.vertical) {
      if (_currentPageIndex < _totalPages - 1) {
        _jumpToPageIndex(_currentPageIndex + 1);
      } else {
        _showEndOfChapter();
      }
      return;
    }

    final controller = _pageController;
    if (controller == null || !controller.hasClients) {
      _showEndOfChapter();
      return;
    }
    final isDual = _appliedDualLayout ?? false;
    final lastSlide = _slideCount(isDual) - 1;
    final currentSlide = (controller.page ?? _slideForPageIndex(_currentPageIndex, isDual)).round();
    if (currentSlide >= lastSlide) {
      _showEndOfChapter();
      return;
    }
    controller.nextPage(duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
  }

  void _showEndOfChapter() {
    _stopAutoScroll();
    final s = ReaderStrings.of(context);
    if (_nextChapter != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.nextChapterPrompt(_nextChapter!.volume, _nextChapter!.number)),
          action: SnackBarAction(
            label: s.read,
            onPressed: () {
              final branchQ = _nextChapter!.branchId != null ? "?branchId=${_nextChapter!.branchId}" : "";
              unawaited(_replaceChapter('/read/${widget.slugUrl}/${_nextChapter!.volume}/${_nextChapter!.number}$branchQ'));
            },
          ),
          duration: const Duration(seconds: 4),
        )
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.endOfChapter)),
      );
    }
  }

  void _changeZoom(double newZoom) {
    newZoom = newZoom.clamp(0.5, 4.0);
    if (newZoom == _zoomLevel) return;

    if (_readMode != ReadMode.vertical ||
        !_scrollController.hasClients ||
        _pageStarts.isEmpty) {
      setState(() => _zoomLevel = newZoom);
      return;
    }

    final visiblePage = _currentPageIndex.clamp(0, _totalPages - 1);
    final focusY = MediaQuery.sizeOf(context).height * 0.35;
    final pagePoint =
        (_scrollController.offset + focusY - _pageStarts[visiblePage])
            .clamp(0.0, _pageExtents[visiblePage]);
    final fraction = _pageExtents[visiblePage] > 0
        ? pagePoint / _pageExtents[visiblePage]
        : 0.0;

    setState(() => _zoomLevel = newZoom);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _ensureVerticalMetrics(
        _verticalContentWidth(context),
        _verticalTopInset(context),
      );
      final target = _pageStarts[visiblePage] +
          fraction * _pageExtents[visiblePage] -
          focusY;
      final maxExtent = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(target.clamp(0.0, maxExtent));
    });
  }

  void _zoomIn() => _changeZoom(_zoomLevel + 0.25);

  void _zoomOut() => _changeZoom(_zoomLevel - 0.25);

  void _resetZoom() {
    _changeZoom(1.0);
    _resetPageZoom();
    _resetVerticalZoom();
  }

  /// Per-title display enhancement. It raises the decoded resolution so soft or
  /// over-compressed pages keep detail when the reader is magnified.
  void _toggleUpscale() {
    final next = !_upscaleEnabled;
    _updatePrefs(_currentPrefs.copyWith(upscale: next));
    final s = ReaderStrings.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(next ? s.upscaleOn : s.upscaleOff),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _toggleFullscreen() async {
    setState(() => _isFullscreen = !_isFullscreen);
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      await windowManager.setFullScreen(_isFullscreen);
    } else {
      if (_isFullscreen) {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
    }
  }

  void _toggleAutoScroll() {
    if (_isAutoScrolling) {
      _stopAutoScroll();
      return;
    }

    if (_readMode != ReadMode.vertical) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ReaderStrings.of(context).autoScrollWebtoonOnly)),
      );
      return;
    }

    setState(() {
      _isAutoScrolling = true;
      _autoScrollMilestone =
          _scrollController.hasClients ? _scrollController.offset : 0;
      // 60 fps ticks keep the motion smooth; speed is expressed in px per second.
      _autoScrollTimer = Timer.periodic(const Duration(milliseconds: 16), (timer) {
        if (!_scrollController.hasClients) return;
        final nextOffset = _scrollController.offset + (_autoScrollSpeed * 60 * 0.016);
        if (nextOffset >= _scrollController.position.maxScrollExtent) {
          _stopAutoScroll();
          _showEndOfChapter();
        } else {
          _scrollController.jumpTo(nextOffset);
          final viewport = _scrollController.position.viewportDimension;
          if (viewport > 0 && nextOffset - _autoScrollMilestone >= viewport * 0.9) {
            _autoScrollMilestone = nextOffset;
            AchievementEvents.instance.increment('autoscroll_pages');
          }
        }
      });
    });
  }

  void _stopAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    if (_isAutoScrolling) {
      setState(() => _isAutoScrolling = false);
    }
  }

  Future<void> _reloadImage(String pageUrl) async {
    try {
      await DefaultCacheManager().removeFile(pageUrl);
      PaintingBinding.instance.imageCache.evict(
        CachedNetworkImageProvider(pageUrl, headers: const {'Referer': 'https://mangalib.org/'}),
      );
    } catch (_) {}
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _reloadCurrentChapter() async {
    _pageCache.clear();
    _pageSliceCache.clear();
    for (final p in _onlinePages) {
      final url = _resolveImageUrl(p.url);
      try {
        await DefaultCacheManager().removeFile(url);
        PaintingBinding.instance.imageCache.evict(
          CachedNetworkImageProvider(url, headers: const {'Referer': 'https://mangalib.org/'}),
        );
      } catch (_) {}
    }
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ReaderStrings.of(context).cacheCleared)),
      );
    }
  }

  void _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return;
    
    final isRtl = _readMode == ReadMode.rtl;
    final key = event.logicalKey;

    // Vertical mode: smooth scroll with arrow keys, space, pagedown/pageup
    if (_readMode == ReadMode.vertical && _scrollController.hasClients) {
      final viewportHeight = MediaQuery.of(context).size.height;
      if (key == LogicalKeyboardKey.arrowDown) {
        final target = (_scrollController.offset + viewportHeight * 0.25)
            .clamp(0.0, _scrollController.position.maxScrollExtent);
        _scrollController.animateTo(target, duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
        return;
      } else if (key == LogicalKeyboardKey.arrowUp) {
        final target = (_scrollController.offset - viewportHeight * 0.25)
            .clamp(0.0, _scrollController.position.maxScrollExtent);
        _scrollController.animateTo(target, duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
        return;
      } else if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.pageDown) {
        final target = (_scrollController.offset + viewportHeight * 0.85)
            .clamp(0.0, _scrollController.position.maxScrollExtent);
        _scrollController.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
        return;
      } else if (key == LogicalKeyboardKey.pageUp) {
        final target = (_scrollController.offset - viewportHeight * 0.85)
            .clamp(0.0, _scrollController.position.maxScrollExtent);
        _scrollController.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
        return;
      }
    }

    // Horizontal mode navigation
    if (key == LogicalKeyboardKey.arrowRight) {
      if (isRtl) {
        _prevPageAction();
      } else {
        _nextPageAction();
      }
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (isRtl) {
        _nextPageAction();
      } else {
        _prevPageAction();
      }
    } else if (key == LogicalKeyboardKey.pageDown || key == LogicalKeyboardKey.space) {
      _nextPageAction();
    } else if (key == LogicalKeyboardKey.pageUp) {
      _prevPageAction();
    } else if (key == LogicalKeyboardKey.equal || key == LogicalKeyboardKey.numpadAdd) {
      _zoomIn();
    } else if (key == LogicalKeyboardKey.minus || key == LogicalKeyboardKey.numpadSubtract) {
      _zoomOut();
    } else if (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) {
      _resetZoom();
    } else if (key == LogicalKeyboardKey.f11 || key == LogicalKeyboardKey.keyF) {
      _toggleFullscreen();
    } else if (key == LogicalKeyboardKey.keyA) {
      if (_readMode == ReadMode.vertical) _toggleAutoScroll();
    } else if (key == LogicalKeyboardKey.home) {
      _jumpToPageIndex(0);
    } else if (key == LogicalKeyboardKey.end && _totalPages > 0) {
      _jumpToPageIndex(_totalPages - 1);
    }
  }

  Widget _applyColorFilter(Widget child) {
    Widget result = child;

    // Upscale mode raises the decode resolution instead of pushing contrast:
  // a hard matrix clips light grays and erases pencil shading in B/W pages.
  if (_sharpenMode == ReadSharpenMode.subtle) {
      result = ColorFiltered(
        colorFilter: const ColorFilter.matrix([
          1.15, 0, 0, 0, -15,
          0, 1.15, 0, 0, -15,
          0, 0, 1.15, 0, -15,
          0, 0, 0, 1, 0,
        ]),
        child: result,
      );
    } else if (_sharpenMode == ReadSharpenMode.high) {
      result = ColorFiltered(
        colorFilter: const ColorFilter.matrix([
          1.35, 0, 0, 0, -35,
          0, 1.35, 0, 0, -35,
          0, 0, 1.35, 0, -35,
          0, 0, 0, 1, 0,
        ]),
        child: result,
      );
    }

    // Color palette mode
    if (_filterMode == ReadColorFilter.invert) {
      result = ColorFiltered(
        colorFilter: const ColorFilter.matrix([
          -1, 0, 0, 0, 255,
          0, -1, 0, 0, 255,
          0, 0, -1, 0, 255,
          0, 0, 0, 1, 0,
        ]),
        child: result,
      );
    } else if (_filterMode == ReadColorFilter.sepia) {
      result = ColorFiltered(
        colorFilter: const ColorFilter.matrix([
          0.393, 0.769, 0.189, 0, 0,
          0.349, 0.686, 0.168, 0, 0,
          0.272, 0.534, 0.131, 0, 0,
          0, 0, 0, 1, 0,
        ]),
        child: result,
      );
    }

    if (_brightness < 1.0) {
      result = Stack(
        fit: StackFit.passthrough,
        children: [
          result,
          Positioned.fill(
            child: Container(
              color: Colors.black.withValues(alpha: 1.0 - _brightness),
            ),
          ),
        ],
      );
    }

    return result;
  }

  void _showPageJumperDialog() {
    final s = ReaderStrings.of(context);
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF222222),
          title: Text(s.jumpToPage, style: const TextStyle(color: Colors.white)),
          content: SizedBox(
            width: isDesktopPlatform ? 720 : double.maxFinite,
            height: isDesktopPlatform ? 520 : 350,
            child: GridView.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: isDesktopPlatform ? 8 : 5,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 1.0,
              ),
              itemCount: _totalPages,
              itemBuilder: (ctx2, i) {
                final isCurrent = i == _currentPageIndex;
                return InkWell(
                  onTap: () {
                    Navigator.pop(ctx);
                    _jumpToPageIndex(i);
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    decoration: BoxDecoration(
                      color: isCurrent ? AppTokens.accent : const Color(0xFF333333),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '${i + 1}',
                      style: TextStyle(
                        color: isCurrent ? Colors.white : AppTokens.textPrimary,
                        fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(s.close, style: const TextStyle(color: AppTokens.textPrimary)),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // Preferences come from the database on the app's first frame, which can land
    // after a deep link already mounted the reader. While the chapter is still
    // loading nothing has been laid out yet, so the stored profile can safely win.
    ref.listen<ReaderPrefs>(readerPrefsProvider, (_, __) => _resyncPreferencesWhileLoading());
    ref.listen<Map<String, ReaderPrefs>>(
      titleReaderPrefsProvider,
      (_, __) => _resyncPreferencesWhileLoading(),
    );

    final isRu = Localizations.localeOf(context).languageCode == 'ru';
    final s = ReaderStrings(isRu);
    final modelService = ref.watch(modelManagerProvider);
    final depthModelDir =
        modelService.isInstalled('depth') ? modelService.modelsDir : null;
    final parallaxActive =
        _parallaxEnabled && ref.watch(experimentalParallaxProvider);

    if (_isLoading) {
      return _guardExit(
        Scaffold(
        backgroundColor: _resolvedBgColor,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
            onPressed: () => context.pop(),
          ),
          title: Text(
            _chapterTitle.isNotEmpty ? _chapterTitle : s.loadingChapter,
            style: const TextStyle(fontSize: 15, color: Colors.white),
          ),
        ),
        body: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            decoration: BoxDecoration(
              color: AppTokens.surfaceRaised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTokens.borderStrong),
              boxShadow: const [
                BoxShadow(color: Colors.black45, blurRadius: 10, offset: Offset(0, 4)),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 18, 
                  height: 18, 
                  child: CircularProgressIndicator(strokeWidth: 2.2, color: AppTokens.accent),
                ),
                const SizedBox(width: 12),
                Text(
                  s.loadingPages,
                  style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500),
                ),
              ],
            ),
          ),
        ),
        ),
      );
    }

    if (_errorMessage != null) {
      final rawError = _errorMessage!;
      final errorStrings = ErrorStrings(
        Localizations.localeOf(context).languageCode == 'ru',
      );
      final isLocked =
          rawError.contains('заблокирована') || rawError.contains('доступ');
      return _guardExit(
        Scaffold(
        backgroundColor: AppTokens.surfaceBase,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => context.pop(),
          ),
          title: Text(_chapterTitle),
        ),
        body: ErrorPlaceholder(
          icon: isLocked ? Icons.lock_outline_rounded : Icons.menu_book_rounded,
          title: isLocked
              ? errorStrings.chapterUnavailableTitle
              : errorStrings.chapterFailedTitle,
          message: isLocked
              ? rawError.replaceAll('Exception: ', '')
              : errorStrings.loadFailedBody,
          log: rawError,
          retryLabel: errorStrings.retry,
          copyLabel: errorStrings.copyLog,
          copiedLabel: errorStrings.logCopied,
          onRetry: isLocked ? null : _loadChapter,
          extraActions: [
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTokens.textPrimary,
                minimumSize: const Size(0, 42),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                side: const BorderSide(color: AppTokens.borderStrong),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () => context.pop(),
              icon: const Icon(Icons.arrow_back_rounded, size: 17),
              label: Text(errorStrings.backToManga),
            ),
            if (widget.slugUrl.isNotEmpty)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTokens.textPrimary,
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  side: const BorderSide(color: AppTokens.borderStrong),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () async {
                  final uri = Uri.parse(
                    'https://mangalib.org/ru/manga/${widget.slugUrl}/read/v${widget.volume}/c${widget.number}',
                  );
                  if (await canLaunchUrl(uri)) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                },
                icon: const Icon(Icons.open_in_browser_rounded, size: 17),
                label: Text(errorStrings.openOnMangaLib),
              ),
          ],
        ),
        ),
      );
    }

    return _guardExit(
      KeyboardListener(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: _resolvedBgColor,
        body: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapUp: _handleTap,
          child: Stack(
            children: [
              _buildReaderContent(
                isRu,
                parallaxActive: parallaxActive,
                depthModelDir: depthModelDir,
              ),

              if (_showHud && _totalPages > 0 && !isDesktopPlatform)
            Positioned(
              bottom: 12,
              right: 14,
              child: ValueListenableBuilder<bool>(
                valueListenable: _showControlsNotifier,
                builder: (context, showControls, _) {
                  return IgnorePointer(
                    ignoring: showControls,
                    child: AnimatedOpacity(
                      opacity: showControls ? 0 : 1,
                      duration: AppTokens.fast,
                      curve: Curves.easeOut,
                      child: _ReaderHud(
                        pageIndexNotifier: _pageIndexNotifier,
                        totalPages: _totalPages,
                      ),
                    ),
                  );
                },
              ),
            ),

          ValueListenableBuilder<bool>(
            valueListenable: _showControlsNotifier,
            builder: (context, showControls, _) {
              final hasPrev = _prevChapter != null || _prevLocalCbzPath != null;
              final hasNext = _nextChapter != null || _nextLocalCbzPath != null;

              return IgnorePointer(
                ignoring: !showControls,
                child: Stack(
                children: [
                  Positioned(
                    top: 0, left: 0, right: 0,
                    child: _ChromeReveal(
                      visible: showControls,
                      slide: const Offset(0, -1),
                      child: AppBar(
                      backgroundColor: Colors.black.withValues(alpha: 0.85),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      toolbarHeight: isDesktopPlatform ? 52 : null,
                      leading: const BackButton(),
                      title: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragStart: _onTitleDragStart,
                        onHorizontalDragUpdate: _onTitleDragUpdate,
                        onHorizontalDragEnd: _onTitleDragEnd,
                        child: InkWell(
                          onTap: _allChapters.isNotEmpty ? _showChapterListDialog : null,
                          borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(child: Text(_chapterTitle, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis)),
                                if (_allChapters.isNotEmpty) ...[
                                  const SizedBox(width: 4),
                                  const Icon(Icons.arrow_drop_down_rounded, size: 20, color: AppTokens.accent),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                      actions: [
                        if (isDesktopPlatform) ...[
                          IconButton(
                            tooltip: s.modeWebtoon,
                            visualDensity: VisualDensity.compact,
                            isSelected: _readMode == ReadMode.vertical,
                            icon: const Icon(
                              Icons.view_day_outlined,
                              color: Colors.white70,
                            ),
                            selectedIcon: const Icon(
                              Icons.view_day_rounded,
                              color: AppTokens.accent,
                            ),
                            onPressed: _enableContinuousMode,
                          ),
                          _buildDesktopLayoutToggle(s),
                          _buildDesktopDirectionButton(s),
                          const SizedBox(width: 4),
                        ],
                        IconButton(
                          icon: const Icon(Icons.tune_rounded),
                          tooltip: s.settings,
                          onPressed: _showSettingsSheet,
                        ),
                        PopupMenuButton<_ReaderMenuAction>(
                          tooltip: s.moreActions,
                          icon: const Icon(Icons.more_vert_rounded),
                          color: AppTokens.surfaceRaised,
                          position: PopupMenuPosition.under,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                            side: const BorderSide(color: AppTokens.borderStrong),
                          ),
                          onSelected: _handleMenuAction,
                          itemBuilder: (context) => [
                            if (hasPrev)
                              _buildMenuItem(
                                _ReaderMenuAction.previousChapter,
                                Icons.skip_previous_rounded,
                                s.previousChapter,
                              ),
                            if (hasNext)
                              _buildMenuItem(
                                _ReaderMenuAction.nextChapter,
                                Icons.skip_next_rounded,
                                s.nextChapter,
                              ),
                            if (hasPrev || hasNext) const PopupMenuDivider(height: 8),
                            if (_allChapters.isNotEmpty)
                              _buildMenuItem(
                                _ReaderMenuAction.chapterList,
                                Icons.format_list_bulleted_rounded,
                                s.chapterList,
                              ),
                            _buildMenuItem(
                              _ReaderMenuAction.pageGrid,
                              Icons.grid_view_rounded,
                              s.pageGrid,
                            ),
                            if (widget.slugUrl.isNotEmpty)
                              _buildMenuItem(
                                _ReaderMenuAction.bookmarks,
                                Icons.bookmarks_rounded,
                                s.bookmarks,
                              ),
                            if (_readMode == ReadMode.vertical)
                              _buildMenuItem(
                                _ReaderMenuAction.autoScroll,
                                _isAutoScrolling
                                    ? Icons.pause_circle_filled_rounded
                                    : Icons.play_circle_fill_rounded,
                                _isAutoScrolling ? s.menuStopAutoScroll : s.menuAutoScroll,
                                color: _isAutoScrolling ? Colors.orangeAccent : null,
                              ),
                            const PopupMenuDivider(height: 8),
                            _buildMenuItem(
                              _ReaderMenuAction.comments,
                              Icons.chat_bubble_outline_rounded,
                              s.chapterComments,
                            ),
                            _buildMenuItem(
                              _ReaderMenuAction.reload,
                              Icons.refresh_rounded,
                              s.reloadChapter,
                            ),
                            _buildMenuItem(
                              _ReaderMenuAction.fullscreen,
                              _isFullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                              _isFullscreen ? s.exitFullscreen : s.fullscreen,
                            ),
                          ],
                        ),
                      ],
                    ),
                    ),
                  ),

                  // Floating Zoom Toolbar
                  Positioned(
                    right: 16,
                    bottom: (isDesktopPlatform ? 108 : 168) +
                        MediaQuery.paddingOf(context).bottom,
                    child: _ChromeReveal(
                      visible: showControls,
                      slide: const Offset(0.4, 0),
                      child: Container(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.8),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: Colors.white12),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: Icon(
                              Icons.auto_fix_high_rounded,
                              color: _upscaleEnabled ? AppTokens.accent : Colors.white,
                            ),
                            tooltip: s.upscale,
                            onPressed: _toggleUpscale,
                          ),
                          IconButton(
                            icon: const Icon(Icons.zoom_in_rounded, color: Colors.white),
                            tooltip: s.zoomIn,
                            onPressed: _zoomIn,
                          ),
                          TextButton(
                            onPressed: _resetZoom,
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: ValueListenableBuilder<Matrix4>(
                              valueListenable: _verticalZoomTransform,
                              builder: (context, matrix, _) {
                                final pinch = _readMode == ReadMode.vertical
                                    ? matrix.getMaxScaleOnAxis()
                                    : 1.0;
                                return Text(
                                  '${(_zoomLevel * pinch * 100).round()}%',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                );
                              },
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.zoom_out_rounded, color: Colors.white),
                            tooltip: s.zoomOut,
                            onPressed: _zoomOut,
                          ),
                        ],
                      ),
                    ),
                    ),
                  ),

                  // Bottom progress and page controls
                  if (_totalPages > 0)
                    Positioned(
                      bottom: 0, left: 0, right: 0,
                      child: _ChromeReveal(
                        visible: showControls,
                        slide: const Offset(0, 1),
                        child: isDesktopPlatform
                            ? _buildDesktopReaderBar(
                                s,
                                hasPrev: hasPrev,
                                hasNext: hasNext,
                              )
                            : Container(
                        color: Colors.black.withValues(alpha: 0.85),
                        padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 8, left: 16, right: 16, top: 12),
                        child: SafeArea(
                          top: false,
                          child: ValueListenableBuilder<int>(
                            valueListenable: _pageIndexNotifier,
                            builder: (context, pageIndex, _) {
                              return Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_totalPages > 1)
                                    Slider(
                                      value: pageIndex.toDouble().clamp(0.0, (_totalPages - 1).toDouble()),
                                      min: 0,
                                      max: (_totalPages - 1).toDouble(),
                                      activeColor: AppTokens.accent,
                                      inactiveColor: AppTokens.border,
                                      onChangeStart: (_) => _isScrubbing = true,
                                      onChanged: (val) {
                                        // Move the thumb and the counter while dragging; the
                                        // viewer jumps once the finger is released.
                                        _pageIndexNotifier.value = val.round();
                                      },
                                      onChangeEnd: (val) {
                                        _isScrubbing = false;
                                        final target = val.round();
                                        if (target != _currentPageIndex) {
                                          _jumpToPageIndex(target);
                                        }
                                      },
                                    ),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Row(
                                        children: [
                                          TextButton.icon(
                                            onPressed: _showPageJumperDialog,
                                            icon: const Icon(Icons.menu_book_rounded, size: 16, color: Colors.white70),
                                            label: Text(s.pageIndicator('${pageIndex + 1}', '$_totalPages'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                                          ),
                                          if (_allChapters.isNotEmpty)
                                            IconButton(
                                              icon: const Icon(Icons.format_list_bulleted_rounded, size: 18, color: AppTokens.accent),
                                              tooltip: s.selectChapter,
                                              onPressed: _showChapterListDialog,
                                            ),
                                        ],
                                      ),
                                      Row(
                                        children: [
                                          if (hasPrev)
                                            IconButton(
                                              icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 16, color: Colors.white70),
                                              tooltip: s.previousChapterInline,
                                              onPressed: _navigateToPrevChapter,
                                            ),
                                          if (hasNext) ...[
                                            FilledButton.tonalIcon(
                                              style: FilledButton.styleFrom(
                                                backgroundColor: AppTokens.accent.withValues(alpha: 0.3),
                                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                                minimumSize: Size.zero,
                                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                              ),
                                              onPressed: _navigateToNextChapter,
                                              icon: const Icon(Icons.arrow_forward_ios_rounded, size: 14, color: Colors.white),
                                              label: Text(
                                                _nextChapter != null ? 'Гл. ${_nextChapter!.number}' : s.nextChapterShort,
                                                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                          ],
                                          Icon(_isDownloaded ? Icons.offline_pin_rounded : Icons.cloud_rounded, color: _isDownloaded ? Colors.green : Colors.grey, size: 20),
                                        ],
                                      ),
                                    ],
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                      ),
                    ),
                ],
                ),
              );
            },
          ),

              // Floating Auto-Scroll Speed Controller
              if (_isAutoScrolling)
                Positioned(
                  top: 60,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppTokens.surfaceRaised.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: AppTokens.accent),
                        boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 8, offset: Offset(0, 3))],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.play_circle_fill_rounded, size: 16, color: AppTokens.accent),
                          const SizedBox(width: 6),
                          Text(s.autoScrollLabel, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                          const SizedBox(width: 8),
                          IconButton(
                            icon: const Icon(Icons.remove_rounded, size: 16, color: AppTokens.textPrimary),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                            onPressed: () {
                              setState(() {
                                _autoScrollSpeed = (_autoScrollSpeed - 0.5).clamp(0.5, 5.0);
                              });
                              _persistPreferences();
                            },
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppTokens.border,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '${_autoScrollSpeed}x',
                              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.add_rounded, size: 16, color: AppTokens.textPrimary),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                            onPressed: () {
                              setState(() {
                                _autoScrollSpeed = (_autoScrollSpeed + 0.5).clamp(0.5, 5.0);
                              });
                              _persistPreferences();
                            },
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            icon: const Icon(Icons.close_rounded, size: 16, color: Colors.white70),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                            onPressed: _toggleAutoScroll,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      ),
    );
  }

  Widget _buildReaderContent(
    bool isRu, {
    required bool parallaxActive,
    String? depthModelDir,
  }) {
    final s = ReaderStrings(isRu);
    if (_totalPages == 0) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.menu_book_rounded, color: Colors.grey, size: 48),
            const SizedBox(height: 16),
            Text(
              s.noPages,
              style: TextStyle(color: _bgColor == ReadBgColor.white ? Colors.black : Colors.white),
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: () => context.pop(),
              icon: const Icon(Icons.arrow_back),
              label: Text(s.goBack),
            ),
          ],
        ),
      );
    } else if (_readMode == ReadMode.vertical) {
      final previousWidth = _metricsWidth;
      final previousTopInset = _metricsTopInset;
      final width = _verticalContentWidth(context);
      final topInset = _verticalTopInset(context);
      _ensureVerticalMetrics(width, topInset);
      if (previousWidth > 0 &&
          (previousWidth != width || previousTopInset != topInset)) {
        // Rotation changes every extent, so keep the page that was being read at
        // the top instead of leaving the old pixel offset in place.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          final maxExtent = _scrollController.position.maxScrollExtent;
          _scrollController.jumpTo(
            _pageOffsetFor(_currentPageIndex).clamp(0.0, maxExtent),
          );
        });
      }
      final seamlessActive = _seamlessFeedActive;
      final pendingNext = _pendingStreamChapter;
      final verticalParallax =
          parallaxActive && _colorMode != 'code' && _zoomLevel <= 1.01;
      final scrollView = NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          // Any manual drag takes control away from auto-scroll.
          if (_isAutoScrolling &&
              notification is ScrollStartNotification &&
              notification.dragDetails != null) {
            _stopAutoScroll();
          }
          if (notification is OverscrollNotification &&
              notification.overscroll > 0) {
            _maybeLoadStreamNextNearEnd();
          }
          return false;
        },
        child: Scrollbar(
          controller: _scrollController,
          thumbVisibility: true,
          child: Listener(
            key: _verticalViewportKey,
            onPointerDown: _onPinchPointerDown,
            onPointerMove: _onPinchPointerMove,
            onPointerUp: _onPinchPointerUp,
            onPointerCancel: _onPinchPointerUp,
            child: ValueListenableBuilder<Matrix4>(
              valueListenable: _verticalZoomTransform,
              child: CustomScrollView(
                controller: _scrollController,
                scrollCacheExtent: ScrollCacheExtent.pixels(
                  MediaQuery.sizeOf(context).height * 2.0,
                ),
                physics: _pinching
                    ? const NeverScrollableScrollPhysics()
                    : const ClampingScrollPhysics(),
                slivers: [
                SliverToBoxAdapter(child: SizedBox(height: topInset)),
                SliverVariedExtentList.builder(
                  itemCount: _totalPages,
                  itemExtentBuilder: (index, dimensions) =>
                      index < _pageExtents.length ? _pageExtents[index] : null,
                  itemBuilder: (context, i) {
                    final sourceKey = _pageSourceKey(i);
                    return _VerticalReaderPageItem(
                      key: ValueKey('v_page_$i'),
                      index: i,
                      extent: _pageExtents[i],
                      aspect: i < _pageAspects.length ? _pageAspects[i] : 0.0,
                      cachedSlices: _pageSliceCache[i],
                      isDownloaded: _isDownloaded,
                      onlinePages: _onlinePages,
                      resolveImageUrl: _resolveImageUrl,
                      getCbzPageSlices: _getCbzPageSlices,
                      loadPageBytes: _loadPageBytes,
                      reloadImage: _reloadImage,
                      zoomLevel: _zoomLevel,
                      upscale: _upscaleEnabled,
                      cropBorders: _cropBorders,
                      cropPercent: _cropPercent,
                      applyColorFilter: _applyColorFilter,
                      onMeasuredAspect: _onMeasuredAspect,
                      parallaxEnabled: verticalParallax,
                      parallaxCacheKey: _parallaxKey(
                        sourceKey,
                        depthModelDir != null,
                      ),
                      modelsDir: depthModelDir,
                      coloringEnabled: _colorMode == 'code',
                      coloringIntensity: _colorIntensity,
                      coloringPalette: _colorPalette,
                      coloringSourceKey: sourceKey,
                    );
                  },
                ),
                if (!seamlessActive)
                  SliverToBoxAdapter(child: _buildNextChapterSwipeCard(isRu)),
                if (seamlessActive) ...[
                  for (final chapter in _streamChapters) ...[
                    SliverToBoxAdapter(
                      child: _buildStreamDivider(chapter, s),
                    ),
                    _buildStreamChapterSliver(
                      chapter,
                      parallaxActive: verticalParallax,
                      depthModelDir: depthModelDir,
                      width: width,
                    ),
                  ],
                  if (_streamLoadingNext ||
                      _nextLookupPending ||
                      pendingNext != null)
                    SliverToBoxAdapter(
                      child: _buildStreamLoadingIsland(s),
                    ),
                  if (!_nextLookupPending &&
                      pendingNext == null &&
                      !_streamLoadingNext)
                    SliverToBoxAdapter(
                      child: _buildNextChapterSwipeCard(isRu),
                    ),
                ],
                ],
              ),
              builder: (context, matrix, child) => ClipRect(
                child: Transform(
                  transform: matrix,
                  alignment: Alignment.topLeft,
                  child: child,
                ),
              ),
            ),
          ),
        ),
      );
      if (!isDesktopPlatform) return scrollView;
      return Align(
        alignment: Alignment.topCenter,
        child: SizedBox(width: width, child: scrollView),
      );
    } else {
      final isDual = _isDualPageActive(context);
      _syncDualLayout(isDual);
      final dualSlidesCount = _slideCount(isDual);
      final totalItemsCount = dualSlidesCount + 1;
      if (_pageController == null) {
        final initialPage = _slideForPageIndex(_currentPageIndex, isDual);
        _pageController = _newPageController(initialPage);
      }
      final controller = _pageController!;

      final pageView = PageView.builder(
        controller: controller,
        itemCount: totalItemsCount,
        reverse: _readMode == ReadMode.rtl,
        onPageChanged: (slideIdx) {
          final targetPage = isDual ? (slideIdx * 2).clamp(0, _totalPages > 0 ? _totalPages - 1 : 0) : slideIdx;
          _onPageChanged(targetPage);
        },
        physics: _zoomedPageIndex != null
            ? const NeverScrollableScrollPhysics()
            : const ClampingScrollPhysics(),
        itemBuilder: (context, index) {
          if (index == dualSlidesCount) {
            return Center(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _buildNextChapterSwipeCard(isRu),
                ),
              ),
            );
          }

          if (!isDual) {
            final sourceKey = _pageSourceKey(index);
            return _HorizontalReaderPageItem(
              key: ValueKey('h_page_$index'),
              index: index,
              isDownloaded: _isDownloaded,
              onlinePages: _onlinePages,
              resolveImageUrl: _resolveImageUrl,
              getCbzPage: _getCbzPage,
              loadPageBytes: _loadPageBytes,
              reloadImage: _reloadImage,
              zoomLevel: _zoomLevel,
              upscale: _upscaleEnabled,
              zoomResetToken: _pageZoomResetToken,
              cropBorders: _cropBorders,
              cropPercent: _cropPercent,
              boxFit: _resolvedBoxFit,
              applyColorFilter: _applyColorFilter,
              onZoomChanged: (zoomed) => _handlePageZoomChanged(index, zoomed),
              parallaxEnabled:
                  parallaxActive && !isDual && _colorMode != 'code',
              pagePosition: _pagePosition,
              parallaxCacheKey: _parallaxKey(
                sourceKey,
                depthModelDir != null,
              ),
              modelsDir: depthModelDir,
              coloringEnabled: _colorMode == 'code',
              coloringIntensity: _colorIntensity,
              coloringPalette: _colorPalette,
              coloringSourceKey: sourceKey,
            );
          }

          final page1 = index * 2;
          final page2 = page1 + 1;
          final isRtl = _readMode == ReadMode.rtl;

          final item1 = _HorizontalReaderPageItem(
            key: ValueKey('h_page_$page1'),
            index: page1,
            isDownloaded: _isDownloaded,
            onlinePages: _onlinePages,
            resolveImageUrl: _resolveImageUrl,
            getCbzPage: _getCbzPage,
            loadPageBytes: _loadPageBytes,
            reloadImage: _reloadImage,
            zoomLevel: _zoomLevel,
            upscale: _upscaleEnabled,
            zoomResetToken: _pageZoomResetToken,
            cropBorders: _cropBorders,
            cropPercent: _cropPercent,
            boxFit: BoxFit.contain,
            applyColorFilter: _applyColorFilter,
            onZoomChanged: (zoomed) => _handlePageZoomChanged(page1, zoomed),
            coloringEnabled: _colorMode == 'code',
            coloringIntensity: _colorIntensity,
            coloringPalette: _colorPalette,
            coloringSourceKey: _pageSourceKey(page1),
          );

          final item2 = page2 < _totalPages
              ? _HorizontalReaderPageItem(
                  key: ValueKey('h_page_$page2'),
                  index: page2,
                  isDownloaded: _isDownloaded,
                  onlinePages: _onlinePages,
                  resolveImageUrl: _resolveImageUrl,
                  getCbzPage: _getCbzPage,
                  loadPageBytes: _loadPageBytes,
                  reloadImage: _reloadImage,
                  zoomLevel: _zoomLevel,
                  upscale: _upscaleEnabled,
                  zoomResetToken: _pageZoomResetToken,
                  cropBorders: _cropBorders,
                  cropPercent: _cropPercent,
                  boxFit: BoxFit.contain,
                  applyColorFilter: _applyColorFilter,
                  onZoomChanged: (zoomed) => _handlePageZoomChanged(page2, zoomed),
                  coloringEnabled: _colorMode == 'code',
                  coloringIntensity: _colorIntensity,
                  coloringPalette: _colorPalette,
                  coloringSourceKey: _pageSourceKey(page2),
                )
              : const SizedBox.expand();

          return Row(
            children: [
              Expanded(child: isRtl ? item2 : item1),
              Container(width: 1, color: Colors.black26),
              Expanded(child: isRtl ? item1 : item2),
            ],
          );
        },
      );
      final horizontal = SafeArea(
        top: true,
        bottom: false,
        child: pageView,
      );
      if (!isDesktopPlatform) return horizontal;
      return Listener(
        onPointerSignal: _handleDesktopPagePointerSignal,
        child: horizontal,
      );
    }
  }

  double _streamAspectFor(_StreamChapter chapter, int index) {
    if (index < chapter.aspects.length) {
      final aspect = chapter.aspects[index];
      if (aspect.isFinite && aspect > _minAspect && aspect < _maxAspect) {
        return aspect;
      }
    }
    return _fallbackAspect;
  }

  Widget _buildStreamDivider(_StreamChapter chapter, ReaderStrings s) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: AppTokens.surfaceCard,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppTokens.border),
          ),
          child: Text(
            s.chapterDivider(
              chapter.chapter.volume,
              chapter.chapter.number,
              chapter.chapter.name,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppTokens.textPrimary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStreamLoadingIsland(ReaderStrings s) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 24),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Text(
              s.loadingNextChapter,
              style: const TextStyle(
                fontSize: 12,
                color: AppTokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStreamChapterSliver(
    _StreamChapter chapter, {
    required bool parallaxActive,
    required String? depthModelDir,
    required double width,
  }) {
    double extentFor(int index) {
      final aspect = _streamAspectFor(chapter, index);
      return width * _zoomLevel / aspect + _pageGap;
    }

    final chapterKey = _chapterKey(chapter.chapter);
    return SliverVariedExtentList.builder(
      itemCount: chapter.pageCount,
      itemExtentBuilder: (index, dimensions) =>
          index < chapter.pageCount ? extentFor(index) : null,
      itemBuilder: (context, index) {
        final sourceKey = _streamSourceKey(chapter, index);
        return _VerticalReaderPageItem(
          key: ValueKey('stream_${chapterKey}_$index'),
          index: index,
          extent: extentFor(index),
          aspect: _streamAspectFor(chapter, index),
          cachedSlices: null,
          isDownloaded: chapter.isDownloaded,
          onlinePages: chapter.onlinePages,
          resolveImageUrl: _resolveImageUrl,
          getCbzPageSlices: (i) => _loadStreamCbzSlices(chapter, i),
          loadPageBytes: (i) => _loadStreamPageBytes(chapter, i),
          reloadImage: _reloadImage,
          zoomLevel: _zoomLevel,
          upscale: _upscaleEnabled,
          cropBorders: _cropBorders,
          cropPercent: _cropPercent,
          applyColorFilter: _applyColorFilter,
          onMeasuredAspect: (i, aspect) =>
              _onStreamMeasuredAspect(chapter, i, aspect),
          parallaxEnabled: parallaxActive,
          parallaxCacheKey: _parallaxKey(sourceKey, depthModelDir != null),
          modelsDir: depthModelDir,
          coloringEnabled: _colorMode == 'code',
          coloringIntensity: _colorIntensity,
          coloringPalette: _colorPalette,
          coloringSourceKey: sourceKey,
          onPageFocus: (i) => _onStreamPageFocus(chapter, i),
        );
      },
    );
  }

  void _navigateToPrevChapter() {
    if (_prevChapter != null) {
      final branchQ = _prevChapter!.branchId != null ? "?branchId=${_prevChapter!.branchId}" : "";
      unawaited(_replaceChapter('/read/${widget.slugUrl}/${_prevChapter!.volume}/${_prevChapter!.number}$branchQ'));
    } else if (_prevLocalCbzPath != null) {
      unawaited(_replaceChapter('/read-local?path=${Uri.encodeComponent(_prevLocalCbzPath!)}'));
    }
  }

  void _navigateToNextChapter() {
    if (_nextChapter != null) {
      final branchQ = _nextChapter!.branchId != null ? "?branchId=${_nextChapter!.branchId}" : "";
      unawaited(_replaceChapter('/read/${widget.slugUrl}/${_nextChapter!.volume}/${_nextChapter!.number}$branchQ'));
    } else if (_nextLocalCbzPath != null) {
      unawaited(_replaceChapter('/read-local?path=${Uri.encodeComponent(_nextLocalCbzPath!)}'));
    }
  }

  bool get _hasPrevChapter => _prevChapter != null || _prevLocalCbzPath != null;

  bool get _hasNextChapter => _nextChapter != null || _nextLocalCbzPath != null;

  void _onTitleDragStart(DragStartDetails details) => _titleDragDx = 0;

  void _onTitleDragUpdate(DragUpdateDetails details) => _titleDragDx += details.delta.dx;

  void _onTitleDragEnd(DragEndDetails details) {
    final dx = _titleDragDx;
    _titleDragDx = 0;
    if (dx.abs() < 40) return;
    if (dx < 0 && _hasNextChapter) {
      _navigateToNextChapter();
    } else if (dx > 0 && _hasPrevChapter) {
      _navigateToPrevChapter();
    }
  }

  void _handleMenuAction(_ReaderMenuAction action) {
    switch (action) {
      case _ReaderMenuAction.previousChapter:
        _navigateToPrevChapter();
        break;
      case _ReaderMenuAction.nextChapter:
        _navigateToNextChapter();
        break;
      case _ReaderMenuAction.chapterList:
        _showChapterListDialog();
        break;
      case _ReaderMenuAction.pageGrid:
        _showPageJumperDialog();
        break;
      case _ReaderMenuAction.bookmarks:
        _showBookmarksSheet();
        break;
      case _ReaderMenuAction.autoScroll:
        _toggleAutoScroll();
        break;
      case _ReaderMenuAction.comments:
        unawaited(_showChapterComments());
        break;
      case _ReaderMenuAction.reload:
        unawaited(_reloadCurrentChapter());
        break;
      case _ReaderMenuAction.fullscreen:
        _toggleFullscreen();
        break;
    }
  }

  PopupMenuItem<_ReaderMenuAction> _buildMenuItem(
    _ReaderMenuAction action,
    IconData icon,
    String label, {
    Color? color,
  }) {
    return PopupMenuItem<_ReaderMenuAction>(
      value: action,
      height: 44,
      child: Row(
        children: [
          Icon(icon, size: 18, color: color ?? AppTokens.textPrimary),
          const SizedBox(width: AppTokens.spaceMd),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: color ?? Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showChapterComments() async {
    final s = ReaderStrings.of(context);

    // The comment relation needs the real chapter id, which only the chapter list
    // carries. If it has not arrived yet, wait for it instead of falling back to
    // the media id: the API treats a media id as a *chapter* id and returns the
    // comments of an unrelated, freshly updated chapter.
    if (_allChapters.isEmpty && widget.slugUrl.isNotEmpty) {
      try {
        final chapters = await rust_api.getChapters(slugUrl: widget.slugUrl);
        if (chapters.isNotEmpty) {
          _allChapters = sortedChapters(chapters);
        }
      } catch (_) {}
    }
    if (!mounted) return;

    Chapter? currentChap;
    for (final chapter in _allChapters) {
      if (chapterMatches(
        chapter,
        volume: widget.volume,
        number: widget.number,
      )) {
        currentChap = chapter;
        break;
      }
    }

    final chapterId = currentChap?.id ?? 0;
    final useChapter = chapterId > 0 && chapterId != _mangaId;
    if (!useChapter && _mangaId <= 0) return;

    MangaCommentsModal.show(
      context,
      relationType: useChapter ? 'chapter' : 'media',
      relationId: useChapter ? chapterId : _mangaId,
      title: s.commentsTitle(widget.slugUrl, widget.volume, widget.number),
    );
  }

  Future<void> _loadBookmarks() async {
    if (_mangaId <= 0) return;
    final bookmarks = await ReaderBookmarkService.forManga(_mangaId);
    if (!mounted) return;
    setState(() => _bookmarks = bookmarks);
  }

  bool _isBookmarkedAt(int pageIndex) =>
      _mangaId > 0 &&
      ReaderBookmarkService.contains(
        _bookmarks,
        mangaId: _mangaId,
        volume: widget.volume,
        number: widget.number,
        pageIndex: pageIndex,
      );

  /// Returns the new state of the page so an open sheet can update its button
  /// without waiting for the parent rebuild.
  Future<bool> _toggleBookmarkAt(int pageIndex) async {
    if (_mangaId <= 0 || widget.slugUrl.isEmpty) return false;
    final s = ReaderStrings.of(context);
    final existed = _isBookmarkedAt(pageIndex);
    final bookmark = ReaderBookmark(
      mangaId: _mangaId,
      slugUrl: widget.slugUrl,
      volume: widget.volume,
      number: widget.number,
      pageIndex: pageIndex,
      chapterTitle: _chapterTitle,
      createdAt: DateTime.now(),
    );
    final updated = await ReaderBookmarkService.toggle(bookmark);
    if (!mounted) return !existed;
    if (!existed) AchievementEvents.instance.increment('bookmarks_added');
    setState(() {
      _bookmarks = updated.where((entry) => entry.mangaId == _mangaId).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(existed ? s.bookmarkRemoved : s.bookmarkSaved),
        duration: const Duration(seconds: 2),
      ),
    );
    return !existed;
  }

  Future<void> _removeBookmark(ReaderBookmark bookmark) async {
    final updated = await ReaderBookmarkService.remove(bookmark);
    if (!mounted) return;
    setState(() {
      _bookmarks = updated.where((entry) => entry.mangaId == _mangaId).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    });
  }

  void _openBookmark(ReaderBookmark bookmark) {
    if (bookmark.volume == widget.volume && bookmark.number == widget.number) {
      _jumpToPageIndex(bookmark.pageIndex);
      Navigator.pop(context);
      return;
    }
    unawaited(_replaceChapter(
      '/read/${bookmark.slugUrl}/${bookmark.volume}/${bookmark.number}?page=${bookmark.pageIndex}',
    ));
  }

  void _showBookmarksSheet() {
    final s = ReaderStrings.of(context);
    var list = List<ReaderBookmark>.of(_bookmarks);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTokens.surfaceBase,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTokens.radiusXl)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          return SafeArea(
            top: false,
            child: Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(top: 10, bottom: 8),
                    decoration: BoxDecoration(
                      color: AppTokens.borderStrong,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
                    child: Row(
                      children: [
                        const Icon(Icons.bookmarks_rounded, size: 18, color: AppTokens.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            s.bookmarks,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: s.close,
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(Icons.close_rounded, size: 20),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: AppTokens.border),
                  if (widget.slugUrl.isNotEmpty && _totalPages > 0)
                    Builder(
                      builder: (ctx) {
                        final currentPage = _currentPageIndex.clamp(0, _totalPages - 1);
                        final marked = _isBookmarkedAt(currentPage);
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                          child: SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor:
                                    marked ? AppTokens.accent : AppTokens.textPrimary,
                                side: BorderSide(
                                  color: marked ? AppTokens.accent : AppTokens.borderStrong,
                                ),
                                minimumSize: const Size.fromHeight(40),
                              ),
                              onPressed: () async {
                                await _toggleBookmarkAt(currentPage);
                                if (!ctx.mounted) return;
                                setSheet(() {
                                  list = List<ReaderBookmark>.of(_bookmarks);
                                });
                              },
                              icon: Icon(
                                marked
                                    ? Icons.bookmark_remove_rounded
                                    : Icons.bookmark_add_outlined,
                                size: 18,
                              ),
                              label: Text(
                                '${marked ? s.bookmarkRemove : s.bookmarkAdd} (${s.bookmarkPage('${currentPage + 1}')})',
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  if (list.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 28, 24, 32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.bookmark_border_rounded,
                            size: 32,
                            color: AppTokens.textSecondary,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            s.bookmarksEmpty,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 12.5,
                              height: 1.4,
                              color: AppTokens.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        itemCount: list.length,
                        separatorBuilder: (_, __) =>
                            const Divider(height: 1, indent: 52, color: AppTokens.border),
                        itemBuilder: (_, index) {
                          final bookmark = list[index];
                          return ListTile(
                            dense: true,
                            leading: const Icon(
                              Icons.bookmark_rounded,
                              size: 19,
                              color: AppTokens.accent,
                            ),
                            title: Text(
                              bookmark.chapterTitle.isEmpty
                                  ? s.bookmarkChapter(bookmark.volume, bookmark.number)
                                  : bookmark.chapterTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              s.bookmarkPage('${bookmark.pageIndex + 1}'),
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppTokens.textSecondary,
                              ),
                            ),
                            trailing: IconButton(
                              tooltip: s.deleteBookmark,
                              icon: const Icon(Icons.delete_outline_rounded, size: 19),
                              onPressed: () async {
                                await _removeBookmark(bookmark);
                                if (!ctx.mounted) return;
                                setSheet(() {
                                  list = List<ReaderBookmark>.of(_bookmarks);
                                });
                              },
                            ),
                            onTap: () => _openBookmark(bookmark),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _showChapterListDialog() {
    if (_allChapters.isEmpty) return;
    final s = ReaderStrings.of(context);
    String filterQuery = '';

    final currentIndex = findChapterIndex(
      _allChapters,
      volume: widget.volume,
      number: widget.number,
    );
    final initialOffset = currentIndex <= 2
        ? 0.0
        : (currentIndex - 2) * _chapterTileExtent;

    Widget content(BuildContext ctx) => _ChapterListScrollHost(
        initialOffset: initialOffset,
        builder: (scrollController) => StatefulBuilder(
          builder: (ctx, setModalState) {
            final filtered = _allChapters.where((c) {
              if (filterQuery.isEmpty) return true;
              final q = filterQuery.toLowerCase();
              return c.number.contains(q) || c.volume.contains(q) || (c.name ?? '').toLowerCase().contains(q);
            }).toList();

            return SafeArea(
              top: false,
              child: SizedBox(
                height: isDesktopPlatform
                    ? null
                    : MediaQuery.sizeOf(ctx).height * 0.7,
                child: Column(
                  children: [
                    if (!isDesktopPlatform)
                      Container(
                      width: 40,
                      height: 4,
                      margin: const EdgeInsets.symmetric(vertical: 10),
                      decoration: BoxDecoration(
                        color: AppTokens.borderStrong,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      child: Row(
                        children: [
                          const Icon(Icons.format_list_bulleted_rounded, color: AppTokens.accent, size: 20),
                          const SizedBox(width: 8),
                          Text(
                            s.chapterListTitle('${_allChapters.length}'),
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                          ),
                          const Spacer(),
                          IconButton(
                            icon: const Icon(Icons.close_rounded, size: 20),
                            onPressed: () => Navigator.pop(ctx),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: TextField(
                        decoration: InputDecoration(
                          hintText: s.searchChapter,
                          prefixIcon: const Icon(Icons.search_rounded, size: 18),
                          isDense: true,
                          filled: true,
                          fillColor: AppTokens.surfaceRaised,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        ),
                        onChanged: (val) => setModalState(() => filterQuery = val.trim()),
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        controller: scrollController,
                        padding: EdgeInsets.zero,
                        itemExtent: _chapterTileExtent,
                        itemCount: filtered.length,
                        itemBuilder: (ctx, i) {
                          final c = filtered[i];
                          final isCurrent = chapterMatches(
                            c,
                            volume: widget.volume,
                            number: widget.number,
                          );

                          return ListTile(
                            selected: isCurrent,
                            selectedTileColor: AppTokens.accent.withValues(alpha: 0.18),
                            shape: isCurrent
                                ? RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                                    side: BorderSide(color: AppTokens.accent.withValues(alpha: 0.7)),
                                  )
                                : null,
                            leading: CircleAvatar(
                              radius: 16,
                              backgroundColor: isCurrent ? AppTokens.accent : AppTokens.surfaceRaised,
                              child: Text(
                                c.number,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: isCurrent ? Colors.white : AppTokens.textPrimary,
                                ),
                              ),
                            ),
                            title: Text(
                              s.volumeChapter(c.volume, c.number),
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                                color: isCurrent ? Colors.white : AppTokens.textPrimary,
                              ),
                            ),
                            subtitle: c.name != null && c.name!.isNotEmpty
                                ? Text(c.name!, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.white54))
                                : null,
                            trailing: c.isPaid
                                ? const Icon(Icons.lock_outline_rounded, size: 16, color: Colors.amber)
                                : isCurrent
                                    ? Container(
                                        padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceSm, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: AppTokens.accent.withValues(alpha: 0.18),
                                          borderRadius: BorderRadius.circular(6),
                                          border: Border.all(color: AppTokens.accent.withValues(alpha: 0.6)),
                                        ),
                                        child: Text(
                                          s.youAreHere,
                                          style: const TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: AppTokens.accent,
                                          ),
                                        ),
                                      )
                                    : null,
                            onTap: () {
                              Navigator.pop(ctx);
                              if (!isCurrent) {
                                final branchQ = c.branchId != null ? "?branchId=${c.branchId}" : "";
                                unawaited(_replaceChapter('/read/${widget.slugUrl}/${c.volume}/${c.number}$branchQ'));
                              }
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
    );

    if (isDesktopPlatform) {
      showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          backgroundColor: AppTokens.surfaceBase,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusXl),
          ),
          child: SizedBox(
            width: 560,
            height: 680,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppTokens.radiusXl),
              child: content(ctx),
            ),
          ),
        ),
      );
      return;
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTokens.surfaceBase,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTokens.radiusXl)),
      ),
      builder: content,
    );
  }

  void _showSettingsSheet() {
    unawaited(ref.read(coloringServiceProvider).refreshCacheSize());
    if (isDesktopPlatform) {
      showDialog<void>(
        context: context,
        barrierColor: Colors.black54,
        builder: (dialogContext) => StatefulBuilder(
          builder: (sheetContext, setModalState) => Dialog(
            backgroundColor: Colors.transparent,
            insetPadding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: 640,
                maxHeight: 780,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppTokens.radiusXl),
                child: _buildReaderSettingsContent(
                  sheetContext,
                  setModalState,
                  isDialog: true,
                ),
              ),
            ),
          ),
        ),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setModalState) =>
              _buildReaderSettingsContent(
            sheetContext,
            setModalState,
            isDialog: false,
          ),
        );
      },
    );
  }

  Widget _buildReaderSettingsContent(
    BuildContext sheetContext,
    StateSetter setModalState, {
    required bool isDialog,
  }) {
    final s = ReaderStrings.of(sheetContext);
            final isVertical = _readMode == ReadMode.vertical;

            void refresh() => setModalState(() {});

            void select(ReaderPrefs next) {
              _updatePrefs(next);
              refresh();
            }

            Widget sliderRow({
              required String label,
              required String value,
              required double min,
              required double max,
              required int divisions,
              required double current,
              required ValueChanged<double> apply,
            }) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _ReaderSheetRow(
                    label: label,
                    control: _ReaderSheetValueBadge(value),
                  ),
                  SliderTheme(
                    data: SliderTheme.of(sheetContext).copyWith(
                      trackHeight: 3,
                      activeTrackColor: AppTokens.accent,
                      inactiveTrackColor: AppTokens.border,
                      thumbColor: AppTokens.textPrimary,
                      overlayColor: AppTokens.accent.withValues(alpha: 0.12),
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                    ),
                    child: Slider(
                      value: current,
                      min: min,
                      max: max,
                      divisions: divisions,
                      onChanged: (val) {
                        setState(() => apply(val));
                        refresh();
                      },
                      onChangeEnd: (_) => _persistPreferences(),
                    ),
                  ),
                ],
              );
            }

            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height *
                    (isDialog ? 0.9 : 0.92),
              ),
              decoration: BoxDecoration(
                color: AppTokens.surfaceBase,
                borderRadius: isDialog
                    ? BorderRadius.circular(AppTokens.radiusXl)
                    : const BorderRadius.vertical(
                        top: Radius.circular(AppTokens.radiusXl),
                      ),
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!isDialog)
                      Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(top: 10, bottom: 6),
                        decoration: BoxDecoration(
                          color: AppTokens.borderStrong,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
                      child: Row(
                        children: [
                          const Icon(Icons.tune_rounded, size: 18, color: AppTokens.accent),
                          const SizedBox(width: AppTokens.spaceSm),
                          Expanded(
                            child: Text(
                              s.readerSettings,
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                            ),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: AppTokens.accent,
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceSm),
                            ),
                            onPressed: () {
                              _resetReaderSettings();
                              refresh();
                            },
                            child: Text(
                              s.resetSettings,
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (isDialog)
                            IconButton(
                              tooltip: MaterialLocalizations.of(sheetContext)
                                  .closeButtonTooltip,
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: AppTokens.textSecondary,
                              ),
                              onPressed: () =>
                                  Navigator.of(sheetContext).pop(),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1, color: AppTokens.border),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_hasTitleOverride) ...[
                              Container(
                                padding: const EdgeInsets.fromLTRB(
                                  AppTokens.spaceMd,
                                  AppTokens.spaceXs,
                                  AppTokens.spaceXs,
                                  AppTokens.spaceXs,
                                ),
                                decoration: BoxDecoration(
                                  color: AppTokens.accent.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                                  border: Border.all(color: AppTokens.accent.withValues(alpha: 0.45)),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.bookmark_added_rounded, size: 15, color: AppTokens.accent),
                                    const SizedBox(width: AppTokens.spaceSm),
                                    Expanded(
                                      child: Text(
                                        s.titleOverrideNotice,
                                        style: const TextStyle(fontSize: 11.5, height: 1.3, color: AppTokens.textPrimary),
                                      ),
                                    ),
                                    TextButton(
                                      style: TextButton.styleFrom(
                                        foregroundColor: AppTokens.accent,
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceSm),
                                      ),
                                      onPressed: () {
                                        _clearTitleOverride();
                                        refresh();
                                      },
                                      child: Text(
                                        s.resetToGlobalSettings,
                                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: AppTokens.spaceMd),
                            ],
                            _ReaderSheetCard(
                              icon: Icons.chrome_reader_mode_outlined,
                              title: s.sectionMode,
                              children: [
                                Wrap(
                                  spacing: AppTokens.spaceSm,
                                  runSpacing: AppTokens.spaceSm,
                                  children: [
                                    _ReaderPresetChip(
                                      icon: Icons.view_day_rounded,
                                      label: s.presetWebtoon,
                                      selected: isVertical &&
                                          _boxFit == ReadBoxFit.fitWidth &&
                                          _tapZoneLayout == TapZoneLayout.standard &&
                                          _autoScrollSpeed == 1.5,
                                      onTap: () {
                                        _applyPreset(_ReaderPreset.webtoon);
                                        refresh();
                                      },
                                    ),
                                    _ReaderPresetChip(
                                      icon: Icons.menu_book_rounded,
                                      label: s.presetMangaRtl,
                                      selected: _readMode == ReadMode.rtl &&
                                          _boxFit == ReadBoxFit.contain &&
                                          _dualPageMode == DualPageMode.auto &&
                                          _tapZoneLayout == TapZoneLayout.standard,
                                      onTap: () {
                                        _applyPreset(_ReaderPreset.mangaRtl);
                                        refresh();
                                      },
                                    ),
                                    _ReaderPresetChip(
                                      icon: Icons.auto_stories_rounded,
                                      label: s.presetComicLtr,
                                      selected: _readMode == ReadMode.ltr &&
                                          _boxFit == ReadBoxFit.contain &&
                                          _dualPageMode == DualPageMode.single,
                                      onTap: () {
                                        _applyPreset(_ReaderPreset.comicLtr);
                                        refresh();
                                      },
                                    ),
                                  ],
                                ),
                                _ReaderSheetRow(
                                  label: s.readingMode,
                                  control: _ReaderSheetSelect<ReadMode>(
                                    value: _readMode,
                                    options: [
                                      _ReaderSheetOption(ReadMode.vertical, s.modeWebtoon),
                                      _ReaderSheetOption(ReadMode.ltr, s.modeLtr),
                                      _ReaderSheetOption(ReadMode.rtl, s.modeRtl),
                                    ],
                                    onChanged: (mode) =>
                                        select(_currentPrefs.copyWith(mode: mode.name)),
                                  ),
                                ),
                                _ReaderSheetRow(
                                  label: s.seamlessChaptersTitle,
                                  subtitle: s.seamlessChaptersSubtitle,
                                  control: Switch(
                                    value: _seamlessChapters,
                                    onChanged: (val) => select(
                                      _currentPrefs.copyWith(seamlessChapters: val),
                                    ),
                                  ),
                                ),
                                if (!isVertical) ...[
                                  _ReaderSheetRow(
                                    label: s.pageLayout,
                                    control: _ReaderSheetSelect<DualPageMode>(
                                      value: _dualPageMode,
                                      options: [
                                        _ReaderSheetOption(DualPageMode.auto, s.layoutAuto),
                                        _ReaderSheetOption(DualPageMode.single, s.layoutSingle),
                                        _ReaderSheetOption(DualPageMode.dual, s.layoutDual),
                                      ],
                                      onChanged: (layout) =>
                                          select(_currentPrefs.copyWith(dualPage: layout.name)),
                                    ),
                                  ),
                                  _ReaderSheetRow(
                                    label: s.pageScale,
                                    control: _ReaderSheetSelect<ReadBoxFit>(
                                      value: _boxFit,
                                      options: [
                                        _ReaderSheetOption(ReadBoxFit.contain, s.scaleFitScreen),
                                        _ReaderSheetOption(ReadBoxFit.fitWidth, s.scaleFitWidth),
                                        _ReaderSheetOption(ReadBoxFit.cover, s.scaleCover),
                                      ],
                                      onChanged: (fit) =>
                                          select(_currentPrefs.copyWith(boxFit: fit.name)),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            _ReaderSheetCard(
                              icon: Icons.touch_app_rounded,
                              title: s.sectionNavigation,
                              children: [
                                _ReaderSheetRow(
                                  label: s.tapZones,
                                  control: _ReaderSheetSelect<TapZoneLayout>(
                                    value: _tapZoneLayout,
                                    options: [
                                      _ReaderSheetOption(TapZoneLayout.standard, s.tapStandard),
                                      _ReaderSheetOption(TapZoneLayout.inverted, s.tapInverted),
                                      _ReaderSheetOption(TapZoneLayout.edgesOnly, s.tapEdges),
                                    ],
                                    onChanged: (zones) =>
                                        select(_currentPrefs.copyWith(tapZones: zones.name)),
                                  ),
                                ),
                              ],
                            ),
                            _ReaderSheetCard(
                              icon: Icons.image_outlined,
                              title: s.sectionImage,
                              children: [
                                _ReaderSheetRow(
                                  label: s.backgroundColor,
                                  control: _ReaderSheetSelect<ReadBgColor>(
                                    value: _bgColor,
                                    options: [
                                      _ReaderSheetOption(ReadBgColor.black, s.bgBlack),
                                      _ReaderSheetOption(ReadBgColor.darkGrey, s.bgGrey),
                                      _ReaderSheetOption(ReadBgColor.white, s.bgWhite),
                                    ],
                                    onChanged: (bg) =>
                                        select(_currentPrefs.copyWith(background: bg.name)),
                                  ),
                                ),
                                sliderRow(
                                  label: s.pageBrightness,
                                  value: '${(_brightness * 100).toInt()}%',
                                  min: 0.2,
                                  max: 1.0,
                                  divisions: 16,
                                  current: _brightness,
                                  apply: (val) => _brightness = val,
                                ),
                                _ReaderSheetRow(
                                  label: s.colorFilter,
                                  control: _ReaderSheetSelect<ReadColorFilter>(
                                    value: _filterMode,
                                    options: [
                                      _ReaderSheetOption(ReadColorFilter.none, s.filterNormal),
                                      _ReaderSheetOption(ReadColorFilter.invert, s.filterInvert),
                                      _ReaderSheetOption(ReadColorFilter.sepia, s.filterSepia),
                                    ],
                                    onChanged: (filter) =>
                                        select(_currentPrefs.copyWith(colorFilter: filter.name)),
                                  ),
                                ),
                                _ReaderSheetRow(
                                  label: s.sharpeningFilter,
                                  control: _ReaderSheetSelect<ReadSharpenMode>(
                                    value: _sharpenMode,
                                    options: [
                                      _ReaderSheetOption(ReadSharpenMode.off, s.sharpeningOff),
                                      _ReaderSheetOption(ReadSharpenMode.subtle, s.sharpeningSubtle),
                                      _ReaderSheetOption(ReadSharpenMode.high, s.sharpeningHigh),
                                    ],
                                    onChanged: (sharpen) =>
                                        select(_currentPrefs.copyWith(sharpen: sharpen.name)),
                                  ),
                                ),
                                _ReaderSheetRow(
                                  label: s.cropBorders,
                                  subtitle: s.cropBordersSubtitle,
                                  control: Switch(
                                    value: _cropBorders,
                                    onChanged: (val) =>
                                        select(_currentPrefs.copyWith(cropBorders: val)),
                                  ),
                                ),
                                if (_cropBorders)
                                  sliderRow(
                                    label: s.cropMargin,
                                    value: '${_cropPercent.toInt()}%',
                                    min: 1.0,
                                    max: 10.0,
                                    divisions: 9,
                                    current: _cropPercent,
                                    apply: (val) => _cropPercent = val,
                                  ),
                              ],
                            ),
                            ListenableBuilder(
                              listenable: ref.read(coloringServiceProvider),
                              builder: (_, __) {
                                final coloring =
                                    ref.read(coloringServiceProvider);
                                return _ReaderSheetCard(
                                  icon: Icons.palette_outlined,
                                  title: s.sectionColoring,
                                  children: [
                                    _ReaderSheetRow(
                                      label: s.coloringMode,
                                      control: _ReaderSheetSelect<String>(
                                        value: _colorMode,
                                        options: [
                                          _ReaderSheetOption('off', s.coloringOff),
                                          _ReaderSheetOption('code', s.coloringCode),
                                        ],
                                        onChanged: (value) => select(
                                          _currentPrefs.copyWith(colorMode: value),
                                        ),
                                      ),
                                    ),
                                    if (_colorMode == 'code') ...[
                                      sliderRow(
                                        label: s.coloringIntensity,
                                        value:
                                            '${(_colorIntensity * 100).round()}%',
                                        min: 0.2,
                                        max: 1.0,
                                        divisions: 8,
                                        current: _colorIntensity,
                                        apply: (val) => _colorIntensity = val,
                                      ),
                                      _ReaderSheetRow(
                                        label: s.coloringPreview,
                                        control: TextButton(
                                          onPressed: () =>
                                              _showColoringPreviewDialog(
                                            isRu: s.isRu,
                                          ),
                                          child: Text(s.coloringOpen),
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          16,
                                          0,
                                          16,
                                          8,
                                        ),
                                        child: Wrap(
                                          spacing: 8,
                                          runSpacing: 8,
                                          children: [
                                            OutlinedButton.icon(
                                              onPressed: coloring.running
                                                  ? null
                                                  : () => _startColoring(
                                                        volume: false,
                                                        isRu: s.isRu,
                                                      ),
                                              icon: const Icon(
                                                Icons.auto_awesome_rounded,
                                                size: 16,
                                              ),
                                              label: Text(s.coloringChapter),
                                            ),
                                            OutlinedButton.icon(
                                              onPressed: coloring.running
                                                  ? null
                                                  : () => _startColoring(
                                                        volume: true,
                                                        isRu: s.isRu,
                                                      ),
                                              icon: const Icon(
                                                Icons.collections_bookmark_outlined,
                                                size: 16,
                                              ),
                                              label: Text(s.coloringVolume),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (coloring.total > 0)
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            16,
                                            0,
                                            16,
                                            8,
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              Row(
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      coloring.running
                                                          ? s.coloringRunning
                                                          : coloring.cancelled
                                                              ? s.coloringCancelled
                                                              : s.coloringDone(
                                                                  coloring.completed,
                                                                ),
                                                      style: const TextStyle(
                                                        fontSize: 12,
                                                        color: AppTokens
                                                            .textSecondary,
                                                      ),
                                                    ),
                                                  ),
                                                  if (coloring.running)
                                                    TextButton(
                                                      onPressed: coloring
                                                          .cancelQueue,
                                                      child: Text(s.coloringCancel),
                                                    ),
                                                ],
                                              ),
                                              if (coloring.running)
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                    bottom: 4,
                                                  ),
                                                  child: LinearProgressIndicator(
                                                    value: coloring.total > 0
                                                        ? coloring.completed /
                                                            coloring.total
                                                        : null,
                                                    minHeight: 3,
                                                  ),
                                                ),
                                              Text(
                                                s.coloringProgress(
                                                  coloring.completed,
                                                  coloring.total,
                                                ),
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color: AppTokens
                                                      .textSecondary,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          16,
                                          0,
                                          8,
                                          4,
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                s.coloringCacheSize(
                                                  s.formatSize(
                                                    coloring.cacheSizeBytes,
                                                  ),
                                                ),
                                                style: const TextStyle(
                                                  fontSize: 11.5,
                                                  color:
                                                      AppTokens.textSecondary,
                                                ),
                                              ),
                                            ),
                                            TextButton(
                                              onPressed: () async {
                                                await ref
                                                    .read(
                                                      coloringServiceProvider,
                                                    )
                                                    .clearCache();
                                                if (mounted) {
                                                  ScaffoldMessenger.of(
                                                    context,
                                                  ).showSnackBar(
                                                    SnackBar(
                                                      content: Text(
                                                        s.coloringCacheCleared,
                                                      ),
                                                    ),
                                                  );
                                                }
                                              },
                                              child: Text(
                                                s.coloringClearCache,
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                            _ReaderSheetCard(
                              icon: Icons.screen_lock_portrait_rounded,
                              title: s.sectionScreen,
                              children: [
                                _ReaderSheetRow(
                                  label: s.keepScreenOn,
                                  subtitle: s.keepScreenOnSubtitle,
                                  control: Switch(
                                    value: _keepScreenOn,
                                    onChanged: (val) =>
                                        select(_currentPrefs.copyWith(keepScreenOn: val)),
                                  ),
                                ),
                                if (ref.read(experimentalParallaxProvider))
                                  _ReaderSheetRow(
                                    label: s.parallax,
                                    subtitle: s.parallaxSubtitle,
                                    control: Switch(
                                      value: _parallaxEnabled,
                                      onChanged: (val) =>
                                          select(_currentPrefs.copyWith(parallax: val)),
                                    ),
                                  ),
                              ],
                            ),
                            _ReaderSheetCard(
                              icon: Icons.swap_vert_rounded,
                              title: s.sectionScrolling,
                              children: [
                                sliderRow(
                                  label: s.autoScrollSpeed,
                                  value: '${_autoScrollSpeed.toStringAsFixed(1)}x',
                                  min: 0.5,
                                  max: 5.0,
                                  divisions: 9,
                                  current: _autoScrollSpeed,
                                  apply: (val) => _autoScrollSpeed = val,
                                ),
                                sliderRow(
                                  label: s.pagePreload,
                                  value: '${_preloadRadius.clamp(1, 10)}',
                                  min: 1,
                                  max: 10,
                                  divisions: 9,
                                  current: _preloadRadius.toDouble().clamp(1.0, 10.0),
                                  apply: (val) => _preloadRadius = val.round().clamp(1, 12),
                                ),
                              ],
                            ),
                            _ReaderSheetCard(
                              icon: Icons.double_arrow_rounded,
                              title: s.sectionTransitions,
                              children: [
                                _ReaderSheetRow(
                                  label: s.prefetchNeighboursTitle,
                                  subtitle: s.prefetchNeighboursSubtitle,
                                  control: Switch(
                                    value: _prefetchNeighbours,
                                    onChanged: (val) =>
                                        select(_currentPrefs.copyWith(prefetchNeighbours: val)),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
  }

  Widget _buildNextChapterSwipeCard(bool isRu) {
    final s = ReaderStrings(isRu);
    if (_nextChapter == null && _nextLocalCbzPath == null) {
      return Container(
        margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: AppTokens.surfaceCard,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFF2F2F2F)),
        ),
        child: Column(
          children: [
            const Icon(Icons.check_circle_outline_rounded, size: 40, color: AppTokens.accent),
            const SizedBox(height: 12),
            Text(
              s.latestChapterReached,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              s.stayTuned,
              style: const TextStyle(fontSize: 12, color: AppTokens.textSecondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            if (_prevChapter != null || _prevLocalCbzPath != null) ...[
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  side: const BorderSide(color: Color(0xFF3A3A3A)),
                  minimumSize: const Size.fromHeight(42),
                ),
                onPressed: _navigateToPrevChapter,
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: Text(
                  _prevChapter != null 
                    ? s.previousWithNumber(_prevChapter!.volume, _prevChapter!.number)
                    : s.previousChapter,
                ),
              ),
              const SizedBox(height: 10),
            ],
            if (_allChapters.isNotEmpty) ...[
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTokens.textPrimary,
                  side: const BorderSide(color: AppTokens.accent),
                  minimumSize: const Size.fromHeight(42),
                ),
                onPressed: _showChapterListDialog,
                icon: const Icon(Icons.format_list_bulleted_rounded, size: 18),
                label: Text(s.allChapters),
              ),
              const SizedBox(height: 10),
            ],
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTokens.accent,
                side: const BorderSide(color: AppTokens.accent),
                minimumSize: const Size.fromHeight(42),
              ),
              onPressed: () async {
                await _findNextChapter();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(_nextChapter != null
                          ? s.nextChapterFound(_nextChapter!.volume, _nextChapter!.number)
                          : s.noNewChapters),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(s.checkNewChapters),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTokens.surfaceCard,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTokens.accent.withValues(alpha: 0.5)),
        boxShadow: const [
          BoxShadow(color: Colors.black38, blurRadius: 12, offset: Offset(0, 4)),
        ],
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.auto_stories_rounded, color: AppTokens.accent, size: 20),
              const SizedBox(width: 8),
              Text(
                s.chapterComplete,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.white70),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (_nextChapter != null)
            Text(
              s.nextWithNumber(_nextChapter!.volume, _nextChapter!.number),
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white),
              textAlign: TextAlign.center,
            )
          else if (_nextLocalCbzPath != null)
            Text(
              s.nextChapter,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white),
              textAlign: TextAlign.center,
            ),
          if (_nextChapter?.name != null && _nextChapter!.name!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              _nextChapter!.name!,
              style: const TextStyle(fontSize: 12, color: AppTokens.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: 18),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: AppTokens.accent,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(48),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: _navigateToNextChapter,
            icon: const Icon(Icons.arrow_forward_rounded, size: 20),
            label: Text(
              s.readNextChapter,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
            ),
          ),
          if (_allChapters.isNotEmpty) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white70,
                side: const BorderSide(color: Color(0xFF3A3A3A)),
                minimumSize: const Size.fromHeight(42),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _showChapterListDialog,
              icon: const Icon(Icons.format_list_bulleted_rounded, size: 18),
              label: Text(s.chapterListCased),
            ),
          ],
          if (_prevChapter != null || _prevLocalCbzPath != null) ...[
            const SizedBox(height: 10),
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: Colors.white60,
                minimumSize: const Size.fromHeight(38),
              ),
              onPressed: _navigateToPrevChapter,
              icon: const Icon(Icons.arrow_back_rounded, size: 16),
              label: Text(
                _prevChapter != null
                  ? s.previousWithNumber(_prevChapter!.volume, _prevChapter!.number)
                  : s.previousChapter,
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Vertical page with a fixed extent. The height comes from the image header, so
/// the list never re-estimates offsets while decoding and scrolling stays stable.
class _VerticalReaderPageItem extends StatefulWidget {
  final int index;
  final double extent;
  final double aspect;
  final rust_cbz.CbzPageSlices? cachedSlices;
  final bool isDownloaded;
  final List<ChapterPage> onlinePages;
  final String Function(String) resolveImageUrl;
  final Future<rust_cbz.CbzPageSlices?> Function(int) getCbzPageSlices;
  final Future<Uint8List?> Function(int)? loadPageBytes;
  final Future<void> Function(String) reloadImage;
  final double zoomLevel;
  final bool upscale;
  final bool cropBorders;
  final double cropPercent;
  final Widget Function(Widget) applyColorFilter;
  final void Function(int, double) onMeasuredAspect;
  final bool parallaxEnabled;
  final String parallaxCacheKey;
  final String? modelsDir;
  final bool coloringEnabled;
  final double coloringIntensity;
  final List<rust_coloring.PaletteColor>? coloringPalette;
  final String coloringSourceKey;
  final void Function(int)? onPageFocus;

  const _VerticalReaderPageItem({
    super.key,
    required this.index,
    required this.extent,
    required this.aspect,
    required this.cachedSlices,
    required this.isDownloaded,
    required this.onlinePages,
    required this.resolveImageUrl,
    required this.getCbzPageSlices,
    required this.reloadImage,
    required this.zoomLevel,
    required this.upscale,
    required this.cropBorders,
    required this.cropPercent,
    required this.applyColorFilter,
    required this.onMeasuredAspect,
    this.loadPageBytes,
    this.parallaxEnabled = false,
    this.parallaxCacheKey = '',
    this.modelsDir,
    this.coloringEnabled = false,
    this.coloringIntensity = 1.0,
    this.coloringPalette,
    this.coloringSourceKey = '',
    this.onPageFocus,
  });

  @override
  State<_VerticalReaderPageItem> createState() => _VerticalReaderPageItemState();
}

class _VerticalReaderPageItemState extends State<_VerticalReaderPageItem> {
  static const double _minAspect = 0.005;
  static const double _maxAspect = 50.0;

  rust_cbz.CbzPageSlices? _cbzSlices;
  bool _isLoadingCbz = false;
  bool _cbzError = false;
  bool _aspectReported = false;

  final GlobalKey _boxKey = GlobalKey();
  final ValueNotifier<double> _localParallaxPosition =
      ValueNotifier<double>(0);
  ScrollableState? _scrollable;
  ScrollPosition? _scrollPosition;
  Uint8List? _parallaxBytes;
  bool _loadingParallaxBytes = false;
  int? _lastFocusedPage;
  bool _scrollUpdateScheduled = false;

  void _reportAspect(ImageProvider provider, BuildContext context) {
    if (_aspectReported) return;
    _aspectReported = true;
    final stream = provider.resolve(createLocalImageConfiguration(context));
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        final aspect = info.image.width / info.image.height;
        if (aspect.isFinite &&
            aspect > _minAspect &&
            aspect < _maxAspect &&
            (widget.aspect <= _minAspect || (aspect - widget.aspect).abs() > 0.005)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.onMeasuredAspect(widget.index, aspect);
          });
        }
        stream.removeListener(listener);
      },
      onError: (_, __) => stream.removeListener(listener),
    );
    stream.addListener(listener);
  }

  void _reportKnownAspect(double aspect) {
    if (_aspectReported) return;
    if (!aspect.isFinite || aspect <= _minAspect || aspect >= _maxAspect) return;
    _aspectReported = true;
    if (widget.aspect > _minAspect && (aspect - widget.aspect).abs() <= 0.005) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onMeasuredAspect(widget.index, aspect);
    });
  }

  @override
  void initState() {
    super.initState();
    _cbzSlices = widget.cachedSlices;
    if (widget.isDownloaded && _cbzSlices == null) {
      _loadCbzSlices();
    }
    _maybeLoadParallaxBytes();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scrollable = Scrollable.maybeOf(context);
    final position = scrollable?.position;
    if (!identical(scrollable, _scrollable)) {
      _scrollable = scrollable;
    }
    if (!identical(position, _scrollPosition)) {
      _scrollPosition?.removeListener(_onScrollTick);
      _scrollPosition = position;
      _scrollPosition?.addListener(_onScrollTick);
    }
    _scheduleScrollUpdate();
  }

  @override
  void didUpdateWidget(covariant _VerticalReaderPageItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index != oldWidget.index || widget.isDownloaded != oldWidget.isDownloaded) {
      _aspectReported = false;
      _lastFocusedPage = null;
      if (widget.index != oldWidget.index) {
        _parallaxBytes = null;
        _loadingParallaxBytes = false;
      }
    }
    // The chapter can be downloaded (or auto-deleted) while it is open.
    if (widget.isDownloaded && !oldWidget.isDownloaded) {
      _cbzSlices = widget.cachedSlices;
      _cbzError = false;
      if (_cbzSlices == null) _loadCbzSlices();
    } else if (_cbzSlices == null && widget.cachedSlices != null) {
      _cbzSlices = widget.cachedSlices;
    }
    if (widget.parallaxEnabled && !oldWidget.parallaxEnabled) {
      _maybeLoadParallaxBytes();
    }
    if (widget.parallaxEnabled != oldWidget.parallaxEnabled ||
        widget.onPageFocus != oldWidget.onPageFocus ||
        widget.index != oldWidget.index) {
      _scheduleScrollUpdate();
    }
  }

  @override
  void dispose() {
    _scrollPosition?.removeListener(_onScrollTick);
    _localParallaxPosition.dispose();
    super.dispose();
  }

  void _onScrollTick() {
    _updateParallaxAndFocus();
  }

  void _scheduleScrollUpdate() {
    if (_scrollUpdateScheduled) return;
    _scrollUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollUpdateScheduled = false;
      if (mounted) _updateParallaxAndFocus();
    });
  }

  void _updateParallaxAndFocus() {
    if (!mounted) return;
    final box = _boxKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    double pageTop;
    double viewportHeight;
    final viewport = _scrollable?.context.findRenderObject();
    if (viewport is RenderBox && viewport.hasSize) {
      pageTop = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      viewportHeight = viewport.size.height;
    } else {
      pageTop = box.localToGlobal(Offset.zero).dy;
      viewportHeight = MediaQuery.sizeOf(context).height;
    }
    final pageHeight = box.size.height;
    if (pageHeight <= 0 || viewportHeight <= 0) return;
    if (widget.parallaxEnabled) {
      final pageCenter = pageTop + pageHeight / 2;
      final viewportCenter = viewportHeight / 2;
      final progress = ((viewportCenter - pageCenter) /
              ((viewportHeight + pageHeight) / 2))
          .clamp(-1.0, 1.0);
      _localParallaxPosition.value = progress;
    }
    final onFocus = widget.onPageFocus;
    if (onFocus != null) {
      final focusLine = viewportHeight * 0.35;
      if (pageTop <= focusLine && pageTop + pageHeight > focusLine) {
        if (_lastFocusedPage != widget.index) {
          _lastFocusedPage = widget.index;
          onFocus(widget.index);
        }
      }
    }
  }

  void _maybeLoadParallaxBytes() {
    if (!widget.parallaxEnabled ||
        !widget.isDownloaded ||
        widget.loadPageBytes == null ||
        _parallaxBytes != null ||
        _loadingParallaxBytes) {
      return;
    }
    _loadingParallaxBytes = true;
    widget.loadPageBytes!(widget.index).then((bytes) {
      if (!mounted) return;
      setState(() {
        _parallaxBytes = bytes;
        _loadingParallaxBytes = false;
      });
    }).catchError((_) {
      if (!mounted) return;
      setState(() => _loadingParallaxBytes = false);
    });
  }

  void _loadCbzSlices() async {
    if (_isLoadingCbz) return;
    _isLoadingCbz = true;
    try {
      final slices = await widget.getCbzPageSlices(widget.index);
      if (mounted) {
        setState(() {
          _cbzSlices = slices;
          _cbzError = slices == null;
          _isLoadingCbz = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _cbzError = true;
          _isLoadingCbz = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final mediaWidth = MediaQuery.sizeOf(context).width;
    final width = isDesktopPlatform && mediaWidth > DesktopLayout.readerVerticalMaxWidth
        ? DesktopLayout.readerVerticalMaxWidth
        : mediaWidth;
    final itemWidth = width * widget.zoomLevel;
    final boxHeight = (widget.extent - 1).clamp(1.0, double.infinity);

    // Decoding a 2000px wide manga page at its source resolution would pin megabytes
    // of RAM per page; decode at the on-screen pixel width instead. Upscale mode
    // keeps a larger texture so zoomed pages are interpolated from more pixels.
    final baseCacheWidth =
        (itemWidth * MediaQuery.devicePixelRatioOf(context)).round().clamp(128, 4096);
    final cacheWidth = widget.upscale
        ? (baseCacheWidth * 2).clamp(128, 4096)
        : baseCacheWidth;
    final knownAspect = widget.aspect > _minAspect && widget.aspect < _maxAspect;
    final fit = knownAspect ? BoxFit.fitWidth : BoxFit.contain;
    // Tall webtoon strips exceed GPU GL_MAX_TEXTURE_SIZE (4096-8192px) if only
    // width is constrained, causing solid black textures on Android.
    final maxTextureHeight = Platform.isAndroid ? 4096 : 8192;

    Widget content;
    if (widget.isDownloaded) {
      final slices = _cbzSlices;
      if (slices != null) {
        final pageWidth = slices.width;
        final pageHeight = slices.height;
        if (pageWidth > 0 && pageHeight > 0) {
          _reportKnownAspect(pageWidth / pageHeight);
        }
        final tiles = slices.slices;
        if (tiles.length == 1) {
          final provider = MemoryImage(tiles.first.bytes);
          if (pageWidth <= 0 || pageHeight <= 0) {
            _reportAspect(provider, context);
          }
          content = Image(
            image: ResizeImage(
              provider,
              width: cacheWidth,
              height: maxTextureHeight,
              policy: ResizeImagePolicy.fit,
            ),
            width: itemWidth,
            height: boxHeight,
            fit: fit,
            alignment: Alignment.topCenter,
            filterQuality: FilterQuality.high,
            gaplessPlayback: true,
          );
        } else if (tiles.isNotEmpty) {
          final aspect = pageWidth > 0 && pageHeight > 0
              ? pageWidth / pageHeight
              : (knownAspect ? widget.aspect : 0.72);
          content = ReaderTiledPage(
            slices: slices,
            width: width,
            aspect: aspect,
            cacheWidth: cacheWidth,
          );
        } else {
          content = Container(
            color: AppTokens.surfaceDeep,
            alignment: Alignment.center,
            child: const Icon(Icons.broken_image, color: Colors.white54),
          );
        }
      } else if (_cbzError) {
        content = Container(
          color: AppTokens.surfaceDeep,
          alignment: Alignment.center,
          child: const Icon(Icons.broken_image, color: Colors.white54),
        );
      } else {
        content = Container(
          color: AppTokens.surfaceDeep,
          alignment: Alignment.center,
          child: const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      }
    } else if (widget.index < widget.onlinePages.length) {
      final pageUrl = widget.resolveImageUrl(widget.onlinePages[widget.index].url);
      final int? memCacheWidth;
      final int? memCacheHeight;
      if (knownAspect && (cacheWidth / widget.aspect).round() > maxTextureHeight) {
        memCacheWidth = null;
        memCacheHeight = maxTextureHeight;
      } else {
        memCacheWidth = cacheWidth;
        memCacheHeight = null;
      }

      content = CachedNetworkImage(
        imageUrl: pageUrl,
        httpHeaders: const {'Referer': 'https://mangalib.org/'},
        filterQuality: FilterQuality.high,
        memCacheWidth: memCacheWidth,
        memCacheHeight: memCacheHeight,
        fadeInDuration: Duration.zero,
        fadeOutDuration: Duration.zero,
        imageBuilder: (ctx, imageProvider) {
          _reportAspect(imageProvider, ctx);
          return Image(
            image: imageProvider,
            width: itemWidth,
            height: boxHeight,
            fit: fit,
            alignment: Alignment.topCenter,
            filterQuality: FilterQuality.high,
          );
        },
        placeholder: (ctx, url) => Container(
          color: AppTokens.surfaceDeep,
          alignment: Alignment.center,
          child: const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
        errorWidget: (ctx, url, err) => InkWell(
          onTap: () => widget.reloadImage(pageUrl),
          child: Container(
            color: AppTokens.surfaceDeep,
            alignment: Alignment.center,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.refresh_rounded, color: Colors.white70, size: 32),
                const SizedBox(height: 8),
                Text(
                  ReaderStrings.of(context).tapToRetry,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      content = Container(
        color: AppTokens.surfaceDeep,
        alignment: Alignment.center,
        child: const Icon(Icons.broken_image, color: Colors.white54),
      );
    }

    if (widget.parallaxEnabled && widget.zoomLevel <= 1.01) {
      if (widget.isDownloaded) {
        final bytes = _parallaxBytes;
        if (bytes != null) {
          content = ReaderParallaxPage(
            cacheKey: widget.parallaxCacheKey,
            fallback: content,
            fit: fit,
            alignment: Alignment.topCenter,
            pagePosition: _localParallaxPosition,
            pageIndex: 0,
            pageBytes: bytes,
            decodeWidth: cacheWidth,
            axis: ReaderParallaxAxis.vertical,
            modelsDir: widget.modelsDir,
          );
        }
      } else if (widget.index < widget.onlinePages.length) {
        content = ReaderParallaxPage(
          cacheKey: widget.parallaxCacheKey,
          fallback: content,
          fit: fit,
          alignment: Alignment.topCenter,
          pagePosition: _localParallaxPosition,
          pageIndex: 0,
          pageUrl: widget.resolveImageUrl(widget.onlinePages[widget.index].url),
          decodeWidth: cacheWidth,
          axis: ReaderParallaxAxis.vertical,
          modelsDir: widget.modelsDir,
        );
      }
    }

    if (widget.coloringEnabled && widget.coloringPalette != null) {
      content = ReaderColorLayer(
        sourceKey: widget.coloringSourceKey,
        enabled: true,
        intensity: widget.coloringIntensity,
        palette: widget.coloringPalette,
        fit: fit,
        alignment: Alignment.topCenter,
        cacheWidth: cacheWidth,
        cacheHeightCap: maxTextureHeight,
        loadBytes: widget.loadPageBytes != null
            ? () => widget.loadPageBytes!(widget.index)
            : null,
        child: content,
      );
    }

    if (widget.cropBorders) {
      final scaleFactor = 1.0 + (widget.cropPercent * 2 / 100.0);
      content = ClipRect(
        child: Transform.scale(scale: scaleFactor, child: content),
      );
    }

    _scheduleScrollUpdate();
    return KeyedSubtree(
      key: _boxKey,
      child: SizedBox(
        width: width,
        height: boxHeight,
        child: ClipRect(
          child: widget.applyColorFilter(content),
        ),
      ),
    );
  }
}
/// Dedicated horizontal page item with its own zoom transform. The viewer stays
/// mounted so pinch and double tap work at fit scale; while the page is zoomed the
/// parent switches the PageView physics off so drags pan the bitmap instead of
/// flipping pages (a PageView drag beats the viewer in the gesture arena).
class _HorizontalReaderPageItem extends StatefulWidget {
  final int index;
  final bool isDownloaded;
  final List<ChapterPage> onlinePages;
  final String Function(String) resolveImageUrl;
  final Future<Uint8List?> Function(int) getCbzPage;
  final Future<Uint8List?> Function(int)? loadPageBytes;
  final Future<void> Function(String) reloadImage;
  final double zoomLevel;
  final bool upscale;
  final int zoomResetToken;
  final bool cropBorders;
  final double cropPercent;
  final BoxFit boxFit;
  final Widget Function(Widget) applyColorFilter;
  final void Function(bool zoomed) onZoomChanged;
  final bool parallaxEnabled;
  final ValueListenable<double>? pagePosition;
  final String parallaxCacheKey;
  final String? modelsDir;
  final bool coloringEnabled;
  final double coloringIntensity;
  final List<rust_coloring.PaletteColor>? coloringPalette;
  final String coloringSourceKey;

  const _HorizontalReaderPageItem({
    super.key,
    required this.index,
    required this.isDownloaded,
    required this.onlinePages,
    required this.resolveImageUrl,
    required this.getCbzPage,
    required this.reloadImage,
    required this.zoomLevel,
    required this.upscale,
    required this.zoomResetToken,
    required this.cropBorders,
    required this.cropPercent,
    required this.boxFit,
    required this.applyColorFilter,
    required this.onZoomChanged,
    this.loadPageBytes,
    this.parallaxEnabled = false,
    this.pagePosition,
    this.parallaxCacheKey = '',
    this.modelsDir,
    this.coloringEnabled = false,
    this.coloringIntensity = 1.0,
    this.coloringPalette,
    this.coloringSourceKey = '',
  });

  @override
  State<_HorizontalReaderPageItem> createState() => _HorizontalReaderPageItemState();
}

class _HorizontalReaderPageItemState extends State<_HorizontalReaderPageItem>
    with SingleTickerProviderStateMixin {
  static const double _doubleTapScale = 2.5;

  Uint8List? _cbzBytes;
  bool _isLoadingCbz = false;
  bool _cbzError = false;

  final TransformationController _transformController = TransformationController();
  late final AnimationController _zoomAnimationController;
  Animation<Matrix4>? _zoomAnimation;
  Offset _doubleTapPosition = Offset.zero;
  bool _isZoomed = false;

  @override
  void initState() {
    super.initState();
    if (widget.isDownloaded) {
      _loadCbzBytes();
    }
    _zoomAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(_applyZoomFrame);
    _transformController.addListener(_syncZoomFlag);
  }

  @override
  void dispose() {
    _zoomAnimationController.dispose();
    _transformController.removeListener(_syncZoomFlag);
    _transformController.dispose();
    super.dispose();
  }

  double get _matrixScale => _transformController.value.getMaxScaleOnAxis();

  void _applyZoomFrame() {
    final animation = _zoomAnimation;
    if (animation != null) _transformController.value = animation.value;
  }

  /// InteractiveViewer owns a scale recognizer that would swallow the horizontal
  /// drag before PageView sees it, so the parent only stops paging while zoomed in.
  void _syncZoomFlag() {
    final zoomed = _matrixScale > 1.001;
    if (zoomed == _isZoomed) return;
    if (!mounted) {
      _isZoomed = zoomed;
      return;
    }
    setState(() => _isZoomed = zoomed);
    widget.onZoomChanged(zoomed);
  }

  @override
  void didUpdateWidget(covariant _HorizontalReaderPageItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.zoomResetToken != oldWidget.zoomResetToken) {
      _zoomAnimationController.stop();
      _transformController.value = Matrix4.identity();
    }
    if (widget.isDownloaded && !oldWidget.isDownloaded) {
      _loadCbzBytes();
    }
  }

  void _loadCbzBytes() async {
    if (_isLoadingCbz) return;
    _isLoadingCbz = true;
    try {
      final bytes = await widget.getCbzPage(widget.index);
      if (mounted) {
        setState(() {
          _cbzBytes = bytes;
          _cbzError = bytes == null;
          _isLoadingCbz = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _cbzError = true;
          _isLoadingCbz = false;
        });
      }
    }
  }

  Widget _buildPage(bool isRu, int cacheWidth) {
    Widget content;
    if (widget.isDownloaded) {
      if (_cbzBytes != null) {
        content = Image.memory(
          _cbzBytes!,
          fit: widget.boxFit,
          filterQuality: FilterQuality.high,
          gaplessPlayback: true,
          cacheWidth: cacheWidth,
        );
      } else if (_cbzError) {
        content = const Center(child: Icon(Icons.broken_image, color: Colors.white54));
      } else {
        content = const Center(
          child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2)),
        );
      }
    } else if (widget.index < widget.onlinePages.length) {
      final pageUrl = widget.resolveImageUrl(widget.onlinePages[widget.index].url);
      
      content = CachedNetworkImage(
        imageUrl: pageUrl,
        httpHeaders: const {'Referer': 'https://mangalib.org/'},
        fit: widget.boxFit,
        filterQuality: FilterQuality.high,
        memCacheWidth: cacheWidth,
        placeholder: (ctx, url) => const Center(
          child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
        errorWidget: (ctx, url, err) => InkWell(
          onTap: () => widget.reloadImage(pageUrl),
          child: Container(
            color: AppTokens.surfaceDeep,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.refresh_rounded, color: Colors.white70, size: 32),
                  const SizedBox(height: 8),
                  Text(
                    ReaderStrings(isRu).tapToRetry,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } else {
      content = const Center(child: Icon(Icons.broken_image, color: Colors.white54));
    }

    if (widget.parallaxEnabled && widget.pagePosition != null) {
      if (widget.isDownloaded) {
        if (_cbzBytes != null) {
          content = ReaderParallaxPage(
            cacheKey: widget.parallaxCacheKey,
            fallback: content,
            fit: widget.boxFit,
            pagePosition: widget.pagePosition!,
            pageIndex: widget.index,
            pageBytes: _cbzBytes,
            decodeWidth: cacheWidth,
            modelsDir: widget.modelsDir,
          );
        }
      } else if (widget.index < widget.onlinePages.length) {
        content = ReaderParallaxPage(
          cacheKey: widget.parallaxCacheKey,
          fallback: content,
          fit: widget.boxFit,
          pagePosition: widget.pagePosition!,
          pageIndex: widget.index,
          pageUrl: widget.resolveImageUrl(widget.onlinePages[widget.index].url),
          decodeWidth: cacheWidth,
          modelsDir: widget.modelsDir,
        );
      }
    }

    if (widget.coloringEnabled && widget.coloringPalette != null) {
      content = ReaderColorLayer(
        sourceKey: widget.coloringSourceKey,
        enabled: true,
        intensity: widget.coloringIntensity,
        palette: widget.coloringPalette,
        fit: widget.boxFit,
        cacheWidth: cacheWidth,
        pageBytes: widget.isDownloaded ? _cbzBytes : null,
        loadBytes: widget.loadPageBytes != null
            ? () => widget.loadPageBytes!(widget.index)
            : null,
        child: content,
      );
    }

    if (widget.cropBorders) {
      final scaleFactor = 1.0 + (widget.cropPercent * 2 / 100.0);
      content = ClipRect(
        child: Transform.scale(scale: scaleFactor, child: content),
      );
    }

    return widget.applyColorFilter(content);
  }

  /// Decodes at the pixels the page actually occupies on screen. The double-tap matrix
  /// scale is deliberately excluded: changing the decode size swaps the provider, which
  /// makes CachedNetworkImage drop the bitmap and fade its spinner back in mid-gesture.
  int _decodeWidth(double logicalWidth, double devicePixelRatio) {
    final zoom = widget.zoomLevel.clamp(1.0, 4.0);
    final upscale = widget.upscale ? 2.0 : 1.0;
    return (logicalWidth * devicePixelRatio * zoom * upscale).round().clamp(128, 4096);
  }

  void _handleDoubleTapDown(TapDownDetails details) {
    _doubleTapPosition = details.localPosition;
  }

  void _handleDoubleTap() {
    final zoomOut = _matrixScale > 1.05;
    final target = zoomOut
        ? Matrix4.identity()
        : _anchoredScaleMatrix(_doubleTapPosition, _doubleTapScale);
    _zoomAnimationController.stop();
    _zoomAnimation = Matrix4Tween(
      begin: _transformController.value,
      end: target,
    ).animate(
      CurvedAnimation(parent: _zoomAnimationController, curve: Curves.easeOutCubic),
    );
    _zoomAnimationController.forward(from: 0.0);
  }

  /// M = T(-anchor * (scale - 1)) * S(scale) keeps the tapped pixel under the finger.
  Matrix4 _anchoredScaleMatrix(Offset anchor, double scale) {
    return Matrix4.identity()
      ..translateByDouble(-anchor.dx * (scale - 1), -anchor.dy * (scale - 1), 0.0, 1.0)
      ..scaleByDouble(scale, scale, 1.0, 1.0);
  }

  void _handleInteractionStart(ScaleStartDetails details) {
    _zoomAnimationController.stop();
  }

  void _handleInteractionEnd(ScaleEndDetails details) {
    if (_matrixScale > 1.02) return;
    _transformController.value = Matrix4.identity();
  }

  @override
  Widget build(BuildContext context) {
    // Resolved outside of LayoutBuilder: inherited widgets cannot be depended on from
    // a builder that runs during layout.
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final fallbackWidth = MediaQuery.sizeOf(context).width;
    final isRu = Localizations.localeOf(context).languageCode == 'ru';
    final baseScale = widget.zoomLevel.clamp(1.0, 4.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final logicalWidth = constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : fallbackWidth;
        final page = _buildPage(isRu, _decodeWidth(logicalWidth, devicePixelRatio));

        final Widget pageSurface = isDesktopPlatform
            ? SizedBox.expand(
                child: Transform.scale(scale: baseScale, child: page),
              )
            : Center(
                child: Transform.scale(scale: baseScale, child: page),
              );

        final Widget body = InteractiveViewer(
          transformationController: _transformController,
          minScale: 1.0,
          maxScale: 4.0,
          // Panning is only meaningful once the page is zoomed; at fit scale the
          // horizontal drag has to stay available to the PageView.
          panEnabled: _isZoomed,
          clipBehavior: Clip.none,
          onInteractionStart: _handleInteractionStart,
          onInteractionEnd: _handleInteractionEnd,
          child: pageSurface,
        );

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTapDown: _handleDoubleTapDown,
          onDoubleTap: _handleDoubleTap,
          child: body,
        );
      },
    );
  }
}

class _ColoringPreviewDialog extends StatefulWidget {
  const _ColoringPreviewDialog({
    required this.isRu,
    required this.pageBytes,
    required this.palette,
    required this.colorize,
    required this.initialIntensity,
  });

  final bool isRu;
  final Future<Uint8List?> pageBytes;
  final Future<List<rust_coloring.PaletteColor>> palette;
  final Future<Uint8List> Function(
    Uint8List bytes,
    List<rust_coloring.PaletteColor> palette,
  ) colorize;
  final double initialIntensity;

  @override
  State<_ColoringPreviewDialog> createState() => _ColoringPreviewDialogState();
}

class _ColoringPreviewDialogState extends State<_ColoringPreviewDialog> {
  bool _loading = true;
  bool _failed = false;
  Uint8List? _original;
  Uint8List? _colored;
  late double _intensity;

  @override
  void initState() {
    super.initState();
    _intensity = widget.initialIntensity.clamp(0.2, 1.0);
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await widget.pageBytes;
      final palette = await widget.palette;
      if (bytes == null || bytes.isEmpty) {
        throw StateError('No page bytes');
      }
      final colored = await widget.colorize(bytes, palette);
      if (!mounted) return;
      setState(() {
        _original = bytes;
        _colored = colored;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ReaderStrings(widget.isRu);
    Widget body;
    if (_loading) {
      body = SizedBox(
        height: 200,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(strokeWidth: 2),
              const SizedBox(height: 12),
              Text(
                s.coloringPreparing,
                style: const TextStyle(fontSize: 12, color: AppTokens.textSecondary),
              ),
            ],
          ),
        ),
      );
    } else if (_failed || _original == null || _colored == null) {
      body = SizedBox(
        height: 120,
        child: Center(
          child: Text(
            s.coloringPreviewFailed,
            style: const TextStyle(fontSize: 13, color: AppTokens.textSecondary),
          ),
        ),
      );
    } else {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      s.coloringBefore,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppTokens.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 190,
                      child: Image.memory(
                        _original!,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      s.coloringAfter,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppTokens.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 190,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.memory(
                            _original!,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                          ),
                          Opacity(
                            opacity: _intensity,
                            child: Image.memory(
                              _colored!,
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  s.coloringIntensity,
                  style: const TextStyle(fontSize: 12, color: AppTokens.textPrimary),
                ),
              ),
              Text(
                '${(_intensity * 100).round()}%',
                style: const TextStyle(fontSize: 12, color: AppTokens.textSecondary),
              ),
            ],
          ),
          Slider(
            value: _intensity,
            min: 0.2,
            max: 1.0,
            divisions: 8,
            onChanged: (value) => setState(() => _intensity = value),
          ),
        ],
      );
    }
    return AlertDialog(
      backgroundColor: AppTokens.surfaceBase,
      title: Text(
        s.coloringPreviewTitle,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
      ),
      content: SizedBox(
        width: isDesktopPlatform ? 560 : double.maxFinite,
        child: body,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(s.coloringClose),
        ),
      ],
    );
  }
}

/// Reader chrome slides in from the screen edge it belongs to and fades, so a tap
/// no longer makes a full-width bar appear in a single frame.
class _ChromeReveal extends StatelessWidget {
  const _ChromeReveal({
    required this.visible,
    required this.slide,
    required this.child,
  });

  final bool visible;
  final Offset slide;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return AnimatedSlide(
      offset: visible ? Offset.zero : slide,
      duration: reduceMotion ? Duration.zero : AppTokens.normal,
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: reduceMotion ? Duration.zero : AppTokens.fast,
        curve: Curves.easeOut,
        child: child,
      ),
    );
  }
}

class _ReaderHud extends StatefulWidget {
  final ValueNotifier<int> pageIndexNotifier;
  final int totalPages;

  const _ReaderHud({
    required this.pageIndexNotifier,
    required this.totalPages,
  });

  @override
  State<_ReaderHud> createState() => _ReaderHudState();
}

class _ReaderHudState extends State<_ReaderHud> {
  String _currentTime = "";
  int _batteryLevel = 100;
  BatteryState _batteryState = BatteryState.full;
  Timer? _clockTimer;
  StreamSubscription<BatteryState>? _batteryStateSub;

  @override
  void initState() {
    super.initState();
    _updateTime();
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) => _updateTime());
    _initBattery();
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _batteryStateSub?.cancel();
    super.dispose();
  }

  void _updateTime() {
    final now = DateTime.now();
    final h = now.hour.toString().padLeft(2, '0');
    final m = now.minute.toString().padLeft(2, '0');
    if (mounted) setState(() => _currentTime = '$h:$m');
  }

  void _initBattery() async {
    try {
      final battery = Battery();
      final lvl = await battery.batteryLevel;
      if (mounted) setState(() => _batteryLevel = lvl);
      _batteryStateSub = battery.onBatteryStateChanged.listen((state) {
        if (mounted) setState(() => _batteryState = state);
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: widget.pageIndexNotifier,
      builder: (context, pageIndex, _) {
        final pct = widget.totalPages > 0 ? (((pageIndex + 1) / widget.totalPages) * 100).toInt() : 0;
        return IgnorePointer(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white12),
              boxShadow: const [
                BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 2)),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_currentTime.isNotEmpty) ...[
                  Text(_currentTime, style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.bold)),
                  const SizedBox(width: 8),
                ],
                Icon(
                  _batteryState == BatteryState.charging ? Icons.battery_charging_full_rounded : Icons.battery_std_rounded,
                  color: Colors.white70,
                  size: 13,
                ),
                const SizedBox(width: 2),
                Text('$_batteryLevel%', style: const TextStyle(color: Colors.white70, fontSize: 11)),
                const SizedBox(width: 8),
                Container(width: 1, height: 10, color: Colors.white24),
                const SizedBox(width: 8),
                Text(
                  '${pageIndex + 1}/${widget.totalPages} ($pct%)',
                  style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ReaderSheetCard extends StatelessWidget {
  const _ReaderSheetCard({
    required this.icon,
    required this.title,
    required this.children,
  });

  final IconData icon;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppTokens.spaceMd),
      padding: const EdgeInsets.fromLTRB(AppTokens.spaceMd, AppTokens.spaceSm, AppTokens.spaceMd, AppTokens.spaceSm),
      decoration: BoxDecoration(
        color: AppTokens.surfaceCard,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: AppTokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: AppTokens.spaceXs, bottom: AppTokens.spaceXs),
            child: Row(
              children: [
                Icon(icon, size: 16, color: AppTokens.accent),
                const SizedBox(width: AppTokens.spaceSm),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: AppTokens.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          ...children,
        ],
      ),
    );
  }
}

class _ReaderSheetRow extends StatelessWidget {
  const _ReaderSheetRow({
    required this.label,
    this.subtitle,
    required this.control,
  });

  final String label;
  final String? subtitle;
  final Widget control;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppTokens.textPrimary),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: const TextStyle(fontSize: 11, height: 1.3, color: AppTokens.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppTokens.spaceMd),
          control,
        ],
      ),
    );
  }
}

class _ReaderSheetValueBadge extends StatelessWidget {
  const _ReaderSheetValueBadge(this.value);

  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 52),
      padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceSm, vertical: AppTokens.spaceXs),
      decoration: BoxDecoration(
        color: AppTokens.surfaceRaised,
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        border: Border.all(color: AppTokens.borderStrong),
      ),
      child: Text(
        value,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
          color: Colors.white,
          fontFeatures: AppTheme.tabularFigures,
        ),
      ),
    );
  }
}

class _ReaderSheetOption<T> {
  const _ReaderSheetOption(this.value, this.label);

  final T value;
  final String label;
}

class _ReaderSheetSelect<T> extends StatelessWidget {
  const _ReaderSheetSelect({
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final T value;
  final List<_ReaderSheetOption<T>> options;
  final ValueChanged<T> onChanged;

  _ReaderSheetOption<T> get _current {
    for (final option in options) {
      if (option.value == value) return option;
    }
    return options.first;
  }

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<T>(
      tooltip: '',
      initialValue: value,
      color: AppTokens.surfaceRaised,
      position: PopupMenuPosition.under,
      padding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        side: const BorderSide(color: AppTokens.borderStrong),
      ),
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (final option in options)
          PopupMenuItem<T>(
            value: option.value,
            height: 40,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 20,
                  child: option.value == value
                      ? const Icon(Icons.check_rounded, size: 16, color: AppTokens.accent)
                      : null,
                ),
                Text(
                  option.label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: option.value == value ? FontWeight.w600 : FontWeight.normal,
                    color: option.value == value ? Colors.white : AppTokens.textPrimary,
                  ),
                ),
              ],
            ),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 180),
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
          decoration: BoxDecoration(
            color: AppTokens.surfaceRaised,
            borderRadius: BorderRadius.circular(AppTokens.radiusSm),
            border: Border.all(color: AppTokens.borderStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  _current.label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Colors.white),
                ),
              ),
              const SizedBox(width: 2),
              const Icon(Icons.expand_more_rounded, size: 16, color: AppTokens.accent),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReaderPresetChip extends StatelessWidget {
  const _ReaderPresetChip({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppTokens.accent.withValues(alpha: 0.16) : AppTokens.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        side: BorderSide(color: selected ? AppTokens.accent : AppTokens.borderStrong),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: selected ? AppTokens.accent : AppTokens.textSecondary),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: selected ? Colors.white : AppTokens.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChapterListScrollHost extends StatefulWidget {
  const _ChapterListScrollHost({
    required this.initialOffset,
    required this.builder,
  });

  final double initialOffset;
  final Widget Function(ScrollController controller) builder;

  @override
  State<_ChapterListScrollHost> createState() => _ChapterListScrollHostState();
}

class _ChapterListScrollHostState extends State<_ChapterListScrollHost> {
  late final ScrollController _controller =
      ScrollController(initialScrollOffset: widget.initialOffset);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_controller);
}




