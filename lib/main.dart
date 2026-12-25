import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'package:dynamic_color/dynamic_color.dart' show DynamicColorBuilder;
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/src/rust/frb_generated.dart';
import 'theme/app_theme.dart';
import 'desktop/desktop_platform.dart';
import 'desktop/desktop_shell.dart';
import 'pages/home_page.dart';
import 'pages/search_page.dart';
import 'pages/library_page.dart';
import 'pages/downloads_page.dart';
import 'pages/profile_page.dart';
import 'pages/settings_page.dart';
import 'pages/manga_details_page.dart';
import 'pages/reader_page.dart';
import 'pages/login_webview_page.dart';
import 'pages/onboarding_page.dart';
import 'pages/achievements_page.dart';
import 'pages/statistics_page.dart';
import 'pages/history_page.dart';
import 'pages/bookmarks_page.dart';
import 'widgets/offline_banner.dart';
import 'widgets/manga_card.dart' show CoverHeroScope;
import 'widgets/shell_back_scope.dart';
import 'l10n/strings/shell_strings.dart';
import 'providers/settings_provider.dart';
import 'utils/tab_reselect.dart';

import 'services/streak_notification_service.dart';
import 'services/chapter_tracker_service.dart';
import 'services/download_queue_service.dart';
import 'services/achievement_events.dart';
import 'services/notification_navigation.dart';
import 'services/local_file_open_service.dart';
import 'services/continue_reading_widget_service.dart';
import 'services/onboarding_service.dart';
import 'services/window_state_service.dart';
import 'package:mangaloader/theme/app_tokens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();

  // Initialize database first: the saved window geometry lives in the settings table.
  final appDir = await getApplicationDocumentsDirectory();
  await rust_storage.initDatabase(appDir: appDir.path);

  // Decided before the router exists so a fresh install never mounts the home
  // tab (and fires its network loads) behind the onboarding flow.
  final showOnboarding = await OnboardingService.shouldShowOnboarding();
  _startedInOnboarding = showOnboarding;
  _router = _buildRouter(showOnboarding ? '/onboarding' : '/');

  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    await windowManager.ensureInitialized();
    const windowOptions = WindowOptions(
      size: Size(1200, 800),
      minimumSize: Size(450, 600),
      center: true,
      title: "Manga Loader",
    );
    windowManager.waitUntilReadyToShow(windowOptions, () async {
      // Restore before showing so the saved bounds win over the centered defaults.
      await WindowStateService.restore();
      await windowManager.show();
      await windowManager.focus();
      WindowStateService.startTracking();
    });
  }

  // Initialize Streak Push Notifications
  await StreakNotificationService.init();

  // Initialize Background Sync (Workmanager on Android)
  await ChapterTrackerService.initBackgroundWork();

  await LocalFileOpenService.init();
  await ContinueReadingWidgetService.init();
  NotificationNavigation.attachRouter(_router);
  LocalFileOpenService.attachRouter(_router);
  ContinueReadingWidgetService.attachRouter(_router);

  runApp(const ProviderScope(child: MangaLoaderApp()));
}

class AppScrollBehavior extends MaterialScrollBehavior {
  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };
}

class MangaLoaderApp extends ConsumerStatefulWidget {
  const MangaLoaderApp({super.key});

  @override
  ConsumerState<MangaLoaderApp> createState() => _MangaLoaderAppState();
}

