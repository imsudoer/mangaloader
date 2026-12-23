import 'package:flutter/material.dart';
import 'package:mangaloader/theme/app_tokens.dart';

/// Shared empty state: a single clear meaning, an optional explanation and one
/// primary action, so an empty screen always offers the next step.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.actionIcon = Icons.arrow_forward_rounded,
    this.secondaryLabel,
    this.onSecondary,
    this.secondaryIcon,
    this.hint,
  });

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData actionIcon;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;
  final IconData? secondaryIcon;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final hasPrimary = actionLabel != null && onAction != null;
    final hasSecondary = secondaryLabel != null && onSecondary != null;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: tokens.accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: tokens.accent.withValues(alpha: 0.28),
                  ),
                ),
                child: Icon(icon, size: 28, color: tokens.accent),
              ),
              const SizedBox(height: 18),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: tokens.textStrong,
                ),
              ),
              if (message != null && message!.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  message!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: tokens.textSecondary,
                  ),
                ),
              ],
              if (hasPrimary || hasSecondary) ...[
                const SizedBox(height: 20),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    if (hasPrimary)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: tokens.accent,
                          foregroundColor: tokens.onAccent,
                          minimumSize: const Size(0, 42),
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: onAction,
                        icon: Icon(actionIcon, size: 17),
                        label: Text(actionLabel!),
                      ),
                    if (hasSecondary)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: tokens.textPrimary,
                          minimumSize: const Size(0, 42),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          side: BorderSide(color: tokens.borderStrong),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: onSecondary,
                        icon: secondaryIcon == null
                            ? null
                            : Icon(secondaryIcon, size: 17),
                        label: Text(secondaryLabel!),
                      ),
                  ],
                ),
              ],
              if (hint != null && hint!.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  hint!,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: tokens.textMuted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
