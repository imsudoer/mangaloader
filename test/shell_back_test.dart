import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/widgets/shell_back_scope.dart';

void main() {
  test('back handler only runs for its own tab route', () {
    final registry = ShellBackRegistry();
    var handled = 0;
    bool handler() {
      handled++;
      return true;
    }

    registry.add('/library', handler);

    expect(registry.handleBack('/'), isFalse);
    expect(registry.handleBack('/search'), isFalse);
    expect(handled, 0);

    expect(registry.handleBack('/library'), isTrue);
    expect(handled, 1);

    registry.remove('/library', handler);
    expect(registry.handleBack('/library'), isFalse);
  });

  test('unhandled tab back falls through to the shell', () {
    final registry = ShellBackRegistry();
    registry.add('/library', () => false);
    expect(registry.handleBack('/library'), isFalse);
  });

  test('home route does not handle back on other tabs', () {
    final registry = ShellBackRegistry();
    var homeHandled = 0;
    registry.add('/', () {
      homeHandled++;
      return true;
    });

    expect(registry.handleBack('/search'), isFalse);
    expect(registry.handleBack('/library'), isFalse);
    expect(registry.handleBack('/settings'), isFalse);
    expect(homeHandled, 0);

    expect(registry.handleBack('/'), isTrue);
    expect(homeHandled, 1);
  });

  testWidgets('route back guard pops a pushed page and returns home at root',
      (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('home')),
        ),
        GoRoute(
          path: '/next',
          builder: (_, __) => const RouteBackGuard(
            child: Scaffold(body: Text('next')),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    expect(find.text('home'), findsOneWidget);

    router.push('/next');
    await tester.pumpAndSettle();
    expect(find.text('next'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);

    router.go('/next');
    await tester.pumpAndSettle();
    expect(find.text('next'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
  });
}
