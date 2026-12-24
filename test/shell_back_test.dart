import 'package:flutter_test/flutter_test.dart';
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
}
