import 'package:flutter/material.dart';
import 'package:mangaloader/src/rust/api/cbz_export.dart' as rust_cbz;

/// Displays a downloaded page that was split into vertical strips to stay under
/// mobile GPU texture limits. Strips keep the source proportions, so the page
/// reads at full width instead of being scaled down as a single tall bitmap.
class ReaderTiledPage extends StatelessWidget {
  const ReaderTiledPage({
    super.key,
    required this.slices,
    required this.width,
    required this.aspect,
    required this.cacheWidth,
  });

  final rust_cbz.CbzPageSlices slices;
  final double width;
  final double aspect;
  final int cacheWidth;

  @override
  Widget build(BuildContext context) {
    return OverflowBox(
      alignment: Alignment.topCenter,
      minWidth: 0,
      maxWidth: double.infinity,
      minHeight: 0,
      maxHeight: double.infinity,
      child: SizedBox(
        width: width,
        height: width / aspect,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final tile in slices.slices)
              Expanded(
                flex: tile.height > 0 ? tile.height : 1,
                child: Image(
                  image: ResizeImage.resizeIfNeeded(
                    cacheWidth,
                    null,
                    MemoryImage(tile.bytes),
                  ),
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.high,
                  gaplessPlayback: true,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
