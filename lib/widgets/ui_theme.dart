import 'package:flutter/material.dart';
import 'ui_style.dart';

/// App-wide Material theme, derived from the [UiStyle] tokens so Material
/// widgets (dialogs, settings, snackbars, buttons) share the launcher's
/// navy-black surfaces and the same focus language as [TvTile]:
/// a neutral lift plus an accent ring. Kept out of FLauncherApp so offline
/// previews render with the real theme.
///
/// Performance: only static colors/borders change with focus state; no
/// shadows, blurs or animated decorations are introduced here.
ThemeData launcherTheme(Color accentColor) {
  // The focus ring follows the theme colour; set before any widget reads it.
  UiStyle.applyAccent(accentColor);
  final typography = Typography.material2018();
  WidgetStateProperty<Color?> focusFill([Color? idle]) =>
      WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.focused) ? UiStyle.focusOverlay : idle);
  final focusRing = WidgetStateProperty.resolveWith<BorderSide?>((states) =>
      states.contains(WidgetState.focused)
          ? BorderSide(color: UiStyle.accent, width: UiStyle.focusWidth)
          : null);
  const noOverlay = WidgetStatePropertyAll<Color?>(Colors.transparent);
  final buttonShape = WidgetStatePropertyAll<OutlinedBorder>(
      RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(UiStyle.controlRadius)));
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    // Accent stays user-selectable (settings); surfaces come from UiStyle.
    colorScheme: ColorScheme.fromSeed(
      seedColor: accentColor,
      brightness: Brightness.dark,
      primary: accentColor,
      secondary: accentColor,
      surface: UiStyle.surface,
      background: UiStyle.background,
      // No primary-tinted elevation overlay on dialogs/menus/cards.
      surfaceTint: Colors.transparent,
    ),
    cardColor: UiStyle.surface,
    canvasColor: UiStyle.background,
    dialogBackgroundColor: UiStyle.surfaceRaised,
    scaffoldBackgroundColor: UiStyle.background,
    dividerColor: UiStyle.hairline,
    dividerTheme: const DividerThemeData(color: UiStyle.hairline),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    splashColor: Colors.transparent,
    // InkWell/ListTile/menu focus highlight (was Material's faint 12% white).
    focusColor: UiStyle.focusOverlay,
    textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
      foregroundColor: Colors.white, // White for settings lists.
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      splashFactory: NoSplash.splashFactory,
    ).copyWith(
      backgroundColor: focusFill(),
      overlayColor: noOverlay,
      side: focusRing,
      shape: buttonShape,
    )),
    filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
      splashFactory: NoSplash.splashFactory,
      // Accent-filled already; focus adds a white ring instead.
      side: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.focused)
              ? const BorderSide(color: Colors.white, width: UiStyle.focusWidth)
              : null),
      shape: buttonShape,
    )),
    iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
      splashFactory: NoSplash.splashFactory,
      backgroundColor: focusFill(),
      overlayColor: noOverlay,
      side: focusRing,
    )),
    dialogTheme: DialogTheme(
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(UiStyle.panelRadius),
          side: const BorderSide(color: UiStyle.hairline)),
      backgroundColor: UiStyle.surfaceRaised,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: typography.white.titleLarge,
      contentTextStyle: typography.white.bodyMedium
          ?.copyWith(color: UiStyle.textSecondary, height: 1.45),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: UiStyle.surfaceRaised,
      contentTextStyle: const TextStyle(fontSize: 13, color: UiStyle.textPrimary),
      actionTextColor: UiStyle.accent,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
          color: UiStyle.surfaceRaised,
          borderRadius: BorderRadius.circular(UiStyle.radius),
          border: Border.all(color: UiStyle.hairline)),
      textStyle: const TextStyle(fontSize: 12, color: UiStyle.textPrimary),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: const WidgetStatePropertyAll(Color(0x59FFFFFF)),
      radius: const Radius.circular(2),
      thickness: const WidgetStatePropertyAll(3),
    ),
    appBarTheme: const AppBarTheme(elevation: 0, backgroundColor: Colors.transparent),
    typography: typography,
    inputDecorationTheme: InputDecorationTheme(
      focusedBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: UiStyle.accent, width: 2)),
      labelStyle: typography.white.bodyMedium,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: accentColor,
      selectionColor: accentColor.withOpacity(0.4),
      selectionHandleColor: accentColor,
    ),
    indicatorColor: accentColor,
    progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accentColor, linearTrackColor: UiStyle.hairline),
    sliderTheme: SliderThemeData(
      activeTrackColor: accentColor,
      thumbColor: accentColor,
      inactiveTrackColor: accentColor.withOpacity(0.3),
    ),
    toggleButtonsTheme: ToggleButtonsThemeData(
      selectedColor: accentColor,
      fillColor: accentColor.withOpacity(0.1),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return accentColor;
        return null;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return accentColor.withOpacity(0.5);
        }
        return null;
      }),
    ),
  );
}
