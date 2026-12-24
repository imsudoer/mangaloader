import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/utils/reader_metrics.dart';

void main() {
  test('status bar plus gap becomes the top inset', () {
    expect(readerVerticalTopInset(const EdgeInsets.only(top: 28)), 36);
    expect(readerVerticalTopInset(EdgeInsets.zero), 0);
  });

  test('page starts and offsets account for the top inset', () {
    final starts = computeReaderPageStarts(
      extents: const [100, 200, 300],
      topInset: 36,
    );
    expect(starts, [36, 136, 336]);

    expect(readerPageOffset(starts: starts, topInset: 36, index: 0), 0);
    expect(readerPageOffset(starts: starts, topInset: 36, index: 1), 100);
    expect(readerPageOffset(starts: starts, topInset: 36, index: 2), 300);
  });
}
