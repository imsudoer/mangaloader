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
      if (!location.startsWith(entry.key)) continue;
      for (final handler in List<bool Function()>.of(entry.value)) {
        if (handler()) return true;
      }
    }
    return false;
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
