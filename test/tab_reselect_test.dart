import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/utils/tab_reselect.dart';

void main() {
  testWidgets('reselect scrolls up first and refreshes when already at top',
      (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var refreshes = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView.builder(
            controller: controller,
            itemCount: 40,
            itemBuilder: (context, index) => SizedBox(
              height: 60,
              child: Text('item $index'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.jumpTo(600);
    await tester.pump();

    final scrollToTop = reselectOrRefresh(controller, () async => refreshes++);
    await tester.pumpAndSettle();
    await scrollToTop;
    expect(controller.offset, 0);
    expect(refreshes, 0);

    await reselectOrRefresh(controller, () async => refreshes++);
    expect(refreshes, 1);
  });

  testWidgets('reselect refreshes when the list is not attached yet',
      (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var refreshes = 0;

    await reselectOrRefresh(controller, () async => refreshes++);
    expect(refreshes, 1);
  });

  testWidgets('back scroll helper scrolls only when the list is scrolled',
      (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView.builder(
            controller: controller,
            itemCount: 40,
            itemBuilder: (context, index) => SizedBox(
              height: 60,
              child: Text('item $index'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(scrollToTopIfNeeded(controller), isFalse);
    controller.jumpTo(600);
    await tester.pump();
    expect(scrollToTopIfNeeded(controller), isTrue);
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
    expect(scrollToTopIfNeeded(controller), isFalse);
  });
}
