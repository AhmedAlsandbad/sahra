import 'package:flutter/material.dart';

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

  /// Royal white & purple (Real Madrid inspired colours, no club marks).
  static const royal = Palette(
    id: 'royal',
    bg: Color(0xFF0B0A14),
    surface: Color(0xFF15132A),
    surface2: Color(0xFF1F1B3A),
    stroke: Color(0xFF302A55),
    accent: Color(0xFFF4F1FF),
    onAccent: Color(0xFF241A4F),
    glow: Color(0xFF4B2E83),
  );

  /// Pure black for OLED screens, amber accent.
  static const oled = Palette(
    id: 'oled',
    bg: Color(0xFF000000),
    surface: Color(0xFF0D0D0F),
    surface2: Color(0xFF17171A),
    stroke: Color(0xFF26262B),
    accent: Color(0xFFF5B942),
    onAccent: Colors.black,
    glow: Color(0xFF16120A),
  );

  /// Deep teal palette for a cinematic, low-glare interface.
  static const midnight = Palette(
    id: 'midnight',
    bg: Color(0xFF071013),
    surface: Color(0xFF101C20),
    surface2: Color(0xFF182A2F),
    stroke: Color(0xFF284047),
    accent: Color(0xFF5FD8CB),
    onAccent: Color(0xFF05201E),
    glow: Color(0xFF174D50),
  );

  static const streaming = Palette(
    id: 'streaming', bg: Color(0xFF090909), surface: Color(0xFF181315),
    surface2: Color(0xFF261B1D), stroke: Color(0xFF3D282B),
    accent: Color(0xFFE50914), onAccent: Colors.white, glow: Color(0xFF4C0B11),
  );
  static const studio = Palette(
    id: 'studio', bg: Color(0xFF080D15), surface: Color(0xFF121B27),
    surface2: Color(0xFF1D2A3A), stroke: Color(0xFF35465A),
    accent: Color(0xFFE7EDF7), onAccent: Color(0xFF101C2C), glow: Color(0xFF273C58),
  );

  static const all = [sahra, red, royal, oled, midnight, streaming, studio];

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

/// Bundled UI font (see pubspec.yaml `fonts:`).
const kFontFamily = 'Cairo';

/// Fallback for symbols the UI font lacks (★ ⌘ ✓ ▶ arrows).
const kFontFallback = ['SahraSymbols'];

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
    fontFamily: kFontFamily,
    fontFamilyFallback: kFontFallback,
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
        borderSide: BorderSide(color: kAccent, width: 1.4),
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
        side: BorderSide(color: kStroke),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
  );

  return base;
}
