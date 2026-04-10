import 'package:flutter/material.dart';

/// Design tokens for Chordi's Studio Hardware Dark and Swiss Print Light themes.
@immutable
class ChordiColors extends ThemeExtension<ChordiColors> {
  const ChordiColors({
    required this.canvas,
    required this.surface,
    required this.elevated,
    required this.border,
    required this.ink,
    required this.muted,
    required this.inactiveLyrics,
    required this.accent,
    required this.accentSoft,
    required this.onAccent,
  });

  final Color canvas;
  final Color surface;
  final Color elevated;
  final Color border;
  final Color ink;
  final Color muted;
  final Color inactiveLyrics;
  final Color accent;
  final Color accentSoft;
  final Color onAccent;

  /// Option A: Studio Hardware Dark (default).
  static const ChordiColors dark = ChordiColors(
    canvas: Color(0xFF101114),
    surface: Color(0xFF191B20),
    elevated: Color(0xFF22252C),
    border: Color(0xFF272A32),
    ink: Color(0xFFF3F4F6),
    muted: Color(0xFF9CA3AF),
    inactiveLyrics: Color(0xFF6B7280),
    accent: Color(0xFFF59E0B),
    accentSoft: Color(0x28F59E0B),
    onAccent: Color(0xFF101114),
  );

  /// Option B: Swiss Print Light (Daylight).
  static const ChordiColors light = ChordiColors(
    canvas: Color(0xFFF6F7F5),
    surface: Color(0xFFFFFFFF),
    elevated: Color(0xFFEEF0ED),
    border: Color(0xFFE2E5E9),
    ink: Color(0xFF141517),
    muted: Color(0xFF6B7280),
    inactiveLyrics: Color(0xFF9CA3AF),
    accent: Color(0xFFFF4D2D),
    accentSoft: Color(0x1FFF4D2D),
    onAccent: Color(0xFFFFFFFF),
  );

  static ChordiColors of(BuildContext context) {
    final ext = Theme.of(context).extension<ChordiColors>();
    if (ext != null) return ext;
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  @override
  ChordiColors copyWith({
    Color? canvas,
    Color? surface,
    Color? elevated,
    Color? border,
    Color? ink,
    Color? muted,
    Color? inactiveLyrics,
    Color? accent,
    Color? accentSoft,
    Color? onAccent,
  }) {
    return ChordiColors(
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      elevated: elevated ?? this.elevated,
      border: border ?? this.border,
      ink: ink ?? this.ink,
      muted: muted ?? this.muted,
      inactiveLyrics: inactiveLyrics ?? this.inactiveLyrics,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      onAccent: onAccent ?? this.onAccent,
    );
  }

  @override
  ChordiColors lerp(ThemeExtension<ChordiColors>? other, double t) {
    if (other is! ChordiColors) return this;
    return ChordiColors(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      elevated: Color.lerp(elevated, other.elevated, t)!,
      border: Color.lerp(border, other.border, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      inactiveLyrics: Color.lerp(inactiveLyrics, other.inactiveLyrics, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
    );
  }
}

/// Monospace TextStyle with tabular figures for BPM, timers, chords, and frets.
TextStyle chordiMonoStyle({
  double fontSize = 13,
  FontWeight fontWeight = FontWeight.w500,
  Color? color,
  double? letterSpacing,
  double? height,
}) {
  return TextStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: const ['RobotoMono', 'SF Mono', 'Menlo', 'Courier'],
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
    height: height,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

class AppTheme {
  const AppTheme._();

  static ThemeData dark() => _build(ChordiColors.dark, Brightness.dark);

  static ThemeData light() => _build(ChordiColors.light, Brightness.light);

  static ThemeData forMode({required bool isDark}) => isDark ? dark() : light();

  static ThemeData _build(ChordiColors colors, Brightness brightness) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: colors.accent,
      onPrimary: colors.onAccent,
      secondary: colors.accent,
      onSecondary: colors.onAccent,
      error: const Color(0xFFEF4444),
      onError: Colors.white,
      surface: colors.surface,
      onSurface: colors.ink,
      outline: colors.border,
      surfaceContainerLowest: colors.canvas,
      surfaceContainerLow: colors.surface,
      surfaceContainer: colors.surface,
      surfaceContainerHigh: colors.elevated,
      surfaceContainerHighest: colors.elevated,
    );

    final baseText = brightness == Brightness.dark
        ? Typography.material2021().white
        : Typography.material2021().black;

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: colors.canvas,
      canvasColor: colors.canvas,
      dividerColor: colors.border,
      extensions: <ThemeExtension<dynamic>>[colors],
      textTheme: baseText.apply(
        bodyColor: colors.ink,
        displayColor: colors.ink,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.canvas,
        foregroundColor: colors.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: colors.ink,
          fontSize: 18,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
        ),
      ),
      cardTheme: CardThemeData(
        color: colors.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.border, width: 1),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: colors.border,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surface,
        hintStyle: TextStyle(color: colors.muted, fontSize: 14),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.border, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.border, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.accent, width: 1.2),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colors.elevated,
        contentTextStyle: TextStyle(color: colors.ink, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: colors.border, width: 1),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colors.surface,
        selectedColor: colors.accentSoft,
        side: BorderSide(color: colors.border, width: 1),
        labelStyle: TextStyle(color: colors.ink, fontSize: 12),
        secondaryLabelStyle: TextStyle(color: colors.accent, fontSize: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(foregroundColor: colors.ink),
      ),
    );
  }
}