class _MangaLoaderAppState extends ConsumerState<MangaLoaderApp>
    with WidgetsBindingObserver {
  Timer? _widgetSyncTimer;
  bool _pendingNavigationProcessed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _router.routerDelegate.addListener(_scheduleWidgetSync);
    _router.routerDelegate.addListener(_onRouterChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await loadPersistentSettings(ref);
      final events = AchievementEvents.instance;
      await events.ensureLoaded();
      events.increment('app_opens');
      events.addToSet('app_days', achievementDayKey(DateTime.now()));
      // Re-schedule with the language the user actually configured; the early call in
      // main() runs before preferences are read from the database.
      await StreakNotificationService.scheduleDailyStreakReminder(
        isRu: StreakNotificationService.resolveIsRuFromCode(
          ref.read(localeProvider)?.languageCode,
        ),
        enabled: ref.read(streakNotificationsEnabledProvider),
      );
      // Resume downloads that were interrupted by the previous app shutdown.
      await DownloadQueueService.instance.restoreAndResume(ref);
      ChapterTrackerService.checkLibraryUpdates(ref);
      ChapterTrackerService.startForegroundPeriodicTracking(ref);
      if (_startedInOnboarding) {
        _onRouterChanged();
      } else {
        _processPendingNavigation();
      }
      await _syncContinueReadingWidget();
    });
  }

  @override
  void dispose() {
    _widgetSyncTimer?.cancel();
    _router.routerDelegate.removeListener(_scheduleWidgetSync);
    _router.routerDelegate.removeListener(_onRouterChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Pending archive and widget routes must wait while onboarding is on screen;
  /// otherwise the reader opens above it and closing the reader lands back on
  /// the setup flow. They run once onboarding hands over to the home route.
  void _processPendingNavigation() {
    if (_pendingNavigationProcessed) return;
    _pendingNavigationProcessed = true;
    LocalFileOpenService.processPending();
    ContinueReadingWidgetService.processPending();
  }

  void _onRouterChanged() {
    if (!_startedInOnboarding || _pendingNavigationProcessed) return;
    if (_router.routerDelegate.currentConfiguration.uri.path != '/') return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _processPendingNavigation();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _scheduleWidgetSync();
    } else if (state == AppLifecycleState.paused) {
      unawaited(_syncContinueReadingWidget());
    }
  }

  void _scheduleWidgetSync() {
    if (!Platform.isAndroid) return;
    _widgetSyncTimer?.cancel();
    _widgetSyncTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_syncContinueReadingWidget()),
    );
  }

  Future<void> _syncContinueReadingWidget() async {
    if (!Platform.isAndroid) return;
    final isRu = StreakNotificationService.resolveIsRuFromCode(
      ref.read(localeProvider)?.languageCode,
    );
    await ContinueReadingWidgetService.sync(isRu: isRu);
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);
    final isAmoled = ref.watch(amoledModeProvider);
    final locale = ref.watch(localeProvider);
    final textScalePercent = ref.watch(uiTextScaleProvider);

    return DynamicColorBuilder(
      builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
        final ColorScheme lightColorScheme = lightDynamic ?? AppTheme.lightTheme.colorScheme;
        final ColorScheme darkColorScheme = isAmoled
            ? AppTheme.amoledTheme.colorScheme
            : (darkDynamic ?? AppTheme.darkTheme.colorScheme);

        final ThemeData darkThemeToUse = (isAmoled ? AppTheme.amoledTheme : AppTheme.darkTheme).copyWith(
          colorScheme: darkColorScheme,
        );

        final ThemeData lightThemeToUse = AppTheme.lightTheme.copyWith(
          colorScheme: lightColorScheme,
        );

        final Widget app = MaterialApp.router(
          title: 'Manga Loader',
          theme: lightThemeToUse,
          darkTheme: darkThemeToUse,
          themeMode: themeMode,
          themeAnimationDuration: AppTokens.slow,
          themeAnimationCurve: Curves.easeOutCubic,
          locale: locale,
          // Keeps the navigation stack when Android recreates the activity after
          // the user spends time in another app; without it the process restart
          // always lands on the home tab.
          restorationScopeId: 'manga-loader',
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [
            Locale('ru'),
            Locale('en'),
          ],
          scrollBehavior: AppScrollBehavior(),
          debugShowCheckedModeBanner: false,
          routerConfig: _router,
          builder: (context, child) {
            final mediaQuery = MediaQuery.of(context);
            final systemScale = mediaQuery.textScaler.scale(14) / 14;
            // The OS accessibility size and the app slider multiply; the cap
            // keeps dense lists from overflowing when both are raised.
            final combined = (systemScale * textScalePercent / 100).clamp(0.8, 2.0);
            return MediaQuery(
              data: mediaQuery.copyWith(textScaler: TextScaler.linear(combined)),
              child: child ?? const SizedBox.shrink(),
            );
          },
        );
        return app;
      },
    );
  }
}

/// Desktop routes keep the navigation rail mounted around the routed page.
/// Mobile keeps its original push transitions.
Page<void> _adaptivePage(
  GoRouterState state,
  Widget child, {
  Offset begin = const Offset(1, 0),
  bool guardRoute = true,
}) {
  final guarded = guardRoute ? RouteBackGuard(child: child) : child;
  if (isDesktopPlatform) {
    return NoTransitionPage<void>(
      key: state.pageKey,
      child: DesktopShell(
        location: state.uri.path,
        child: guarded,
      ),
    );
  }
  return CustomTransitionPage<void>(
    key: state.pageKey,
    child: guarded,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
      final fade = Tween<double>(begin: 0, end: 1)
          .chain(CurveTween(curve: Curves.easeOut))
          .animate(animation);
      final slide = Tween<Offset>(
        begin: Offset(begin.dx * 0.35, begin.dy * 0.35),
        end: Offset.zero,
      ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(animation);
      return FadeTransition(
        opacity: fade,
        child: SlideTransition(position: slide, child: child),
      );
    },
  );
}

