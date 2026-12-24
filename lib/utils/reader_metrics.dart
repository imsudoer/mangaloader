import 'package:flutter/widgets.dart';

const double _readerTopGap = 8;

/// Space above the first vertical page so it starts below the status bar
/// instead of under the notification shade.
double readerVerticalTopInset(EdgeInsets padding) =>
    padding.top > 0 ? padding.top + _readerTopGap : 0;

/// Content offsets of every vertical page, including the top inset spacer.
List<double> computeReaderPageStarts({
  required List<double> extents,
  required double topInset,
}) {
  final starts = List<double>.filled(extents.length, 0);
  var offset = topInset;
  for (var i = 0; i < extents.length; i++) {
    starts[i] = offset;
    offset += extents[i];
  }
  return starts;
}

/// Scroll offset that places the page at the safe content top. Page zero keeps
/// the top inset visible; later pages leave a sliver of the previous page above.
double readerPageOffset({
  required List<double> starts,
  required double topInset,
  required int index,
}) {
  if (starts.isEmpty) return 0;
  final safeIndex = index.clamp(0, starts.length - 1);
  return (starts[safeIndex] - topInset).clamp(0.0, double.infinity);
}
