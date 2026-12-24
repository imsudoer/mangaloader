import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mangaloader/l10n/strings/library_strings.dart';
import 'package:mangaloader/theme/app_tokens.dart';

class MangaLibSyncProgress {
  const MangaLibSyncProgress({
    required this.current,
    required this.total,
    required this.label,
  });

  final int current;
  final int total;
  final String label;
}

class MangaLibSyncDialog extends StatelessWidget {
  const MangaLibSyncDialog({
    super.key,
    required this.progress,
    required this.isRu,
    required this.onCancel,
  });

  final ValueListenable<MangaLibSyncProgress> progress;
  final bool isRu;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final s = LibraryStrings(isRu);
    return AlertDialog(
      backgroundColor: context.tokens.surfaceCard,
      title: Text(s.syncWithMangalib),
      content: ValueListenableBuilder<MangaLibSyncProgress>(
        valueListenable: progress,
        builder: (context, value, _) {
          final fraction = value.total > 0 ? value.current / value.total : null;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(value: fraction),
              const SizedBox(height: 14),
              Text(s.syncStage('${value.current}', '${value.total}', value.label)),
            ],
          );
        },
      ),
      actions: [
        TextButton(
          onPressed: onCancel,
          child: Text(s.cancel),
        ),
      ],
    );
  }
}
