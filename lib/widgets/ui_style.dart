import 'package:flutter/material.dart';

/// Presentation tokens for the approved V2 UI; no service/state dependencies.
abstract final class UiStyle {
  // Style B (round 3): clear grid on a cool charcoal, teal accent.
  static const background = Color(0xFF12151C);
  static const surface = Color(0xFF1C212B);
  /// Left navigation rail.
  static const rail = Color(0xFF0D1015);
  /// Text drawn on an accent fill (selected rail item, primary button).
  static const onAccent = Color(0xFF0D1015);
  static const muted = Color(0xFF6D7484);
  /// The approved soft ring for the old purple theme colour.
  static const defaultAccent = Color(0xFF9A8AE8);
  static const teal = Color(0xFF5CCFC0);
  /// Focus ring colour. Follows the user's theme colour (Settings > Accent
  /// Color), softened toward white so a saturated pick stays calm on a TV.
  static Color accent = defaultAccent;
  static void applyAccent(Color themeColor) {
    accent = themeColor.value == 0xFF7C4DFF
        ? defaultAccent
        : themeColor.value == teal.value
            ? teal
            : Color.lerp(themeColor, const Color(0xFFFFFFFF), 0.3)!;
  }
  static const selected = Color(0x335CCFC0);
  static const secondary = Color(0xFFA9AFBC);
  // Surface ladder (navy-black family, never pure black).
  static const surfaceRaised = Color(0xFF1A1F28); // dialogs, snackbars
  static const tileSurface = Color(0xFF1C212B); // idle chrome tile
  static const hairline = Color(0x1AFFFFFF); // 1px panel/divider edge
  static const textPrimary = Color(0xFFEEF0F4);
  static const textSecondary = secondary;
  // Focus language shared by TvTile and Material widgets: a neutral lift
  // plus the accent ring. Selection (not focus) keeps the quiet accent tint.
  // focusSurface is the movie-tab focus fill approved in review 2.
  static const focusSurface = Color(0xFF2A303C);
  static const focusOverlay = Color(0x2EFFFFFF); // Material/InkWell analogue
  // Logical 960x540 canvas; multiply by 2 for a 1920x1080 capture.
  static const radius = 8.0, focusWidth = 2.0;
  static const controlRadius = 8.0, panelRadius = 14.0;
  static const cardRadius = 8.0, posterRadius = 7.0;
  static const title =
      TextStyle(fontSize: 32, fontWeight: FontWeight.w800, height: 1.2);
  // 10 (was 9): smallest detail-page tier, raised for 10-foot legibility.
  static const metadata =
      TextStyle(fontSize: 11, color: secondary, height: 1.45);
  static const body =
      TextStyle(fontSize: 12, height: 1.55, color: Color(0xFFD0D5DF));
  // Measured references: Bilibili menu 17; unstyled Material menu/suggestion 14.
  static const menuSize = 14.0, searchSize = 14.0;
  static const action =
      TextStyle(fontSize: menuSize, fontWeight: FontWeight.w400);
  static const auxiliary = TextStyle(fontSize: 8.5, color: secondary);
  static const rating = TextStyle(fontSize: 11, color: Color(0xFFD9BC74));
  static const category =
      TextStyle(fontSize: menuSize, fontWeight: FontWeight.w400);
  static const navigation =
      TextStyle(fontSize: 17, fontWeight: FontWeight.w400);
  static const posterTitle =
      TextStyle(fontSize: menuSize, fontWeight: FontWeight.w400);
  static const gridTitle = posterTitle;
  static const searchMain = TextStyle(fontSize: searchSize, height: 1.35);
  static const searchAuxiliary = TextStyle(fontSize: 12, color: secondary);
  static const settingsTitleSize = 18.0, settingsBodySize = 13.0, settingsAuxiliarySize = 11.0;
  static const settingsTitle =
      TextStyle(fontSize: settingsTitleSize, fontWeight: FontWeight.w500);
  static const settingsBody = TextStyle(fontSize: settingsBodySize, height: 1.4);
  static const settingsAuxiliary =
      TextStyle(fontSize: settingsAuxiliarySize, height: 1.4, color: secondary);
  static const caption = TextStyle(fontSize: 8.5, color: secondary);
  static const actionWidth = 132.0, actionHeight = 36.0, gap = 12.0;
  /// Style B section heading on home pages (继续观看 / 今日推荐).
  static const shelfTitle = TextStyle(
      fontSize: 15, fontWeight: FontWeight.w700, color: textPrimary);
}
