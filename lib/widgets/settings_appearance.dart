import 'package:flutter/material.dart';
import 'ui_style.dart';

/// Scoped presentation theme: never changes persisted settings or app theme.
class SettingsAppearance extends StatelessWidget {
  final Widget child;
  const SettingsAppearance({super.key, required this.child});
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        textTheme: theme.textTheme.copyWith(
          titleLarge: UiStyle.settingsTitle,
          titleMedium: UiStyle.settingsBody,
          titleSmall: UiStyle.settingsBody,
          bodyLarge: UiStyle.settingsBody,
          bodyMedium: UiStyle.settingsBody,
          bodySmall: UiStyle.settingsAuxiliary,
          labelLarge: UiStyle.settingsBody,
          labelMedium: UiStyle.settingsBody,
          labelSmall: UiStyle.settingsAuxiliary,
        ),
        textButtonTheme: TextButtonThemeData(
          style: theme.textButtonTheme.style?.copyWith(
            textStyle: const WidgetStatePropertyAll(UiStyle.settingsBody),
          ),
        ),
        inputDecorationTheme: theme.inputDecorationTheme.copyWith(
          hintStyle: UiStyle.settingsBody,
          labelStyle: UiStyle.settingsBody,
          helperStyle: UiStyle.settingsAuxiliary,
          errorStyle: UiStyle.settingsAuxiliary,
        ),
      ),
      child: child,
    );
  }
}
