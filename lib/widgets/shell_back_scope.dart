import 'package:go_router/go_router.dart';
import 'package:flutter/widgets.dart';

/// Lets the active shell tab consume a back gesture before the shell falls back
/// to the home tab. Tabs register a handler that returns true when it handled
/// the press.
class ShellBackRegistry {
  final Map<String, List<bool Function()>> _handlers = {};

  void add(String route, bool Function() handler) {
    final list = _handlers.putIfAbsent(route, () => []);
    if (!list.contains(handler)) list.add(handler);
  }

  void remove(String route, bool Function() handler) {
    final list = _handlers[route];
    if (list == null) return;
    list.remove(handler);
    if (list.isEmpty) _handlers.remove(route);
  }

  bool handleBack(String location) {
    for (final entry in _handlers.entries) {
      if (!_matchesRoute(location, entry.key)) continue;
      for (final handler in List<bool Function()>.of(entry.value)) {
        if (handler()) return true;
      }
    }
    return false;
  }

  static bool _matchesRoute(String location, String route) {
    // '/' is the home tab only, not a prefix for every location.
    if (route == '/') return location == '/';
    return location == route || location.startsWith('$route/');
  }
}

class ShellBackScope extends InheritedWidget {
  const ShellBackScope({
    super.key,
    required this.registry,
    required super.child,
  });

  final ShellBackRegistry registry;

  static ShellBackRegistry? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellBackScope>()?.registry;

  @override
  bool updateShouldNotify(ShellBackScope oldWidget) =>
      registry != oldWidget.registry;
}

/// Registers [handleShellBack] with the nearest [ShellBackScope] so the page
/// keeps working when pumped outside the app shell (widget tests).
mixin ShellBackHandler<T extends StatefulWidget> on State<T> {
  ShellBackRegistry? _shellBackRegistry;
  late final bool Function() _shellBackCallback = handleShellBack;

  String get shellBackRoute;

  bool handleShellBack();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final registry = ShellBackScope.maybeOf(context);
    if (identical(registry, _shellBackRegistry)) return;
    _shellBackRegistry?.remove(shellBackRoute, _shellBackCallback);
    _shellBackRegistry = registry;
    registry?.add(shellBackRoute, _shellBackCallback);
  }

  @override
  void dispose() {
    _shellBackRegistry?.remove(shellBackRoute, _shellBackCallback);
    _shellBackRegistry = null;
    super.dispose();
  }
}

/// Prevents a top-level route from exiting the app when it is the only route
/// left (for example settings opened directly from the desktop rail).
class RouteBackGuard extends StatelessWidget {
  const RouteBackGuard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final navigator = Navigator.of(context);
        if (navigator.canPop()) {
          navigator.pop();
        } else {
          context.go('/');
        }
      },
      child: child,
    );
  }
}
