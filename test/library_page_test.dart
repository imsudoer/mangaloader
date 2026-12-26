import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/pages/library_page.dart';
import 'package:mangaloader/providers/continue_reading_provider.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/theme/app_theme.dart';
import 'package:mangaloader/utils/tab_reselect.dart';

class FakeViewModeNotifier extends LibraryViewModeNotifier {
  FakeViewModeNotifier(this.initial) {
    state = initial;
  }

  final LibraryViewMode initial;

  @override
  void setMode(LibraryViewMode mode, {bool persist = true}) {
    state = mode;
  }
}

class FakeLibraryNotifier extends LibraryNotifier {
  FakeLibraryNotifier(this.entries, {bool initialError = false}) : super() {
    state = initialError
        ? AsyncValue.error('storage unavailable', StackTrace.current)
        : AsyncValue.data(entries);
  }

  final List<LibraryEntry> entries;
  int loadAllCalls = 0;

  @override
  Future<void> loadAll() async {
    loadAllCalls++;
    state = AsyncValue.data(entries);
  }
}

LibraryEntry entry(
  int id, {
  String? rusName,
  ListType type = ListType.reading,
  String? lastReadChapter,
}) =>
    LibraryEntry(
      mangaId: id,
      slugUrl: 'slug-$id',
      name: 'Name $id',
      rusName: rusName ?? 'Название $id',
      coverUrl: 'https://example.com/$id.jpg',
      listType: type,
      addedAt: '2026-01-01',
      unreadCount: 0,
      ratingAverage: '7.0',
      totalChapters: 10,
      readChapters: 5,
      lastReadChapter: lastReadChapter,
      lastReadVolume: lastReadChapter == null ? null : '1',
    );

ContinueReadingItem continueItem(int id) => ContinueReadingItem(
      mangaId: id,
      slugUrl: 'slug-$id',
      name: 'Name $id',
      rusName: 'Название $id',
      coverUrl: 'https://example.com/$id.jpg',
      lastReadVolume: '1',
      lastReadChapter: '2',
      lastReadAt: '2026-01-01',
      totalChapters: 10,
      readChapters: 2,
      unreadCount: 8,
      hasNewChapters: false,
      newChaptersCount: 0,
    );

Widget wrapLibrary({
  required FakeLibraryNotifier notifier,
  TabReselectSignal? reselect,
  Widget? sibling,
  List<ContinueReadingItem> continueItems = const [],
  LibraryViewMode viewMode = LibraryViewMode.grid3,
}) {
  final child = Column(
    children: [
      if (sibling != null) SizedBox(height: 1, child: sibling),
      Expanded(child: LibraryPage(reselect: reselect)),
    ],
  );
  return ProviderScope(
    overrides: [
      libraryProvider.overrideWith((ref) => notifier),
      libraryTagsProvider.overrideWith((ref) async => LibraryTagIndex.empty),
      libraryUpdateMarksProvider
          .overrideWith((ref) async => <int, MangaUpdateMark>{}),
      downloadedMangaIdsProvider.overrideWith((ref) async => <int>{}),
      continueReadingProvider.overrideWith((ref) async => continueItems),
      libraryViewModeProvider.overrideWith((ref) => FakeViewModeNotifier(viewMode)),
    ],
    child: MaterialApp(
      theme: AppTheme.darkTheme,
      locale: const Locale('ru'),
      supportedLocales: const [Locale('ru'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: child),
    ),
  );
}

Future<void> pumpMobile(
  WidgetTester tester, {
  required FakeLibraryNotifier notifier,
  TabReselectSignal? reselect,
  Widget? sibling,
  List<ContinueReadingItem> continueItems = const [],
  LibraryViewMode viewMode = LibraryViewMode.grid3,
  Size size = const Size(1080, 2392),
}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    wrapLibrary(
      notifier: notifier,
      reselect: reselect,
      sibling: sibling,
      continueItems: continueItems,
      viewMode: viewMode,
    ),
  );
  await tester.pumpAndSettle();
}

int gridColumns(WidgetTester tester) {
  final grid = tester.widget<GridView>(find.byType(GridView));
  final delegate =
      grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
  return delegate.crossAxisCount;
}