Widget _readerTransition(
  BuildContext context,
  Animation<double> animation,
  Widget child,
) {
  if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
  final fade = Tween<double>(begin: 0, end: 1)
      .chain(CurveTween(curve: Curves.easeOut))
      .animate(animation);
  final scale = Tween<double>(begin: 1.015, end: 1)
      .chain(CurveTween(curve: Curves.easeOutCubic))
      .animate(animation);
  return FadeTransition(
    opacity: fade,
    child: ScaleTransition(scale: scale, child: child),
  );
}

late final GoRouter _router;
late final bool _startedInOnboarding;

// All shell tabs share one page key so the AppShell state (and its mounted
// IndexedStack tabs) survives tab switches while each tab still has its own
// top-level GoRoute. A ShellRoute cannot be used because AppShell renders the
// tabs itself and ignores the shell's nested navigator; GoRouter's popRoute
// then dereferences that missing navigator and system back exits the app.
const ValueKey<String> _appShellPageKey = ValueKey<String>('app-shell');

Page<void> _shellTabPage(GoRouterState state) => NoTransitionPage<void>(
  key: _appShellPageKey,
  child: AppShell(location: state.uri.path),
);

GoRouter _buildRouter(String initialLocation) => GoRouter(
  initialLocation: initialLocation,
  restorationScopeId: 'manga-loader-router',
  routes: [
    GoRoute(
      path: '/onboarding',
      pageBuilder: (context, state) =>
          const NoTransitionPage(child: OnboardingPage()),
    ),
    GoRoute(
      path: '/',
      pageBuilder: (context, state) => _shellTabPage(state),
    ),
    GoRoute(
      path: '/search',
      pageBuilder: (context, state) => _shellTabPage(state),
    ),
    GoRoute(
      path: '/library',
      pageBuilder: (context, state) => _shellTabPage(state),
    ),
    GoRoute(
      path: '/downloads',
      pageBuilder: (context, state) => _shellTabPage(state),
    ),
    GoRoute(
      path: '/profile',
      pageBuilder: (context, state) => _shellTabPage(state),
    ),
    GoRoute(
      path: '/settings',
      pageBuilder: (context, state) =>
          _adaptivePage(state, const SettingsPage(), guardRoute: false),
    ),
    GoRoute(
      path: '/login',
      pageBuilder: (context, state) => CustomTransitionPage(
        key: state.pageKey,
        child: const RouteBackGuard(child: LoginWebviewPage()),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
          final fade = Tween<double>(begin: 0, end: 1)
              .chain(CurveTween(curve: Curves.easeOut))
              .animate(animation);
          return FadeTransition(
            opacity: fade,
            child: SlideTransition(
              position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
                  .chain(CurveTween(curve: Curves.easeOutCubic))
                  .animate(animation),
              child: child,
            ),
          );
        },
      ),
    ),
    GoRoute(
      path: '/achievements',
      pageBuilder: (context, state) =>
          _adaptivePage(state, const AchievementsPage()),
    ),
    GoRoute(
      path: '/history',
      pageBuilder: (context, state) =>
          _adaptivePage(state, const HistoryPage()),
    ),
    GoRoute(
      path: '/bookmarks',
      pageBuilder: (context, state) =>
          _adaptivePage(state, const BookmarksPage()),
    ),
    GoRoute(
      path: '/statistics',
      pageBuilder: (context, state) =>
          _adaptivePage(state, const StatisticsPage()),
    ),
    GoRoute(
      path: '/manga/:slugUrl',
      pageBuilder: (context, state) {
        final slugUrl = state.pathParameters['slugUrl']!;
        return _adaptivePage(state, MangaDetailsPage(slugUrl: slugUrl));
      },
    ),
    GoRoute(
      path: '/ru/manga/:slugUrl',
      redirect: (context, state) => '/manga/${state.pathParameters['slugUrl']}',
    ),
    GoRoute(
      path: '/ru/:slugUrl',
      redirect: (context, state) => '/manga/${state.pathParameters['slugUrl']}',
    ),
    GoRoute(
      path: '/read-local',
      pageBuilder: (context, state) {
        final filePath = state.uri.queryParameters['path'] ?? '';
        final pageStr = state.uri.queryParameters['page'];
        final initialPage = pageStr != null ? int.tryParse(pageStr) : null;
        return CustomTransitionPage(
          key: state.pageKey,
          child: ReaderPage(
            slugUrl: '',
            volume: '1',
            number: '1',
            localCbzPath: filePath,
            initialPageIndex: initialPage,
          ),
          transitionsBuilder: (context, animation, secondaryAnimation, child) =>
              _readerTransition(context, animation, child),
        );
      },
    ),
    GoRoute(
      path: '/read/:slugUrl/:volume/:number',
      pageBuilder: (context, state) {
        final branchIdStr = state.uri.queryParameters['branchId'];
        final branchId = branchIdStr != null ? int.tryParse(branchIdStr) : null;
        final pageStr = state.uri.queryParameters['page'];
        final initialPage = pageStr != null ? int.tryParse(pageStr) : null;
        return CustomTransitionPage(
          key: state.pageKey,
          child: ReaderPage(
            slugUrl: state.pathParameters['slugUrl']!,
            volume: state.pathParameters['volume']!,
            number: state.pathParameters['number']!,
            branchId: branchId,
            initialPageIndex: initialPage,
          ),
          transitionsBuilder: (context, animation, secondaryAnimation, child) =>
              _readerTransition(context, animation, child),
        );
      },
    ),
  ],
);

