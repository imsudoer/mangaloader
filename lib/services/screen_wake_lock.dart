import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Keeps the platform screen wake lock on while at least one reader asks for it.
///
/// Chapter changes go through pushReplacement, so the incoming reader acquires
/// the lock in initState before the outgoing one releases it in dispose. A
/// shared counter keeps the outgoing release from cancelling it.
class ScreenWakeLock {
  ScreenWakeLock._();

  static int _holders = 0;
  static bool _applied = false;

  static void acquire() {
    _holders++;
    _sync();
  }

  static void release() {
    if (_holders == 0) return;
    _holders--;
    _sync();
  }

  static void _sync() {
    final enable = _holders > 0;
    if (enable == _applied) return;
    _applied = enable;
    final Future<void> task =
        enable ? WakelockPlus.enable() : WakelockPlus.disable();
    task.catchError((Object error) {
      debugPrint('Screen wake lock unavailable: $error');
    });
  }
}
