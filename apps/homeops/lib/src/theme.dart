import 'package:material_ui/material_ui.dart';

/// Minimal-neutral design tokens (prototype `design/homeops.html` HANDOFF).
const kText = Color(0xFF0D0D0D);
const kText2 = Color(0xFF5D5D5D);
const kText3 = Color(0xFF6E6E6E);
const kBorder = Color(0xFFE5E5E5);
const kBorderStrong = Color(0xFFD4D4D4);
const kMuted = Color(0xFFF4F4F4);
const kBgSubtle = Color(0xFFF9F9F9);
const kLink = Color(0xFF0066CC);
const kDanger = Color(0xFFC62828);
const kSuccess = Color(0xFF1E7A3C);
const kWarn = Color(0xFF8A5A00);

ThemeData buildHomeOpsTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: dark ? const Color(0xFFECECEC) : kText,
    onPrimary: dark ? const Color(0xFF0D0D0D) : Colors.white,
    secondary: kLink,
    onSecondary: Colors.white,
    error: dark ? const Color(0xFFE57373) : kDanger,
    onError: Colors.white,
    surface: dark ? const Color(0xFF2A2A2A) : Colors.white,
    onSurface: dark ? const Color(0xFFECECEC) : kText,
    surfaceContainerHighest: dark ? const Color(0xFF303030) : kMuted,
    outline: dark ? const Color(0xFF4A4A4A) : kBorderStrong,
    outlineVariant: dark ? const Color(0xFF3A3A3A) : kBorder,
  );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: dark ? const Color(0xFF212121) : kBgSubtle,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      color: scheme.surface,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(44, 44),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(44, 44),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: const StadiumBorder(),
      side: BorderSide(color: scheme.outline),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      filled: true,
      fillColor: dark ? const Color(0xFF303030) : kMuted,
    ),
    navigationBarTheme: NavigationBarThemeData(
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 11,
          fontWeight:
              states.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
    ),
    visualDensity: VisualDensity.comfortable,
  );
}