class AppShell extends StatefulWidget {
  /// Current router location. Tab selection is derived from it, so back,
  /// forward and deep links all land on the matching tab.
  final String location;

  const AppShell({super.key, required this.location});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell>
    with SingleTickerProviderStateMixin {
  static const List<String> _tabRoutes = [
    '/',
    '/search',
    '/library',
    '/downloads',
    '/profile',
  ];

  /// Tab widgets are created on first visit and then kept alive by the
  /// IndexedStack, which is what preserves scroll offsets, loaded pages and
  /// active filters across tab switches. Mounting all five up front would fire
  /// five independent network loads at startup.
  final List<Widget?> _tabs = List<Widget?>.filled(_tabRoutes.length, null);
  final List<TabReselectSignal> _reselectSignals = List.generate(
    _tabRoutes.length,
    (_) => TabReselectSignal(),
  );
  final ShellBackRegistry _shellBackRegistry = ShellBackRegistry();
  late final AnimationController _tabSwitchController;
  late final Animation<double> _tabFade;
  late final Animation<Offset> _tabSlide;

  int get _selectedIndex => _indexForLocation(widget.location);

  @override
  void initState() {
    super.initState();
    _tabSwitchController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      value: 1,
    );
    final curve = _tabSwitchController.drive(
      CurveTween(curve: Curves.easeOutCubic),
    );
    _tabFade = Tween<double>(begin: 0.72, end: 1).animate(curve);
    _tabSlide = Tween<Offset>(
      begin: const Offset(0, 0.012),
      end: Offset.zero,
    ).animate(curve);
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_indexForLocation(oldWidget.location) !=
        _indexForLocation(widget.location)) {
      if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
        _tabSwitchController.value = 1;
      } else {
        _tabSwitchController.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _tabSwitchController.dispose();
    for (final signal in _reselectSignals) {
      signal.dispose();
    }
    super.dispose();
  }

  static int _indexForLocation(String location) {
    if (location.startsWith('/search')) return 1;
    if (location.startsWith('/library')) return 2;
    if (location.startsWith('/downloads')) return 3;
    if (location.startsWith('/profile')) return 4;
    return 0;
  }

  Widget _tabFor(int index) {
    return _tabs[index] ??= switch (index) {
      1 => SearchPage(reselect: _reselectSignals[1]),
      2 => LibraryPage(reselect: _reselectSignals[2]),
      3 => DownloadsPage(reselect: _reselectSignals[3]),
      4 => ProfilePage(reselect: _reselectSignals[4]),
      _ => HomePage(reselect: _reselectSignals[0]),
    };
  }

