import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/widgets/shell_back_scope.dart';

class _TestShell extends StatefulWidget {
  const _TestShell({required this.location});

  final String location;

  @override
  State<_TestShell> createState() => _TestShellState();
}

class _TestShellState extends State<_TestShell> {
  int taps = 0;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (widget.location != '/') context.go('/');
      },
      child: Scaffold(
        body: Column(
          children: [
            Text('shell:${widget.location}:$taps'),
            TextButton(
              onPressed: () => setState(() => taps++),
              child: const Text('increment'),
            ),
          ],
        ),
      ),
    );
  }
}

Page<void> _testShellPage(GoRouterState state) => NoTransitionPage<void>(
      key: const ValueKey('test-shell'),
      child: _TestShell(location: state.uri.path),
    );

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

  testWidgets('tab routes share one shell and back never exits the app',
      (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', pageBuilder: (_, state) => _testShellPage(state)),
        GoRoute(
          path: '/profile',
          pageBuilder: (_, state) => _testShellPage(state),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));

    await tester.tap(find.text('increment'));
    await tester.pump();
    expect(find.text('shell:/:1'), findsOneWidget);

    router.go('/profile');
    await tester.pumpAndSettle();
    expect(find.text('shell:/profile:1'), findsOneWidget);

    // Back from another tab returns home and preserves the shell state.
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('shell:/:1'), findsOneWidget);

    // Back closes a modal above the shell without touching the tab.
    router.go('/profile');
    await tester.pumpAndSettle();
    showModalBottomSheet<void>(
      context: tester.element(find.text('shell:/profile:1')),
      builder: (_) => const Text('sheet'),
    );
    await tester.pumpAndSettle();
    expect(find.text('sheet'), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('sheet'), findsNothing);
    expect(find.text('shell:/profile:1'), findsOneWidget);
  });
}
