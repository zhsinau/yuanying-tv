import 'package:flauncher/widgets/ui_style.dart';
import 'package:flauncher/widgets/ui_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => UiStyle.applyAccent(const Color(0xFF7C4DFF)));

  test('default purple theme keeps the approved soft focus ring', () {
    launcherTheme(const Color(0xFF7C4DFF));
    expect(UiStyle.accent, UiStyle.defaultAccent);
  });

  test('another theme colour moves the focus ring with it, softened', () {
    const teal = Color(0xFF009688);
    final theme = launcherTheme(teal);
    expect(UiStyle.accent, Color.lerp(teal, Colors.white, 0.3));
    final ring = theme.textButtonTheme.style!.side!.resolve({WidgetState.focused});
    expect(ring!.color, UiStyle.accent);
  });
}