void main() {
  testWidgets('library header fits a narrow phone without overflow',
      (tester) async {
    final notifier = FakeLibraryNotifier([entry(1), entry(2)]);
    await pumpMobile(
      tester,
      notifier: notifier,
      size: const Size(960, 1920),
    );
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.search_rounded), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('switching all and reading keeps the list with a sibling scroll',
      (tester) async {
    final notifier = FakeLibraryNotifier(List.generate(10, (i) => entry(i + 1)));
    await pumpMobile(
      tester,
      notifier: notifier,
      sibling: ListView(children: const [SizedBox(height: 100)]),
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Читаю (10)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(GridView), findsOneWidget);

    await tester.ensureVisible(find.text('Все (10)'));
    await tester.tap(find.text('Все (10)'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(GridView), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('reselect scrolls to top first and refreshes at the top',
      (tester) async {
    final notifier =
        FakeLibraryNotifier(List.generate(40, (i) => entry(i + 1)));
    final reselect = TabReselectSignal();
    addTearDown(reselect.dispose);
    await pumpMobile(tester, notifier: notifier, reselect: reselect);

    final controller = tester.widget<GridView>(find.byType(GridView)).controller!;
    await tester.drag(find.byType(GridView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));

    reselect.request();
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
    expect(notifier.loadAllCalls, 0);

    reselect.request();
    await tester.pumpAndSettle();
    expect(notifier.loadAllCalls, 1);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('search waits for debounce before filtering', (tester) async {
    final notifier = FakeLibraryNotifier([
      entry(1, rusName: 'Альфа'),
      entry(2, rusName: 'Бета'),
      entry(3, rusName: 'Гамма'),
      entry(4, rusName: 'Дельта'),
      entry(5, rusName: 'Омега'),
    ]);
    await pumpMobile(tester, notifier: notifier);

    await tester.tap(find.byTooltip('Поиск'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Омега');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Альфа'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('Альфа'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(GridView),
        matching: find.text('Омега'),
      ),
      findsOneWidget,
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('reading is the default first tab and all is last',
      (tester) async {
    final notifier = FakeLibraryNotifier([
      entry(1, rusName: 'Читаю сейчас'),
      entry(2, rusName: 'В планах', type: ListType.planToRead),
    ]);
    await pumpMobile(tester, notifier: notifier);

    expect(find.text('Читаю сейчас'), findsOneWidget);
    expect(find.text('В планах'), findsNothing);

    final labels = tester
        .widgetList<Tab>(find.byType(Tab))
        .map((tab) => tester
            .widget<Text>(
              find.descendant(
                of: find.byWidget(tab),
                matching: find.byType(Text),
              ),
            )
            .data)
        .toList();
    expect(labels.first, startsWith('Читаю'));
    expect(labels.last, startsWith('Все'));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('load error offers a localized retry action', (tester) async {
    final notifier = FakeLibraryNotifier(
      [entry(1, rusName: 'Альфа')],
      initialError: true,
    );
    await pumpMobile(tester, notifier: notifier);
    expect(find.text('Не удалось загрузить библиотеку'), findsOneWidget);

    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(find.text('Альфа'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('view customizer switches between 3, 2, 4 column grids and list',
      (tester) async {
    final notifier = FakeLibraryNotifier([
      entry(1, rusName: 'Альфа'),
      entry(2, rusName: 'Бета'),
      entry(3, rusName: 'Гамма'),
    ]);
    await pumpMobile(
      tester,
      notifier: notifier,
      size: const Size(960, 1920),
    );
    expect(gridColumns(tester), greaterThanOrEqualTo(2));

    await tester.tap(find.byTooltip('Настроить вид'));
    await tester.pumpAndSettle();
    expect(find.text('Вид библиотеки'), findsOneWidget);

    await tester.tap(find.text('Сетка 2'));
    await tester.pumpAndSettle();
    expect(gridColumns(tester), 2);

    await tester.tap(find.text('Сетка 4'));
    await tester.pumpAndSettle();
    expect(gridColumns(tester), 4);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Список'));
    await tester.pumpAndSettle();
    expect(find.byType(GridView), findsNothing);
    expect(find.byType(ListView), findsWidgets);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('glow marks continue-reading titles and menu hides remove item',
      (tester) async {
    final notifier = FakeLibraryNotifier([
      entry(1, rusName: 'Читаемая', lastReadChapter: '2'),
      entry(2, rusName: 'Без прогресса'),
    ]);
    await pumpMobile(
      tester,
      notifier: notifier,
      continueItems: [continueItem(1)],
      size: const Size(960, 1920),
    );
    expect(tester.takeException(), isNull);

    final activeGlow = tester.widget<AnimatedOpacity>(
      find.descendant(
        of: find.byKey(const ValueKey('continue-glow-1')),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    final inactiveGlow = tester.widget<AnimatedOpacity>(
      find.descendant(
        of: find.byKey(const ValueKey('continue-glow-2')),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(activeGlow.opacity, 1);
    expect(inactiveGlow.opacity, 0);

    final cardMenus = find.descendant(
      of: find.byType(GridView),
      matching: find.byTooltip('Действия'),
    );
    await tester.tap(cardMenus.first);
    await tester.pumpAndSettle();
    expect(find.text('Убрать из «Продолжить чтение»'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('menu hides remove-from-continue for titles outside it',
      (tester) async {
    final notifier = FakeLibraryNotifier([
      entry(1, rusName: 'Просто в библиотеке', lastReadChapter: '3'),
      entry(2, rusName: 'Читаемая', lastReadChapter: '2'),
    ]);
    await pumpMobile(
      tester,
      notifier: notifier,
      continueItems: [continueItem(2)],
      size: const Size(960, 1920),
    );

    final cardMenus = find.descendant(
      of: find.byType(GridView),
      matching: find.byTooltip('Действия'),
    );
    await tester.tap(cardMenus.first);
    await tester.pumpAndSettle();
    expect(find.text('Убрать из «Продолжить чтение»'), findsNothing);
    expect(find.text('Убрать из библиотеки'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
