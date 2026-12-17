import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:google_fonts/google_fonts.dart';

import '../theme/app_palette.dart';

/// Theme provider for dark/light/system mode toggle and multiple style skins.
class ThemeProvider extends ChangeNotifier {
  static const String _themeKey = 'theme_mode';
  static const String _skinKey = 'appearance_setting_selected_theme';

  static Color get primaryColor => AppPalette.light.accent;
  static Color get accentColor => AppPalette.dark.accent;
  static Color get darkBg => AppPalette.dark.background;
  static Color get darkSurface => AppPalette.dark.surface;
  static Color get darkText => AppPalette.dark.text;

  ThemeMode _themeMode = ThemeMode.system;
  int _selectedTheme = 0;
  bool _hasExplicitTheme = false;

  ThemeMode get themeMode => _themeMode;
  int get selectedTheme => _selectedTheme;

  bool get isDark {
    if (_themeMode == ThemeMode.system) {
      return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark;
    }
    return _themeMode == ThemeMode.dark;
  }

  bool isDarkFor(BuildContext context) {
    if (_themeMode == ThemeMode.system) {
      return MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    }
    return _themeMode == ThemeMode.dark;
  }

  ThemeData get currentTheme {
    switch (_selectedTheme) {
      case 1:
        return midnightTheme;
      case 2:
        return cyberpunkTheme;
      case 3:
        return glassAuroraTheme;
      case 4:
        return lightTheme;
      default:
        return darkTheme;
    }
  }

  ThemeProvider() {
    _loadTheme();
  }

  ThemeData get darkTheme => ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    scaffoldBackgroundColor: darkBg,
    colorScheme: ColorScheme.dark(
      primary: accentColor,
      onPrimary: AppPalette.dark.buttonFg,
      secondary: accentColor,
      surface: darkSurface,
      onSurface: darkText,
      outline: AppPalette.dark.border,
    ),
    textTheme: GoogleFonts.interTextTheme(ThemeData.dark().textTheme),
    appBarTheme: AppBarTheme(
      backgroundColor: AppPalette.dark.background,
      elevation: 0,
      centerTitle: false,
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppPalette.dark.buttonBg,
        foregroundColor: AppPalette.dark.buttonFg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        elevation: 0,
      ),
    ),
    extensions: const <ThemeExtension<dynamic>>[AppPalette.dark],
  );

  ThemeData get midnightTheme => darkTheme;
  ThemeData get cyberpunkTheme => darkTheme;
  ThemeData get glassAuroraTheme => darkTheme;

  ThemeData get lightTheme => ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    scaffoldBackgroundColor: AppPalette.light.background,
    colorScheme: ColorScheme.light(
      primary: AppPalette.light.accent,
      secondary: AppPalette.light.accent,
      surface: AppPalette.light.surface,
      onSurface: AppPalette.light.text,
    ),
    textTheme: GoogleFonts.interTextTheme(ThemeData.light().textTheme),
    extensions: const <ThemeExtension<dynamic>>[AppPalette.light],
  );

  Future<void> _loadTheme() async {
    final prefs = await SharedPreferences.getInstance();
    if (_hasExplicitTheme) return;
    _selectedTheme = prefs.getInt(_skinKey) ?? 0;
    final stored = prefs.get(_themeKey);
    if (stored is String) {
      _themeMode = switch (stored) {
        'dark' => ThemeMode.dark,
        'light' => ThemeMode.light,
        _ => ThemeMode.system,
      };
    } else if (stored is bool) {
      _themeMode = stored ? ThemeMode.dark : ThemeMode.light;
    } else {
      _themeMode = ThemeMode.system;
    }
    notifyListeners();
  }

  Future<void> setThemeIndex(int index) async {
    _hasExplicitTheme = true;
    _selectedTheme = index;
    _themeMode = (index == 4) ? ThemeMode.light : ThemeMode.dark;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_skinKey, index);
    await prefs.setString(
      _themeKey,
      _themeMode == ThemeMode.dark ? 'dark' : 'light',
    );
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _hasExplicitTheme = true;
    _themeMode = mode;
    if (mode == ThemeMode.light) {
      _selectedTheme = 4;
    } else if (mode == ThemeMode.dark) {
      _selectedTheme = 0;
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeKey, switch (mode) {
      ThemeMode.dark => 'dark',
      ThemeMode.light => 'light',
      ThemeMode.system => 'system',
    });
  }

  Future<void> toggleTheme([BuildContext? context]) async {
    final currentlyDark = context != null ? isDarkFor(context) : isDark;
    final nextMode = currentlyDark ? ThemeMode.light : ThemeMode.dark;
    await setThemeMode(nextMode);
  }
}
