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
  final Brightness brightness;
  final Color text; // primary text
  final Color muted; // secondary text
  // Semantic colours, tuned per brightness so each clears WCAG AA
  // (4.5:1) as text on bg/surface/surface2 — the light palette
  // overrides all four. Pinned by test/theme_contrast_test.dart.
  final Color live; // LIVE badges, destructive actions
  final Color onLive; // text/icons on a [live] fill
  final Color error; // error text
  final Color success; // success text/icons

  const Palette({
    required this.id,
    required this.bg,
    required this.surface,
    required this.surface2,
    required this.stroke,
    required this.accent,
    required this.onAccent,
    required this.glow,
    this.brightness = Brightness.dark,
    this.text = const Color(0xFFF2F4F8),
    this.muted = const Color(0xFF9EA6B8),
    this.live = const Color(0xFFFF6B6F),
    this.onLive = const Color(0xFF0B0E14),
    this.error = const Color(0xFFFF7A7A),
    this.success = const Color(0xFF3DDC84),
  });

  bool get isDark => brightness == Brightness.dark;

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

  /// macOS light mode: Apple's light greys, white cards and system blue.
  static const light = Palette(
    id: 'light',
    brightness: Brightness.light,
    bg: Color(0xFFF5F5F7),
    surface: Color(0xFFFFFFFF),
    surface2: Color(0xFFE8E8ED),
    stroke: Color(0xFFD2D2D7),
    accent: Color(0xFF007AFF),
    onAccent: Colors.white,
    glow: Color(0xFFD3E4FF),
    text: Color(0xFF1D1D1F),
    muted: Color(0xFF5E5E66),
    // Darker semantic colours: the dark-theme pastels wash out on
    // white (error was ~2.5:1, success ~1.8:1).
    live: Color(0xFFB42318),
    onLive: Colors.white,
    error: Color(0xFFB91C1C),
    success: Color(0xFF067647),
  );

  static const all = [sahra, graphite, light, red, royal, oled, midnight, streaming, studio];

  /// Theme id that follows the system: light in light mode, Mac Graphite in dark.
  static const autoId = 'auto';

  static Palette byId(String? id) => all.firstWhere((p) => p.id == id, orElse: () => sahra);

  /// The palette for a saved theme id, given the system's current mode.
  static Palette resolve(String? id, Brightness system) =>
      id == autoId ? (system == Brightness.light ? light : graphite) : byId(id);

  static Palette current = sahra;
}

Color get kBg => Palette.current.bg;
Color get kSurface => Palette.current.surface;
Color get kSurface2 => Palette.current.surface2;
Color get kStroke => Palette.current.stroke;
Color get kAccent => Palette.current.accent;
Color get kOnAccent => Palette.current.onAccent;
/// Primary text: soft white on dark themes, near-black on light.
Color get kText => Palette.current.text;

/// Ink for thin overlays (hover fills, hairlines): white on dark, black on light.
Color get kFg => Palette.current.isDark ? Colors.white : Colors.black;

/// Text and icons drawn over video or artwork, which stay dark in every theme.
const kOnMedia = Color(0xFFF2F4F8);
const kOnMediaMuted = Color(0xFFB4BBC9);

/// Panels of the player and other video screens: the current palette when it
/// is dark, Mac Graphite when the app is light, so video never sits on white.
Palette get mediaPalette => Palette.current.isDark ? Palette.current : Palette.graphite;

/// Semantic colours (used instead of ad-hoc hex values in widgets).
/// Palette-aware: each clears 4.5:1 on the current palette's
/// bg/surface/surface2, in light mode too.
Color get kLive => Palette.current.live;
Color get kOnLive => Palette.current.onLive;
Color get kError => Palette.current.error;
Color get kSuccess => Palette.current.success;
const kInk = Color(0xFF0B0E14); // dark ink on light buttons / logo tiles
const kScrim = Color(0xC70B0E14); // badges and chips over artwork

/// Secondary text; ≥ 7:1 on every dark background layer, ≥ 5:1 on light.
Color get kMuted => Palette.current.muted;

/// Bundled UI font (see pubspec.yaml `fonts:`).
const kFontFamily = 'Plex';

/// Fallback for symbols the UI font lacks (★ ⌘ ✓ ▶ arrows).
const kFontFallback = ['SahraSymbols'];

/// ThemeData is immutable and palettes are const, so build each palette's
/// theme once and reuse it: the root builder runs on every account/locale/
/// theme notification and used to rebuild the whole ThemeData (seed colour
/// scheme included) each time.
final _themeCache = <Palette, ThemeData>{};

