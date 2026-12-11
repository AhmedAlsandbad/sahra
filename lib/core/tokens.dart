import 'package:flutter/widgets.dart';

/// Design tokens: one spacing scale, radii, motion and elevation used across
/// the app so screens share the same rhythm.
abstract final class Space {
  static const double xs = 4;
  static const double s = 8;
  static const double m = 12;
  static const double l = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;

  /// Horizontal page gutter for the current width.
  static double gutter(double width) => width < 600 ? 18 : (width < 1100 ? 28 : 40);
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
  static const caption = TextStyle(fontSize: 12, fontWeight: FontWeight.w500, height: 1.35);
}
