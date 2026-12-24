import 'package:flutter/material.dart';

/// Theme-bound palette. Registered in [ThemeData.extensions] for the dark,
/// light and AMOLED themes; widgets read it through `context.tokens` so a
/// single screen does not bake the dark palette into a light surface.
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.accent,
    required this.onAccent,
    required this.surfaceBase,
    required this.surfaceDeep,
    required this.surfaceChrome,
    required this.surfaceCard,
    required this.surfaceRaised,
    required this.border,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textStrong,
    required this.textMuted,
    required this.onCover,
    required this.warning,
    required this.caution,
    required this.positive,
    required this.error,
    required this.hover,
    required this.hoverSubtle,
  });

  final Color accent;
  final Color onAccent;
  final Color surfaceBase;
  final Color surfaceDeep;
  final Color surfaceChrome;
  final Color surfaceCard;
  final Color surfaceRaised;
  final Color border;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textStrong;
  final Color textMuted;
  final Color onCover;
  final Color warning;
  final Color caution;
  final Color positive;
  final Color error;
  final Color hover;
  final Color hoverSubtle;

  static const AppPalette dark = AppPalette(
    accent: Color(0xFF8A897C),
    onAccent: Color(0xFFFFFFFF),
    surfaceBase: Color(0xFF1E1E1E),
    surfaceDeep: Color(0xFF181818),
    surfaceChrome: Color(0xFF171717),
    surfaceCard: Color(0xFF242424),
    surfaceRaised: Color(0xFF2C2C2C),
    border: Color(0xFF2B2B2B),
    borderStrong: Color(0xFF343434),
    textPrimary: Color(0xFFD2D7DF),
    textSecondary: Color(0xFFBDBBB0),
    textStrong: Color(0xFFFFFFFF),
    textMuted: Color(0xFF8E8E8E),
    onCover: Color(0xFFD2D7DF),
    warning: Color(0xFFE65100),
    caution: Color(0xFFFFD740),
    positive: Color(0xFF81C784),
    error: Color(0xFFFF5252),
    hover: Color(0x0EFFFFFF),
    hoverSubtle: Color(0x09FFFFFF),
  );

  static const AppPalette light = AppPalette(
    accent: Color(0xFF6B6A5E),
    onAccent: Color(0xFFFFFFFF),
    surfaceBase: Color(0xFFFFFFFF),
    surfaceDeep: Color(0xFFF3F4F1),
    surfaceChrome: Color(0xFFF8F9FA),
    surfaceCard: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFEDEFE4),
    border: Color(0xFFE9ECF0),
    borderStrong: Color(0xFFD6DAE0),
    textPrimary: Color(0xFF222222),
    textSecondary: Color(0xFF6B6A62),
    textStrong: Color(0xFF222222),
    textMuted: Color(0xFF6B6A62),
    onCover: Color(0xFFD2D7DF),
    warning: Color(0xFFC2410C),
    caution: Color(0xFFB45309),
    positive: Color(0xFF2E7D32),
    error: Color(0xFFC62828),
    hover: Color(0x0D000000),
    hoverSubtle: Color(0x09000000),
  );

  static const AppPalette amoled = AppPalette(
    accent: Color(0xFF8A897C),
    onAccent: Color(0xFFFFFFFF),
    surfaceBase: Color(0xFF0A0A0A),
    surfaceDeep: Color(0xFF000000),
    surfaceChrome: Color(0xFF000000),
    surfaceCard: Color(0xFF0A0A0A),
    surfaceRaised: Color(0xFF141414),
    border: Color(0xFF1B1B1B),
    borderStrong: Color(0xFF242424),
    textPrimary: Color(0xFFD2D7DF),
    textSecondary: Color(0xFFBDBBB0),
    textStrong: Color(0xFFFFFFFF),
    textMuted: Color(0xFF8E8E8E),
    onCover: Color(0xFFD2D7DF),
    warning: Color(0xFFE65100),
    caution: Color(0xFFFFD740),
    positive: Color(0xFF81C784),
    error: Color(0xFFFF5252),
    hover: Color(0x0EFFFFFF),
    hoverSubtle: Color(0x09FFFFFF),
  );

  static AppPalette of(BuildContext context) =>
      Theme.of(context).extension<AppPalette>() ?? dark;

  @override
  AppPalette copyWith({
    Color? accent,
    Color? onAccent,
    Color? surfaceBase,
    Color? surfaceDeep,
    Color? surfaceChrome,
    Color? surfaceCard,
    Color? surfaceRaised,
    Color? border,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textStrong,
    Color? textMuted,
    Color? onCover,
    Color? warning,
    Color? caution,
    Color? positive,
    Color? error,
    Color? hover,
    Color? hoverSubtle,
  }) {
    return AppPalette(
      accent: accent ?? this.accent,
      onAccent: onAccent ?? this.onAccent,
      surfaceBase: surfaceBase ?? this.surfaceBase,
      surfaceDeep: surfaceDeep ?? this.surfaceDeep,
      surfaceChrome: surfaceChrome ?? this.surfaceChrome,
      surfaceCard: surfaceCard ?? this.surfaceCard,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textStrong: textStrong ?? this.textStrong,
      textMuted: textMuted ?? this.textMuted,
      onCover: onCover ?? this.onCover,
      warning: warning ?? this.warning,
      caution: caution ?? this.caution,
      positive: positive ?? this.positive,
      error: error ?? this.error,
      hover: hover ?? this.hover,
      hoverSubtle: hoverSubtle ?? this.hoverSubtle,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      accent: Color.lerp(accent, other.accent, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      surfaceBase: Color.lerp(surfaceBase, other.surfaceBase, t)!,
      surfaceDeep: Color.lerp(surfaceDeep, other.surfaceDeep, t)!,
      surfaceChrome: Color.lerp(surfaceChrome, other.surfaceChrome, t)!,
      surfaceCard: Color.lerp(surfaceCard, other.surfaceCard, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textStrong: Color.lerp(textStrong, other.textStrong, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      onCover: Color.lerp(onCover, other.onCover, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      caution: Color.lerp(caution, other.caution, t)!,
      positive: Color.lerp(positive, other.positive, t)!,
      error: Color.lerp(error, other.error, t)!,
      hover: Color.lerp(hover, other.hover, t)!,
      hoverSubtle: Color.lerp(hoverSubtle, other.hoverSubtle, t)!,
    );
  }
}

extension AppPaletteContext on BuildContext {
  AppPalette get tokens => AppPalette.of(this);
}

/// Geometry, spacing and motion constants plus the legacy dark palette values
/// still used by context-free code (the reader chrome, notifications). New UI
/// code reads colors from [AppPalette] via `context.tokens`.
class AppTokens {
  const AppTokens._();

  // Legacy dark palette, kept for context-free callers.
  static const Color accent = Color(0xFF8A897C);
  static const Color surfaceBase = Color(0xFF1E1E1E);
  static const Color surfaceDeep = Color(0xFF181818);
  static const Color surfaceCard = Color(0xFF242424);
  static const Color surfaceRaised = Color(0xFF2C2C2C);
  static const Color border = Color(0xFF2B2B2B);
  static const Color borderStrong = Color(0xFF343434);
  static const Color textPrimary = Color(0xFFD2D7DF);
  static const Color textSecondary = Color(0xFFBDBBB0);
  static const Color warning = Color(0xFFE65100);

  // Radii
  static const double radiusSm = 8;
  static const double radiusMd = 12;
  static const double radiusLg = 16;
  static const double radiusXl = 20;

  // Spacing
  static const double spaceXs = 4;
  static const double spaceSm = 8;
  static const double spaceMd = 12;
  static const double spaceLg = 16;
  static const double spaceXl = 24;

  // Motion
  static const Duration fast = Duration(milliseconds: 150);
  static const Duration normal = Duration(milliseconds: 220);
  static const Duration slow = Duration(milliseconds: 320);
}
