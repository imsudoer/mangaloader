import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/theme/app_theme.dart';
import 'package:mangaloader/widgets/mangalib_sync_dialog.dart';

void main() {
  testWidgets('sync dialog updates stage progress and reports cancel',
      (tester) async {
    final progress = ValueNotifier<MangaLibSyncProgress>(
      const MangaLibSyncProgress(current: 1, total: 6, label: 'Читаю'),
    );
    addTearDown(progress.dispose);
    var cancelled = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: MangaLibSyncDialog(
            progress: progress,
            isRu: true,
            onCancel: () => cancelled = true,
          ),
        ),
      ),
    );
    expect(find.text('Синхронизация: Читаю (1/6)'), findsOneWidget);

    progress.value = const MangaLibSyncProgress(
      current: 3,
      total: 6,
      label: 'Прочитано',
    );
    await tester.pump();
    expect(find.text('Синхронизация: Прочитано (3/6)'), findsOneWidget);

    await tester.tap(find.text('Отмена'));
    expect(cancelled, isTrue);
  });
}