  @override
  Widget build(BuildContext context) {
    final selectedIndex = _selectedIndex;

    if (isDesktopPlatform) {
      return _wrapShellBack(
        selectedIndex,
        DesktopShell(
          location: widget.location,
          child: _animatedTabStack(selectedIndex),
        ),
      );
    }

    final s = ShellStrings.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return _wrapShellBack(
      selectedIndex,
      Scaffold(
      body: _animatedTabStack(selectedIndex),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [context.tokens.surfaceChrome, context.tokens.surfaceDeep],
          ),
          border: Border(
            top: BorderSide(color: context.tokens.hover, width: 0.8),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.12),
              blurRadius: 24,
              offset: const Offset(0, -8),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 7, 8, 7),
            child: LayoutBuilder(
              builder: (context, constraints) {
                const tabCount = 5;
                final cellWidth = constraints.maxWidth / tabCount;
                return Stack(
                  children: [
                    // One pill slides between equal cells, so the highlight is
                    // always exactly one fifth of the bar instead of hugging the
                    // selected label.
                    AnimatedPositioned(
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutCubic,
                      left: selectedIndex * cellWidth + 4,
                      width: cellWidth - 8,
                      top: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: context.tokens.accent.withValues(alpha: 0.13),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: context.tokens.accent.withValues(alpha: 0.42),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: context.tokens.accent.withValues(alpha: 0.18),
                                blurRadius: 18,
                                spreadRadius: 1,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        _buildNavItem(
                          index: 0,
                          selectedIndex: selectedIndex,
                          label: s.home,
                          icon: Icons.home_outlined,
                          selectedIcon: Icons.home_rounded,
                          onTap: () => _navigateTo(0, '/'),
                        ),
                        _buildNavItem(
                          index: 1,
                          selectedIndex: selectedIndex,
                          label: s.catalog,
                          icon: Icons.explore_outlined,
                          selectedIcon: Icons.explore_rounded,
                          onTap: () => _navigateTo(1, '/search'),
                        ),
                        _buildNavItem(
                          index: 2,
                          selectedIndex: selectedIndex,
                          label: s.library,
                          icon: Icons.collections_bookmark_outlined,
                          selectedIcon: Icons.collections_bookmark_rounded,
                          onTap: () => _navigateTo(2, '/library'),
                        ),
                        _buildNavItem(
                          index: 3,
                          selectedIndex: selectedIndex,
                          label: s.downloads,
                          icon: Icons.download_outlined,
                          selectedIcon: Icons.download_rounded,
                          onTap: () => _navigateTo(3, '/downloads'),
                        ),
                        _buildNavItem(
                          index: 4,
                          selectedIndex: selectedIndex,
                          label: s.profile,
                          icon: Icons.person_outline_rounded,
                          selectedIcon: Icons.person_rounded,
                          onTap: () => _navigateTo(4, '/profile'),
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
    );
  }

  Widget _wrapShellBack(int selectedIndex, Widget child) {
    return ShellBackScope(
      registry: _shellBackRegistry,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_shellBackRegistry.handleBack(widget.location)) return;
          if (selectedIndex != 0) {
            context.go('/');
            return;
          }
          // Only the home tab at its very top lets the system back gesture exit.
          SystemNavigator.pop();
        },
        child: child,
      ),
    );
  }

  Widget _animatedTabStack(int selectedIndex) {
    return FadeTransition(
      opacity: _tabFade,
      child: SlideTransition(
        position: _tabSlide,
        child: _buildTabStack(selectedIndex),
      ),
    );
  }

  Widget _buildTabStack(int selectedIndex) {
    return Column(
      children: [
        const OfflineBanner(),
        Expanded(
          child: IndexedStack(
            index: selectedIndex,
            sizing: StackFit.expand,
            children: [
              for (var index = 0; index < _tabRoutes.length; index++)
                // Hidden tabs stay mounted so their state survives, but they
                // must not join the current Hero flight (duplicate cover tags
                // would throw), must not tick animations offscreen, and must
                // not share the route's PrimaryScrollController with each other.
                CoverHeroScope(
                  child: HeroMode(
                    enabled: index == selectedIndex,
                    child: TickerMode(
                      enabled: index == selectedIndex,
                      child: PrimaryScrollController.none(
                        child: (_tabs[index] != null || index == selectedIndex)
                            ? _tabFor(index)
                            : const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  void _navigateTo(int index, String route) {
    if (index == _selectedIndex) {
      _reselectSignals[index].request();
      return;
    }
    context.go(route);
  }

  Widget _buildNavItem({
    required int index,
    required int selectedIndex,
    required String label,
    required IconData icon,
    required IconData selectedIcon,
    required VoidCallback onTap,
  }) {
    final isSelected = index == selectedIndex;
    final color = isSelected ? context.tokens.textStrong : context.tokens.textMuted;

    return Expanded(
      child: Semantics(
        button: true,
        selected: isSelected,
        label: label,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedScale(
                  scale: isSelected ? 1.12 : 1.0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: Icon(
                    isSelected ? selectedIcon : icon,
                    size: 22,
                    color: color,
                  ),
                ),
                const SizedBox(height: 3),
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: color,
                    letterSpacing: -0.1,
                    height: 1.1,
                  ),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
