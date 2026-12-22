import 'package:flutter/material.dart';
import 'ui_style.dart';

/// Shared search presentation. Each caller retains its own result pipeline.
class SearchShell extends StatelessWidget {
  final Widget child;
  const SearchShell({super.key, required this.child});
  @override
  Widget build(BuildContext context) => Theme(
      data: Theme.of(context).copyWith(
        scaffoldBackgroundColor: UiStyle.background,
        colorScheme: Theme.of(context)
            .colorScheme
            .copyWith(primary: UiStyle.accent, surface: UiStyle.surface),
        textTheme: Theme.of(context).textTheme.copyWith(
            bodyMedium: UiStyle.searchMain,
            bodyLarge: UiStyle.searchMain,
            labelLarge: UiStyle.searchMain,
            bodySmall: UiStyle.searchAuxiliary),
        inputDecorationTheme: InputDecorationTheme(
            hintStyle: UiStyle.searchMain,
            labelStyle: UiStyle.searchMain,
            filled: true,
            fillColor: UiStyle.surface,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
            focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: UiStyle.accent, width: 2))),
      ),
      child: child);
}
