import 'package:flutter/widgets.dart';

/// Design tokens: one spacing scale, radii, motion and elevation used across
/// the app so screens share the same rhythm.
/// Atlassian 8px-base spacing scale (unified design spec 2026-12-27):
/// the ONE scale for Sahra — no off-scale spacing (10/14/18/22/28/36).
/// Legacy names stay as aliases so existing screens keep compiling;
/// new/touched code uses the s### token names.
abstract final class Space {
  static const double s025 = 2;
  static const double s050 = 4;
  static const double s075 = 6;
  static const double s100 = 8;
  static const double s150 = 12;
  static const double s200 = 16;
  static const double s250 = 20;
  static const double s300 = 24;
  static const double s400 = 32;
  static const double s500 = 40;
  static const double s600 = 48;
  static const double s800 = 64;
  static const double s1000 = 80;

  // Legacy aliases (same values, on-scale).
  static const double xs = s050;
  static const double s = s100;
  static const double m = s150;
  static const double l = s200;
  static const double xl = s300;
  static const double xxl = s400;
  static const double xxxl = s600;

  /// Horizontal page gutter for the current width (snapped on-scale:
  /// was 18/28/40, now space-200/300/500).
  static double gutter(double width) =>
      width < 600 ? s200 : (width < 1100 ? s300 : s500);
}

/// Minimum hit area for touch controls (HIG 44pt floor, spec Wave 1).
abstract final class TouchTarget {
  static const double min = 44;
}

abstract final class Radii {
  static const double s = 8;
  static const double m = 12;
  static const double l = 16;
  static const double xl = 22;
}

abstract final class Motion {
  static const fast = Duration(milliseconds: 150);
  static const medium = Duration(milliseconds: 240);
  static const slow = Duration(milliseconds: 420);
  static const crossfade = Duration(milliseconds: 600);

  /// Material 3 "emphasized" easing.
  static const Curve emphasized = Cubic(0.2, 0, 0, 1);
  static const Curve standard = Curves.easeOutCubic;
}

abstract final class Elevation {
  static const card = [BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 8))];
  static const raised = [BoxShadow(color: Color(0x99000000), blurRadius: 36, offset: Offset(0, 16))];

  static List<BoxShadow> glow(Color c) => [
        BoxShadow(color: c.withValues(alpha: 0.35), blurRadius: 24, spreadRadius: -2),
        const BoxShadow(color: Color(0x80000000), blurRadius: 24, offset: Offset(0, 12)),
      ];
}

/// Type scale (sizes / weights / line heights). Colours come from the theme.
abstract final class TypeScale {
  static const display = TextStyle(fontSize: 44, fontWeight: FontWeight.w700, height: 1.1, letterSpacing: -0.5);
  static const headline = TextStyle(fontSize: 28, fontWeight: FontWeight.w700, height: 1.2);
  static const title = TextStyle(fontSize: 20, fontWeight: FontWeight.w700, height: 1.3);
  static const titleSmall = TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.35);
  static const body = TextStyle(fontSize: 14.5, fontWeight: FontWeight.w400, height: 1.55);
  static const label = TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.3);
  static const caption = TextStyle(fontSize: 12, fontWeight: FontWeight.w400, height: 1.35);
}
