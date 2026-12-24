import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/src/rust/api/cbz_export.dart' as rust_cbz;
import 'package:mangaloader/widgets/reader_tiled_page.dart';

void main() {
  testWidgets('tall page tiles keep their source height proportions',
      (tester) async {
    final png = Uint8List.fromList(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    ));
    final slices = rust_cbz.CbzPageSlices(
      width: 100,
      height: 400,
      slices: [
        rust_cbz.CbzPageSlice(bytes: png, height: 100),
        rust_cbz.CbzPageSlice(bytes: png, height: 300),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ClipRect(
              child: SizedBox(
                width: 360,
                height: 800,
                child: ReaderTiledPage(
                  slices: slices,
                  width: 360,
                  aspect: 100 / 400,
                  cacheWidth: 1080,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(Image), findsNWidgets(2));
    final flex = tester
        .widgetList<Expanded>(find.byType(Expanded))
        .map((widget) => widget.flex)
        .toList();
    expect(flex, [100, 300]);
  });
}
