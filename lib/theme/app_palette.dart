import 'package:flutter/material.dart';

/// Shared surface, ink, and accent palette attached via [ThemeData.extensions].
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.background,
    required this.surface,
    required this.userBubble,
    required this.text,
    required this.muted,
    required this.border,
    required this.accent,
    required this.buttonBg,
    required this.buttonFg,
  });

  final Color background;
  final Color surface;
  final Color userBubble;
  final Color text;
  final Color muted;
  final Color border;
  final Color accent;
  final Color buttonBg;
  final Color buttonFg;

  static const light = AppPalette(
    background: Color(0xFFF6F9EC),
    surface: Color(0xFFFFFFFF),
    userBubble: Color(0xFFE8F1CC),
    text: Color(0xFF1B1D16),
    muted: Color(0xFF62675A),
    border: Color(0xFFDCE4C4),
    accent: Color(0xFF4D6B00),
    buttonBg: Color(0xFFC6F432),
    buttonFg: Color(0xFF111111),
  );

  static const dark = AppPalette(
    background: Color(0xFF000000),
    surface: Color(0xFF121212),
    userBubble: Color(0xFF1F1F1F),
    text: Color(0xFFEDEDED),
    muted: Color(0xFF9A9A9A),
    border: Color(0xFF2A2A2A),
    accent: Color(0xFFC6F432),
    buttonBg: Color(0xFFC6F432),
    buttonFg: Color(0xFF111111),
  );

  static AppPalette of(BuildContext context) {
    final ext = Theme.of(context).extension<AppPalette>();
    if (ext != null) return ext;
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  bool get isDark => background.computeLuminance() < 0.2;

  /// Subtle tinted surface for compact attachment chips and elevated pills.
  Color get chipSurface =>
      isDark ? const Color(0xFF1F1F1F) : const Color(0xFFF6F9EC);

  Color get danger =>
      isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);

  Color get warning =>
      isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);

  Color get success =>
      isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);

  static const Color ctaBg = Color(0xFFC6F432);
  static const Color ctaFg = Color(0xFF111111);

  Color get bg => background;
  Color get accentSoft =>
      isDark ? const Color(0x1AC6F432) : const Color(0xFFECF3D8);

  Color get disabledBg =>
      isDark ? const Color(0xFF262626) : const Color(0xFFE3E7D8);

  Color get codeSurface => isDark ? const Color(0xFF0E0E0E) : surface;

  Color get codeHeaderBg =>
      isDark ? const Color(0xFF161616) : const Color(0xFFF1F5E4);

  Color get inlineCodeBg =>
      isDark ? const Color(0xFF1A1A1A) : const Color(0xFFEAF0D6);

  @override
  AppPalette copyWith({
    Color? background,
    Color? surface,
    Color? userBubble,
    Color? text,
    Color? muted,
    Color? border,
    Color? accent,
    Color? buttonBg,
    Color? buttonFg,
  }) {
    return AppPalette(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      userBubble: userBubble ?? this.userBubble,
      text: text ?? this.text,
      muted: muted ?? this.muted,
      border: border ?? this.border,
      accent: accent ?? this.accent,
      buttonBg: buttonBg ?? this.buttonBg,
      buttonFg: buttonFg ?? this.buttonFg,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      userBubble: Color.lerp(userBubble, other.userBubble, t)!,
      text: Color.lerp(text, other.text, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      border: Color.lerp(border, other.border, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      buttonBg: Color.lerp(buttonBg, other.buttonBg, t)!,
      buttonFg: Color.lerp(buttonFg, other.buttonFg, t)!,
    );
  }
}
