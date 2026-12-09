import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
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
import 'pages/achievements_page.dart';
import 'pages/statistics_page.dart';
import 'pages/history_page.dart';
import 'widgets/offline_banner.dart';
import 'widgets/manga_card.dart' show CoverHeroScope;
import 'l10n/strings/shell_strings.dart';
import 'providers/settings_provider.dart';

import 'services/streak_notification_service.dart';
import 'services/chapter_tracker_service.dart';
import 'services/download_queue_service.dart';
import 'services/achievement_events.dart';
import 'services/notification_navigation.dart';
import 'services/window_state_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();

  // Initialize database first: the saved window geometry lives in the settings table.
  final appDir = await getApplicationDocumentsDirectory();
  await rust_storage.initDatabase(appDir: appDir.path);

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
  await StreakNotificationService.scheduleDailyStreakReminder();

  // Initialize Background Sync (Workmanager on Android)
  await ChapterTrackerService.initBackgroundWork();

  NotificationNavigation.attachRouter(_router);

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

class _MangaLoaderAppState extends ConsumerState<MangaLoaderApp> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await loadPersistentSettings(ref);
      final events = AchievementEvents.instance;
      await events.ensureLoaded();
      events.increment('app_opens');
      events.addToSet('app_days', achievementDayKey(DateTime.now()));
      // Re-schedule with the language the user actually configured; the early call in
      // main() runs before preferences are read from the database.
      await StreakNotificationService.scheduleDailyStreakReminder(
        isRu: ref.read(localeProvider)?.languageCode != 'en',
      );
      // Resume downloads that were interrupted by the previous app shutdown.
      await DownloadQueueService.instance.restoreAndResume(ref);
      ChapterTrackerService.checkLibraryUpdates(ref);
      ChapterTrackerService.startForegroundPeriodicTracking(ref);
    });
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);
    final isAmoled = ref.watch(amoledModeProvider);
    final locale = ref.watch(localeProvider);

    return DynamicColorBuilder(
      builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
        final ColorScheme lightColorScheme = isDesktopPlatform
            ? AppTheme.lightTheme.colorScheme
            : (lightDynamic ?? AppTheme.lightTheme.colorScheme);
        final ColorScheme darkColorScheme = isAmoled
            ? AppTheme.amoledTheme.colorScheme
            : (isDesktopPlatform
                ? AppTheme.darkTheme.colorScheme
                : (darkDynamic ?? AppTheme.darkTheme.colorScheme));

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
}) {
  if (isDesktopPlatform) {
    return NoTransitionPage<void>(
      key: state.pageKey,
      child: DesktopShell(location: state.uri.path, child: child),
    );
  }
  return CustomTransitionPage<void>(
    key: state.pageKey,
    child: child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      return SlideTransition(
        position: Tween<Offset>(begin: begin, end: Offset.zero)
            .chain(CurveTween(curve: Curves.easeOutCubic))
            .animate(animation),
        child: child,
      );
    },
  );
}

final _router = GoRouter(
  restorationScopeId: 'manga-loader-router',
  routes: [
    ShellRoute(
      builder: (context, state, child) => AppShell(location: state.uri.path),
      routes: [
        GoRoute(
          path: '/',
          pageBuilder: (context, state) => const NoTransitionPage(child: HomePage()),
        ),
        GoRoute(
          path: '/search',
          pageBuilder: (context, state) => const NoTransitionPage(child: SearchPage()),
        ),
        GoRoute(
          path: '/library',
          pageBuilder: (context, state) => const NoTransitionPage(child: LibraryPage()),
        ),
        GoRoute(
          path: '/downloads',
          pageBuilder: (context, state) => const NoTransitionPage(child: DownloadsPage()),
        ),
        GoRoute(
          path: '/profile',
          pageBuilder: (context, state) => const NoTransitionPage(child: ProfilePage()),
        ),
      ],
    ),
    GoRoute(
      path: '/settings',
      pageBuilder: (context, state) =>
          _adaptivePage(state, const SettingsPage()),
    ),
    GoRoute(
      path: '/login',
      pageBuilder: (context, state) => CustomTransitionPage(
        key: state.pageKey,
        child: const LoginWebviewPage(),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return SlideTransition(
            position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
                .chain(CurveTween(curve: Curves.easeOutCubic))
                .animate(animation),
            child: child,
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
        return CustomTransitionPage(
          key: state.pageKey,
          child: ReaderPage(
            slugUrl: '',
            volume: '1',
            number: '1',
            localCbzPath: filePath,
          ),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            return FadeTransition(opacity: animation, child: child);
          },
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
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            return FadeTransition(opacity: animation, child: child);
          },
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

class _AppShellState extends State<AppShell> {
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

  int get _selectedIndex => _indexForLocation(widget.location);

  static int _indexForLocation(String location) {
    if (location.startsWith('/search')) return 1;
    if (location.startsWith('/library')) return 2;
    if (location.startsWith('/downloads')) return 3;
    if (location.startsWith('/profile')) return 4;
    return 0;
  }

  Widget _tabFor(int index) {
    return _tabs[index] ??= switch (index) {
      1 => const SearchPage(),
      2 => const LibraryPage(),
      3 => const DownloadsPage(),
      4 => const ProfilePage(),
      _ => const HomePage(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final selectedIndex = _selectedIndex;

    if (isDesktopPlatform) {
      return DesktopShell(
        location: widget.location,
        child: _buildTabStack(selectedIndex),
      );
    }

    final s = ShellStrings.of(context);

    return Scaffold(
      body: _buildTabStack(selectedIndex),
      bottomNavigationBar: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: (index) => _navigateTo(index, _tabRoutes[index]),
        animationDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 160),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.home_outlined),
            selectedIcon: const Icon(Icons.home_rounded),
            label: s.home,
          ),
          NavigationDestination(
            icon: const Icon(Icons.explore_outlined),
            selectedIcon: const Icon(Icons.explore_rounded),
            label: s.catalog,
          ),
          NavigationDestination(
            icon: const Icon(Icons.collections_bookmark_outlined),
            selectedIcon: const Icon(Icons.collections_bookmark_rounded),
            label: s.library,
          ),
          NavigationDestination(
            icon: const Icon(Icons.download_outlined),
            selectedIcon: const Icon(Icons.download_rounded),
            label: s.downloads,
          ),
          NavigationDestination(
            icon: const Icon(Icons.person_outline_rounded),
            selectedIcon: const Icon(Icons.person_rounded),
            label: s.profile,
          ),
        ],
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
                // would throw) and must not tick animations offscreen.
                CoverHeroScope(
                  child: HeroMode(
                    enabled: index == selectedIndex,
                    child: TickerMode(
                      enabled: index == selectedIndex,
                      child: (_tabs[index] != null || index == selectedIndex)
                          ? _tabFor(index)
                          : const SizedBox.shrink(),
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
    if (index == _selectedIndex) return;
    context.go(route);
  }
}
