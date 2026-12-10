import 'package:flutter/material.dart';

import 'tokens.dart';

export 'tokens.dart';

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

  /// Night navy + amber (default): blue-tinted near-black layers, one
  /// warm accent used sparingly.
  static const sahra = Palette(
    id: 'sahra',
    bg: Color(0xFF090C13),
    surface: Color(0xFF10151F),
    surface2: Color(0xFF171E2B),
    stroke: Color(0xFF232C3D),
    accent: Color(0xFFF5B942),
    onAccent: Color(0xFF1A1305),
    glow: Color(0xFF1B2A4D),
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

  /// macOS dark-mode greys with the system blue accent (Apple TV feel).
  static const graphite = Palette(
    id: 'graphite',
    bg: Color(0xFF111113),
    surface: Color(0xFF1C1C1E),
    surface2: Color(0xFF2C2C2E),
    stroke: Color(0xFF3A3A3C),
    accent: Color(0xFF0A84FF),
    onAccent: Colors.white,
    glow: Color(0xFF0B2A4F),
  );

  static const all = [sahra, graphite, red, royal, oled, midnight, streaming, studio];

  static Palette byId(String? id) => all.firstWhere((p) => p.id == id, orElse: () => sahra);

  static Palette current = sahra;
}

Color get kBg => Palette.current.bg;
Color get kSurface => Palette.current.surface;
Color get kSurface2 => Palette.current.surface2;
Color get kStroke => Palette.current.stroke;
Color get kAccent => Palette.current.accent;
Color get kOnAccent => Palette.current.onAccent;
/// Primary text (slightly warm white, softer than pure #FFF on dark).
const kText = Color(0xFFF2F4F8);

/// Semantic colours (used instead of ad-hoc hex values in widgets).
const kLive = Color(0xFFE5484D); // LIVE badges, destructive actions
const kError = Color(0xFFFF7A7A); // error text on dark
const kSuccess = Color(0xFF3DDC84);
const kInk = Color(0xFF0B0E14); // dark ink on light buttons / logo tiles
const kScrim = Color(0xC70B0E14); // badges and chips over artwork

/// Secondary text; ≥ 7:1 on every background layer.
const kMuted = Color(0xFF9EA6B8);

/// Bundled UI font (see pubspec.yaml `fonts:`).
const kFontFamily = 'Plex';

/// Fallback for symbols the UI font lacks (★ ⌘ ✓ ▶ arrows).
const kFontFallback = ['SahraSymbols'];

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: kAccent,
    brightness: Brightness.dark,
  ).copyWith(
    primary: kAccent,
    onPrimary: kOnAccent,
    secondary: kAccent,
    surface: kSurface,
    onSurface: kText,
    surfaceContainerHighest: kSurface2,
    outline: kStroke,
    outlineVariant: kStroke,
  );
  final radiusM = BorderRadius.circular(Radii.m);

  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    fontFamily: kFontFamily,
    fontFamilyFallback: kFontFallback,
    colorScheme: scheme,
    scaffoldBackgroundColor: kBg,
    canvasColor: kBg,
    dividerColor: kStroke,
    splashFactory: InkSparkle.splashFactory,
    visualDensity: VisualDensity.standard,
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeSlidePageTransitionsBuilder(),
      TargetPlatform.iOS: FadeSlidePageTransitionsBuilder(),
      TargetPlatform.macOS: FadeSlidePageTransitionsBuilder(),
      TargetPlatform.windows: FadeSlidePageTransitionsBuilder(),
      TargetPlatform.linux: FadeSlidePageTransitionsBuilder(),
    }),
    focusColor: kAccent.withValues(alpha: 0.18),
    hoverColor: Colors.white.withValues(alpha: 0.04),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: kSurface2,
      hintStyle: const TextStyle(color: kMuted),
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.l, vertical: 14),
      border: OutlineInputBorder(borderRadius: radiusM, borderSide: BorderSide(color: kStroke)),
      enabledBorder: OutlineInputBorder(borderRadius: radiusM, borderSide: BorderSide(color: kStroke)),
      focusedBorder: OutlineInputBorder(borderRadius: radiusM, borderSide: BorderSide(color: kAccent, width: 1.4)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: Space.xl, vertical: 14),
        textStyle: const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, fontWeight: FontWeight.w600, fontSize: 15),
        shape: RoundedRectangleBorder(borderRadius: radiusM),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        foregroundColor: kText,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        textStyle: const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, fontWeight: FontWeight.w600),
        side: BorderSide(color: kStroke),
        shape: RoundedRectangleBorder(borderRadius: radiusM),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: kAccent,
        textStyle: const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: radiusM),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: kSurface2,
      side: BorderSide(color: kStroke),
      shape: const StadiumBorder(),
      labelStyle: const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, fontWeight: FontWeight.w600, color: kText),
      padding: const EdgeInsets.symmetric(horizontal: Space.s, vertical: 6),
    ),
    cardTheme: CardThemeData(
      color: kSurface,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.l), side: BorderSide(color: kStroke)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: kSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.xl), side: BorderSide(color: kStroke)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: kSurface,
      showDragHandle: true,
      dragHandleColor: kMuted.withValues(alpha: 0.5),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: kSurface2,
      shape: RoundedRectangleBorder(borderRadius: radiusM, side: BorderSide(color: kStroke)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: kSurface2,
      contentTextStyle: const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, color: kText),
      actionTextColor: kAccent,
      shape: RoundedRectangleBorder(borderRadius: radiusM, side: BorderSide(color: kStroke)),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: kSurface2, borderRadius: BorderRadius.circular(Radii.s), border: Border.all(color: kStroke)),
      textStyle: const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, color: kText, fontSize: 12.5),
      waitDuration: const Duration(milliseconds: 400),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: kSurface,
      indicatorColor: kAccent.withValues(alpha: 0.16),
      labelTextStyle: WidgetStateProperty.all(const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, fontSize: 12, fontWeight: FontWeight.w600)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: kAccent),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? kOnAccent : kMuted),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? kAccent : kSurface2),
    ),
  );

  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: kText, displayColor: kText),
  );
}

/// Fade + short upward slide (Apple TV-like), instant when the platform
/// asks for reduced motion.
class FadeSlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const FadeSlidePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
    final curved = CurvedAnimation(parent: animation, curve: Motion.emphasized, reverseCurve: Curves.easeInCubic);
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, 0.025), end: Offset.zero).animate(curved),
        child: child,
      ),
    );
  }
}
