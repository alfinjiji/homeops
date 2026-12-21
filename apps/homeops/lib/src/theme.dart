import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// HomeOps design tokens: neutral surfaces, one brand accent (`kLink`) for
/// every action and selection, and semantic status colours that are tuned
/// per brightness. Screens read colours from the theme — never hard-code
/// light-only greys.
const kLink = Color(0xFF0066CC);

/// Corner radii and layout widths shared by all screens.
const kRadius = 12.0;
const kControlRadius = 10.0;
const kWideBreakpoint = 720.0;
const kPageWidth = 960.0;
const kFormWidth = 720.0;

/// Status colours with enough contrast on both light and dark surfaces.
@immutable
class AppColors extends ThemeExtension<AppColors> {
  final Color success;
  final Color warning;
  final Color danger;
  final Color info;

  /// Secondary text.
  final Color muted;

  const AppColors({
    required this.success,
    required this.warning,
    required this.danger,
    required this.info,
    required this.muted,
  });

  static const light = AppColors(
    success: Color(0xFF1B7337),
    warning: Color(0xFF8A5A00),
    danger: Color(0xFFC12626),
    info: Color(0xFF0061C2),
    muted: Color(0xFF5B616B),
  );

  static const dark = AppColors(
    success: Color(0xFF6FD08C),
    warning: Color(0xFFE9B565),
    danger: Color(0xFFFF8A85),
    info: Color(0xFF7DBBFF),
    muted: Color(0xFFA8AEB8),
  );

  @override
  AppColors copyWith({
    Color? success,
    Color? warning,
    Color? danger,
    Color? info,
    Color? muted,
  }) =>
      AppColors(
        success: success ?? this.success,
        warning: warning ?? this.warning,
        danger: danger ?? this.danger,
        info: info ?? this.info,
        muted: muted ?? this.muted,
      );

  @override
  AppColors lerp(AppColors? other, double t) {
    if (other == null) return this;
    return AppColors(
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      info: Color.lerp(info, other.info, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
    );
  }
}

extension AppThemeContext on BuildContext {
  /// Falls back to the brightness default so widgets also work under a bare
  /// [MaterialApp] (tests, embedded use).
  AppColors get colors {
    final theme = Theme.of(this);
    return theme.extension<AppColors>() ??
        (theme.brightness == Brightness.dark ? AppColors.dark : AppColors.light);
  }

  bool get isWide => MediaQuery.sizeOf(this).width >= kWideBreakpoint;

  /// Caption / helper text.
  TextStyle get caption =>
      TextStyle(fontSize: 13, height: 1.4, color: colors.muted);
}

ThemeData buildHomeOpsTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final status = dark ? AppColors.dark : AppColors.light;
  final background = dark ? const Color(0xFF16181C) : const Color(0xFFF6F7F9);
  final surface = dark ? const Color(0xFF1E2126) : Colors.white;
  final raised = dark ? const Color(0xFF24272D) : Colors.white;
  final subtle = dark ? const Color(0xFF2A2E35) : const Color(0xFFEEF0F3);
  final border = dark ? const Color(0xFF31353D) : const Color(0xFFE3E6EA);
  final borderStrong = dark ? const Color(0xFF454A54) : const Color(0xFFCBD0D7);
  final ink = dark ? const Color(0xFFECEEF2) : const Color(0xFF14171C);

