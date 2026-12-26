import 'package:flutter/material.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/l10n/strings/download_button_strings.dart';

class DownloadButton extends StatefulWidget {
  /// 0.0 to 1.0 for an active download, -1 for idle, -2 for waiting.
  final double progress;

  /// The last attempt failed; tapping retries instead of restarting silently.
  final bool failed;

  final VoidCallback onPressed;

  const DownloadButton({
    super.key,
    required this.progress,
    required this.onPressed,
    this.failed = false,
  });

  @override
  State<DownloadButton> createState() => _DownloadButtonState();
}

class _DownloadButtonState extends State<DownloadButton> {
  @override
  Widget build(BuildContext context) {
    final s = DownloadButtonStrings.of(context);
    final isIdle = widget.progress == -1;
    final isWaiting = widget.progress == -2;
    final isComplete = widget.progress >= 1.0 && !widget.failed;
    final isDownloading = !widget.failed && !isIdle && !isWaiting && !isComplete;

    // Palette: ["#353535", "#ffffff", "#d2d7df", "#bdbbb0", "#8a897c"]
    Color bgColor;
    Color fgColor;
    Border? border;
    Color barColor;

    if (widget.failed) {
      bgColor = const Color(0xFF352424);
      fgColor = const Color(0xFFF2B8B5);
      border = Border.all(color: const Color(0xFFB3261E), width: 1);
      barColor = const Color(0xFFB3261E);
    } else if (isComplete) {
      bgColor = context.tokens.accent;
      fgColor = context.tokens.onAccent;
      border = null;
      barColor = context.tokens.accent;
    } else if (isIdle) {
      bgColor = context.tokens.border;
      fgColor = context.tokens.textPrimary;
      border = Border.all(color: context.tokens.accent.withValues(alpha: 0.5), width: 1);
      barColor = context.tokens.accent;
    } else {
      bgColor = context.tokens.surfaceRaised;
      fgColor = context.tokens.textPrimary;
      border = Border.all(color: context.tokens.textSecondary, width: 1);
      barColor = context.tokens.accent;
    }

    final label = widget.failed
        ? (s.retry)
        : isComplete
            ? 'CBZ'
            : isWaiting
                ? (s.waiting)
                : isIdle
                    ? (s.download)
                    : '${(widget.progress * 100).toInt()}%';

    final icon = widget.failed
        ? Icons.sync_problem_rounded
        : isComplete
            ? Icons.check_circle_outline_rounded
            : (isDownloading || isWaiting)
                ? Icons.close_rounded
                : Icons.file_download_outlined;

    return Tooltip(
      message: (isDownloading || isWaiting) ? s.cancel : s.download,
      child: InkWell(
      onTap: widget.onPressed,
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        height: 38,
        width: 105,
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(10),
          border: border,
        ),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return Stack(
              alignment: Alignment.center,
              children: [
                if (isDownloading)
                  Positioned(
                    left: 0, top: 0, bottom: 0,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      width: constraints.maxWidth * widget.progress.clamp(0.0, 1.0),
                      color: barColor.withValues(alpha: 0.6),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, size: 18, color: fgColor),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          label,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: fgColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
      ),
    );
  }
}