ThemeData buildTheme([Palette? palette]) {
  final p = palette ?? Palette.current;
  return _themeCache.putIfAbsent(p, () => _buildTheme(p));
}

ThemeData _buildTheme(Palette p) {
  final dark = p.isDark;
  final scheme = ColorScheme.fromSeed(
    seedColor: p.accent,
    brightness: p.brightness,
  ).copyWith(
    primary: p.accent,
    onPrimary: p.onAccent,
    secondary: p.accent,
    surface: p.surface,
    onSurface: p.text,
    surfaceContainerHighest: p.surface2,
    outline: p.stroke,
    outlineVariant: p.stroke,
  );
  final radiusM = BorderRadius.circular(Radii.m);

  final base = ThemeData(
    useMaterial3: true,
    brightness: p.brightness,
    fontFamily: kFontFamily,
    fontFamilyFallback: kFontFallback,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    dividerColor: p.stroke,
    splashFactory: InkSparkle.splashFactory,
    visualDensity: VisualDensity.standard,
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeSlidePageTransitionsBuilder(),
      TargetPlatform.iOS: FadeSlidePageTransitionsBuilder(),
      TargetPlatform.macOS: FadeSlidePageTransitionsBuilder(),
      TargetPlatform.windows: FadeSlidePageTransitionsBuilder(),
      TargetPlatform.linux: FadeSlidePageTransitionsBuilder(),
    }),
    focusColor: p.accent.withValues(alpha: 0.18),
    // HIG 44pt hit-area floor for every icon button, glyph unchanged.
    iconButtonTheme: const IconButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(TouchTarget.min, TouchTarget.min)),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    ),
    hoverColor: (dark ? Colors.white : Colors.black).withValues(alpha: 0.04),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface2,
      hintStyle: TextStyle(color: p.muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.l, vertical: 14),
      border: OutlineInputBorder(borderRadius: radiusM, borderSide: BorderSide(color: p.stroke)),
      enabledBorder: OutlineInputBorder(borderRadius: radiusM, borderSide: BorderSide(color: p.stroke)),
      focusedBorder: OutlineInputBorder(borderRadius: radiusM, borderSide: BorderSide(color: p.accent, width: 1.4)),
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
        foregroundColor: p.text,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        textStyle: const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, fontWeight: FontWeight.w600),
        side: BorderSide(color: p.stroke),
        shape: RoundedRectangleBorder(borderRadius: radiusM),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, TouchTarget.min),
        foregroundColor: p.accent,
        textStyle: const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: radiusM),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.surface2,
      side: BorderSide(color: p.stroke),
      shape: const StadiumBorder(),
      labelStyle: TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, fontWeight: FontWeight.w600, color: p.text),
      padding: const EdgeInsets.symmetric(horizontal: Space.s, vertical: 6),
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.l), side: BorderSide(color: p.stroke)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.xl), side: BorderSide(color: p.stroke)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      showDragHandle: true,
      dragHandleColor: p.muted.withValues(alpha: 0.5),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.surface2,
      shape: RoundedRectangleBorder(borderRadius: radiusM, side: BorderSide(color: p.stroke)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.surface2,
      contentTextStyle: TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, color: p.text),
      actionTextColor: p.accent,
      shape: RoundedRectangleBorder(borderRadius: radiusM, side: BorderSide(color: p.stroke)),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: p.surface2, borderRadius: BorderRadius.circular(Radii.s), border: Border.all(color: p.stroke)),
      textStyle: TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, color: p.text, fontSize: 12.5),
      waitDuration: const Duration(milliseconds: 400),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.surface,
      indicatorColor: p.accent.withValues(alpha: 0.16),
      labelTextStyle: WidgetStateProperty.all(const TextStyle(fontFamily: kFontFamily, fontFamilyFallback: kFontFallback, fontSize: 12, fontWeight: FontWeight.w600)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: p.accent),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.onAccent : p.muted),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent : p.surface2),
    ),
  );

  // Material's titleMedium/titleSmall/labelLarge default to w500, which is
  // not bundled (400/600/700 only); pin them to Regular so resolution is
  // identical on every platform instead of nearest-match dependent.
  final textTheme = base.textTheme.apply(bodyColor: p.text, displayColor: p.text);
  return base.copyWith(
    textTheme: textTheme.copyWith(
      titleMedium: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w400),
      titleSmall: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w400),
      labelLarge: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w400),
    ),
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
