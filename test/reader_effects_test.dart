import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/widgets/reader_atmosphere_overlay.dart';
import 'package:mangaloader/widgets/reader_parallax_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('atmosphere overlay paints particles for every effect', (tester) async {
    for (final effect in ReaderAtmosphere.values.where((e) => e != ReaderAtmosphere.off)) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 360,
            height: 640,
            child: ReaderAtmosphereOverlay(
              atmosphere: effect,
              intensity: 0.8,
            ),
          ),
        ),
      );
      expect(
        find.byKey(ValueKey('atmosphere-paint-${effect.name}')),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull, reason: 'effect ${effect.name}');
    }
  });

  testWidgets('atmosphere overlay hides when off or inactive', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 360,
          height: 640,
          child: ReaderAtmosphereOverlay(
            atmosphere: ReaderAtmosphere.off,
            active: true,
          ),
        ),
      ),
    );
    expect(find.byType(CustomPaint), findsNothing);

    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 360,
          height: 640,
          child: ReaderAtmosphereOverlay(
            atmosphere: ReaderAtmosphere.rain,
            active: false,
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('atmosphere-paint-rain')), findsNothing);
  });

  testWidgets('parallax page falls back while no page data is ready', (tester) async {
    final position = ValueNotifier<double>(0);
    addTearDown(position.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ReaderParallaxPage(
          cacheKey: 'test-page',
          fallback: const SizedBox(width: 120, height: 200, child: Text('fallback')),
          fit: BoxFit.contain,
          pagePosition: position,
          pageIndex: 0,
        ),
      ),
    );
    expect(find.text('fallback'), findsOneWidget);
  });

  test('reader prefs round-trip atmosphere and parallax settings', () {
    const prefs = ReaderPrefs(
      atmosphere: 'snow',
      atmosphereIntensity: 0.85,
      parallax: true,
    );
    final restored = ReaderPrefs.fromJson(prefs.toJson());
    expect(restored.atmosphere, 'snow');
    expect(restored.atmosphereIntensity, 0.85);
    expect(restored.parallax, isTrue);

    const defaults = ReaderPrefs();
    final defaultRestored = ReaderPrefs.fromJson(defaults.toJson());
    expect(defaultRestored.atmosphere, 'off');
    expect(defaultRestored.parallax, isFalse);
    expect(defaultRestored.atmosphereIntensity, closeTo(0.6, 0.001));
  });

  test('parallax fragment shader asset compiles', () async {
    final program = await ui.FragmentProgram.fromAsset('shaders/parallax.frag');
    final shader = program.fragmentShader();
    expect(shader, isNotNull);
    shader.dispose();
  });
}
