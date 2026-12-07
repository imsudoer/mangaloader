import 'package:flutter/widgets.dart';

/// Shared colors, spacing, and motion for the application chrome.
class AppTokens {
  const AppTokens._();

  // Palette
  static const Color accent = Color(0xFFB65023);
  static const Color accentInk = Color(0xFFE18B58);
  static const Color accentFill = Color(0xFFA44018);
  static const Color paper = Color(0xFFFAF5EF);
  static const Color paperRaised = Color(0xFFF1E6DC);
  static const Color paperBorder = Color(0xFFDDCFC3);
  static const Color ink = Color(0xFF211912);
  static const Color mutedInk = Color(0xFF65564C);
  static const Color canvas = Color(0xFF101112);
  static const Color selectedRail = Color(0xFF38291F);
  static const Color heroBackground = Color(0xFF17191B);
  static const Color heroScrim = Color(0xC717191B);
  static const Color heroButton = Color(0xFFF7EBDC);
  static const Color surfaceBase = Color(0xFF202326);
  static const Color surfaceDeep = Color(0xFF17191B);
  static const Color surfaceCard = Color(0xFF202326);
  static const Color surfaceRaised = Color(0xFF282B2E);
  static const Color border = Color(0xFF303337);
  static const Color borderStrong = Color(0xFF656565);
  static const Color textPrimary = Color(0xFFEFEEE9);
  static const Color textSecondary = Color(0xFF969A9F);
  static const Color warning = Color(0xFFE65100);

  static const Color success = Color(0xFF83AD94);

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
