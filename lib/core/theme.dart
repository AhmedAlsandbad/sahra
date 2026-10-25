import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class Palette {
  final String id;
  final Color bg;
  final Color surface;
  final Color surface2;
  final Color stroke;
  final Color accent;
  final Color onAccent;
  final Color glow; // login / empty-state gradient tint

  const Palette({
    required this.id,
    required this.bg,
    required this.surface,
    required this.surface2,
    required this.stroke,
    required this.accent,
    required this.onAccent,
    required this.glow,
  });

  /// Night navy + amber (default).
  static const sahra = Palette(
    id: 'sahra',
    bg: Color(0xFF0A0B10),
    surface: Color(0xFF13151D),
    surface2: Color(0xFF1C1F2A),
    stroke: Color(0xFF262A38),
    accent: Color(0xFFF5B942),
    onAccent: Colors.black,
    glow: Color(0xFF2A2140),
  );

  /// Black + red (Al Ahly inspired colours, no club marks).
  static const red = Palette(
    id: 'red',
    bg: Color(0xFF0D0A0B),
    surface: Color(0xFF181113),
    surface2: Color(0xFF22171A),
    stroke: Color(0xFF362226),
    accent: Color(0xFFE5243B),
    onAccent: Colors.white,
    glow: Color(0xFF3A0F16),
  );

  /// Deep navy + white/gold (Real Madrid inspired colours, no club marks).
  static const royal = Palette(
    id: 'royal',
    bg: Color(0xFF060A15),
    surface: Color(0xFF0E1525),
    surface2: Color(0xFF161F35),
    stroke: Color(0xFF24304B),
    accent: Color(0xFFFEBE10),
    onAccent: Color(0xFF0B1630),
    glow: Color(0xFF1B2C5A),
  );

  static const all = [sahra, red, royal];

  static Palette byId(String? id) => all.firstWhere((p) => p.id == id, orElse: () => sahra);

  static Palette current = sahra;
}

Color get kBg => Palette.current.bg;
Color get kSurface => Palette.current.surface;
Color get kSurface2 => Palette.current.surface2;
Color get kStroke => Palette.current.stroke;
Color get kAccent => Palette.current.accent;
Color get kOnAccent => Palette.current.onAccent;
const kMuted = Color(0xFF9AA0B4);

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: kAccent,
    brightness: Brightness.dark,
  ).copyWith(
    primary: kAccent,
    onPrimary: kOnAccent,
    surface: kSurface,
    onSurface: Colors.white,
  );

  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: kBg,
    canvasColor: kBg,
    dividerColor: kStroke,
    splashFactory: InkSparkle.splashFactory,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: kSurface2,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: kAccent, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        side: const BorderSide(color: kStroke),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
  );

  return base.copyWith(
    textTheme: GoogleFonts.cairoTextTheme(base.textTheme),
  );
}
