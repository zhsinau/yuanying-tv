/*
 * FLauncher
 * Copyright (C) 2021  Étienne Fesser
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import 'dart:async';

import 'package:flauncher/widgets/settings/back_button_actions.dart';
import 'package:flutter/material.dart';

import 'package:shared_preferences/shared_preferences.dart';

const _appKeyClickEnabledKey = "app_key_click_enabled";
const _backButtonActionKey = "back_button_action";
const _dateFormatKey = "date_format";
const _timeFormatKey = "time_format";
const String _accentColorKey = "accent_color";
const String _screensaverClockStyleKey = "screensaver_clock_style";
const String _appLanguageKey = "app_language";
const String _styleBAccentKey = "ui.styleB.accent";


// Accent color presets (hex values)
const String ACCENT_COLOR_PURPLE = "7C4DFF";
/// Style B default (round 3).
const String ACCENT_COLOR_STYLE_B = "5CCFC0";
const String ACCENT_COLOR_TEAL = "00BFA5";
const String ACCENT_COLOR_BLUE = "2979FF";
const String ACCENT_COLOR_ORANGE = "FF6D00";
const String ACCENT_COLOR_PINK = "F50057";
const String ACCENT_COLOR_GREEN = "00C853";
const String ACCENT_COLOR_WHITE = "FFFFFF";
const String ACCENT_COLOR_YELLOW = "FFD600";
const String ACCENT_COLOR_RED = "D50000";
const String ACCENT_COLOR_CYAN = "00E5FF";
const String ACCENT_COLOR_INDIGO = "536DFE";
const String ACCENT_COLOR_LIME = "AEEA00";
const String ACCENT_COLOR_AMBER = "FFAB00";
const String ACCENT_COLOR_ROSE = "FF4081";
const String ACCENT_COLOR_ICE_BLUE = "80D8FF";

class SettingsService extends ChangeNotifier {
  static final defaultDateFormat = "EEEE d";
  static final defaultTimeFormat = "H:mm";
  final SharedPreferences _sharedPreferences;

  late bool _appKeyClickEnabled;
  late String _backButtonAction;
  late String _dateFormat;
  late String _timeFormat;
  late String _accentColorHex;
  late String _screensaverClockStyle;
  late String _appLanguage;

  bool get appKeyClickEnabled => _appKeyClickEnabled;

  String get backButtonAction => _backButtonAction;

  String get dateFormat => _dateFormat;

  String get timeFormat => _timeFormat;

  String get appLanguage => _appLanguage;

  Locale? get appLocale {
    if (_appLanguage.isEmpty) {
      return null;
    }
    return Locale(_appLanguage);
  }

  String get accentColorHex => _accentColorHex;

  String get screensaverClockStyle => _screensaverClockStyle;

  Color get accentColor {
    final hex = accentColorHex;
    final int value = int.tryParse("0xFF$hex") ?? 0xFF5CCFC0;
    return Color(value);
  }

  SettingsService(this._sharedPreferences) {
    reload();
  }

  void reload() {
    _appKeyClickEnabled = _sharedPreferences.getBool(_appKeyClickEnabledKey) ?? true;
    _backButtonAction = _sharedPreferences.getString(_backButtonActionKey) ?? BACK_BUTTON_ACTION_NOTHING;
    _dateFormat = _sharedPreferences.getString(_dateFormatKey) ?? defaultDateFormat;
    _timeFormat = _sharedPreferences.getString(_timeFormatKey) ?? defaultTimeFormat;
    // Style B: the old purple default becomes teal once; a colour the user
    // picks afterwards (purple included) is kept.
    if (_sharedPreferences.getBool(_styleBAccentKey) != true) {
      final stored = _sharedPreferences.getString(_accentColorKey);
      if (stored == null || stored == ACCENT_COLOR_PURPLE) {
        _sharedPreferences.setString(_accentColorKey, ACCENT_COLOR_STYLE_B);
      }
      _sharedPreferences.setBool(_styleBAccentKey, true);
    }
    _accentColorHex = _sharedPreferences.getString(_accentColorKey) ?? ACCENT_COLOR_STYLE_B;
    _screensaverClockStyle = _sharedPreferences.getString(_screensaverClockStyleKey) ?? "minimal";
    _appLanguage = _sharedPreferences.getString(_appLanguageKey) ?? "";
    notifyListeners();
  }

  Map<String, dynamic> exportSettingsMap() {
    return {
      _appKeyClickEnabledKey: _appKeyClickEnabled,
      _backButtonActionKey: _backButtonAction,
      _dateFormatKey: _dateFormat,
      _timeFormatKey: _timeFormat,
      _accentColorKey: _accentColorHex,
      _screensaverClockStyleKey: _screensaverClockStyle,
      _appLanguageKey: _appLanguage,
    };
  }

  Future<void> importSettingsMap(Map<String, dynamic> settingsMap) async {
    for (final entry in settingsMap.entries) {
      final key = entry.key;
      final value = entry.value;
      if (value is bool) {
        await _sharedPreferences.setBool(key, value);
      } else if (value is int) {
        await _sharedPreferences.setInt(key, value);
      } else if (value is double) {
        await _sharedPreferences.setDouble(key, value);
      } else if (value is String) {
        await _sharedPreferences.setString(key, value);
      } else if (value is List) {
        await _sharedPreferences.setStringList(key, value.map((e) => e.toString()).toList());
      }
    }
    reload();
  }

  Future<void> setAppLanguage(String value) async {
    await _sharedPreferences.setString(_appLanguageKey, value);
    _appLanguage = value;
    notifyListeners();
  }

  Future<void> setAppKeyClickEnabled(bool value) async {
    await _sharedPreferences.setBool(_appKeyClickEnabledKey, value);
    _appKeyClickEnabled = value;
    notifyListeners();
  }

  Future<void> setBackButtonAction(String value) async {
    await _sharedPreferences.setString(_backButtonActionKey, value);
    _backButtonAction = value;
    notifyListeners();
  }

  Future<void> setDateTimeFormat(String dateFormatString, String timeFormatString) async {
    await Future.wait([
      _sharedPreferences.setString(_dateFormatKey, dateFormatString),
      _sharedPreferences.setString(_timeFormatKey, timeFormatString)
    ]);
    _dateFormat = dateFormatString;
    _timeFormat = timeFormatString;
    notifyListeners();
  }

  Future<void> setAccentColor(String colorHex) async {
    await _sharedPreferences.setString(_accentColorKey, colorHex);
    _accentColorHex = colorHex;
    notifyListeners();
  }

  Future<void> setScreensaverClockStyle(String style) async {
    await _sharedPreferences.setString(_screensaverClockStyleKey, style);
    _screensaverClockStyle = style;
    notifyListeners();
  }

}