  final scheme = ColorScheme.fromSeed(
    seedColor: kLink,
    brightness: brightness,
  ).copyWith(
    // `primary` colours text buttons, focus rings and progress; filled
    // buttons use the solid brand blue below in both modes.
    primary: status.info,
    onPrimary: dark ? const Color(0xFF06213D) : Colors.white,
    primaryContainer: dark ? const Color(0xFF163554) : const Color(0xFFE1EEFC),
    onPrimaryContainer:
        dark ? const Color(0xFFCFE4FF) : const Color(0xFF003A75),
    secondary: kLink,
    onSecondary: Colors.white,
    secondaryContainer:
        dark ? const Color(0xFF163554) : const Color(0xFFE1EEFC),
    onSecondaryContainer:
        dark ? const Color(0xFFCFE4FF) : const Color(0xFF003A75),
    error: status.danger,
    onError: dark ? const Color(0xFF3B0907) : Colors.white,
    errorContainer: dark ? const Color(0xFF45201F) : const Color(0xFFFDECEC),
    onErrorContainer:
        dark ? const Color(0xFFFFD2CF) : const Color(0xFF8C1D18),
    surface: surface,
    onSurface: ink,
    onSurfaceVariant: status.muted,
    surfaceContainerLowest: background,
    surfaceContainerLow: surface,
    surfaceContainer: raised,
    surfaceContainerHigh: raised,
    surfaceContainerHighest: subtle,
    surfaceTint: Colors.transparent,
    outline: borderStrong,
    outlineVariant: border,
  );

  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    // iPhone browsers have no font by the iOS typography's names.
    fontFamily: kIsWeb ? 'Roboto' : null,
    colorScheme: scheme,
    scaffoldBackgroundColor: background,
  );
  final text = base.textTheme.apply(bodyColor: ink, displayColor: ink);
  // Derived from the text theme so the platform font family is kept.
  final buttonText =
      text.labelLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600);
  final controlShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(kControlRadius));

  OutlineInputBorder inputBorder(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(kControlRadius),
        borderSide: BorderSide(color: color, width: width),
      );

  return base.copyWith(
    extensions: [status],
    textTheme: text,
    dividerTheme: DividerThemeData(color: border, space: 1, thickness: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: surface,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      shape: Border(bottom: BorderSide(color: border)),
      titleTextStyle:
          text.titleLarge!.copyWith(fontSize: 18, fontWeight: FontWeight.w700),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadius),
        side: BorderSide(color: border),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: status.muted,
      titleTextStyle:
          text.bodyLarge!.copyWith(fontSize: 15, fontWeight: FontWeight.w500),
      subtitleTextStyle:
          text.bodyMedium!.copyWith(fontSize: 13, color: status.muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      minVerticalPadding: 12,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
        padding:
            const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 18)),
        shape: WidgetStatePropertyAll(controlShape),
        textStyle: WidgetStatePropertyAll(buttonText),
        backgroundColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.disabled) ? subtle : kLink),
        foregroundColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.disabled)
                ? status.muted
                : Colors.white),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        foregroundColor: ink,
        side: BorderSide(color: borderStrong),
        shape: controlShape,
        textStyle: buttonText,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 40),
        shape: controlShape,
        textStyle: buttonText,
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: kLink,
      foregroundColor: Colors.white,
      elevation: 2,
      extendedTextStyle: buttonText,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: surface,
      selectedColor: scheme.primaryContainer,
      checkmarkColor: scheme.onPrimaryContainer,
      side: BorderSide(color: border),
      shape: const StadiumBorder(),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: kLink,
        selectedForegroundColor: Colors.white,
        foregroundColor: status.muted,
        side: BorderSide(color: borderStrong),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: const CircleBorder(),
      side: BorderSide(color: borderStrong, width: 2),
      fillColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected) ? kLink : Colors.transparent),
      checkColor: const WidgetStatePropertyAll(Colors.white),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: surface,
      isDense: false,
      border: inputBorder(borderStrong),
      enabledBorder: inputBorder(borderStrong),
      focusedBorder: inputBorder(status.info, 2),
      errorBorder: inputBorder(status.danger),
      focusedErrorBorder: inputBorder(status.danger, 2),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: raised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: border),
      ),
      titleTextStyle:
          text.titleLarge!.copyWith(fontSize: 19, fontWeight: FontWeight.w700),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: raised,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    popupMenuTheme: PopupMenuThemeData(
      color: raised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadius),
        side: BorderSide(color: border),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: surface,
      elevation: 0,
      height: 68,
      indicatorColor: kLink,
      iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
            color: states.contains(WidgetState.selected)
                ? Colors.white
                : status.muted,
          )),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => text.labelSmall!.copyWith(
          fontSize: 11,
          color: states.contains(WidgetState.selected) ? ink : status.muted,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w700
              : FontWeight.w500,
        ),
      ),
    ),
    visualDensity: VisualDensity.standard,
  );
}
