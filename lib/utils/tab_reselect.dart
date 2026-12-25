import 'dart:async';

import 'package:flutter/widgets.dart';

/// Re-selection signal for a shell tab. The active page listens to it and
/// scrolls its current list to the top, refreshing when already there.
class TabReselectSignal extends ChangeNotifier {
  void request() => notifyListeners();
}

/// Scrolls [controller] to the top when it is scrolled; otherwise runs
/// [refresh]. Pages may pass controllers of their active list only.
/// Scrolls [controller] to the top when it is scrolled away from the start.
/// Returns true when a scroll animation was started.
bool scrollToTopIfNeeded(ScrollController? controller) {
  if (controller == null || !controller.hasClients) return false;
  if (controller.offset <= 0.5) return false;
  unawaited(
    controller.animateTo(
      0,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    ),
  );
  return true;
}

Future<void> reselectOrRefresh(
  ScrollController? controller,
  Future<void> Function() refresh,
) async {
  if (controller != null && controller.hasClients) {
    final positions = controller.positions;
    if (positions.length == 1) {
      final position = positions.single;
      if (position.pixels > 0.5) {
        await controller.animateTo(
          0,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
        return;
      }
    }
  }
  await refresh();
}
