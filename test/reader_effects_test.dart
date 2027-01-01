import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/widgets/reader_parallax_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
          axis: ReaderParallaxAxis.vertical,
        ),
      ),
    );
    expect(find.text('fallback'), findsOneWidget);
  });

  test('reader prefs round-trip parallax, seamless feed and coloring settings', () {
    const prefs = ReaderPrefs(
      seamlessChapters: false,
      parallax: true,
      colorMode: 'code',
      colorIntensity: 0.65,
    );
    final restored = ReaderPrefs.fromJson(prefs.toJson());
    expect(restored.seamlessChapters, isFalse);
    expect(restored.parallax, isTrue);
    expect(restored.colorMode, 'code');
    expect(restored.colorIntensity, closeTo(0.65, 0.001));

    const defaults = ReaderPrefs();
    final defaultRestored = ReaderPrefs.fromJson(defaults.toJson());
    expect(defaultRestored.seamlessChapters, isTrue);
    expect(defaultRestored.parallax, isFalse);
    expect(defaultRestored.colorMode, 'off');
    expect(defaultRestored.colorIntensity, closeTo(0.85, 0.001));

    final legacy = ReaderPrefs.fromJson(const {
      'atmosphere': 'snow',
      'atmosphereIntensity': 0.9,
      'autoNextChapter': false,
    });
    expect(legacy.seamlessChapters, isTrue);
    expect(legacy.colorMode, 'off');
  });

  test('parallax fragment shader asset compiles with axis uniform', () async {
    final program = await ui.FragmentProgram.fromAsset('shaders/parallax.frag');
    final shader = program.fragmentShader();
    expect(shader, isNotNull);
    shader.dispose();
  });
}
