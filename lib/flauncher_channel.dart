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

import 'package:flutter/services.dart';

class FLauncherChannel {
  static const _methodChannel = MethodChannel('me.efesser.flauncher/method');
  static const _appsEventChannel = EventChannel('me.efesser.flauncher/event_apps');

  Future<List<Map<dynamic, dynamic>>> getApplications() async {
    try {
      List<Map<dynamic, dynamic>>? applications = await _methodChannel.invokeListMethod("getApplications");
      return applications ?? const [];
    } catch (_) {
      return const [];
    }
  }

  Future<Uint8List> getApplicationBanner(String packageName) async {
    try {
      final Uint8List? bytes = await _methodChannel.invokeMethod("getApplicationBanner", packageName);
      return bytes ?? Uint8List(0);
    } catch (_) {
      return Uint8List(0);
    }
  }

  Future<Uint8List> getApplicationIcon(String packageName) async {
    try {
      final Uint8List? bytes = await _methodChannel.invokeMethod("getApplicationIcon", packageName);
      return bytes ?? Uint8List(0);
    } catch (_) {
      return Uint8List(0);
    }
  }

  Future<void> launchActivityFromAction(String action) async => await _methodChannel.invokeMethod('launchActivityFromAction', action);

  Future<void> launchApp(String packageName) async => await _methodChannel.invokeMethod('launchApp', packageName);

  Future<bool> openUrl(String url) async {
    try {
      final bool? success = await _methodChannel.invokeMethod("openUrl", url);
      return success ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> openSettings() async => await _methodChannel.invokeMethod('openSettings');

  Future<void> openAppInfo(String packageName) async => await _methodChannel.invokeMethod('openAppInfo', packageName);

  Future<void> uninstallApp(String packageName) async => await _methodChannel.invokeMethod('uninstallApp', packageName);

  Future<bool> isDefaultLauncher() async => await _methodChannel.invokeMethod('isDefaultLauncher');

  Future<void> openDefaultLauncherSettings() async =>
      await _methodChannel.invokeMethod("openDefaultLauncherSettings");

  Future<void> playClickSound() async {
    try {
      await _methodChannel.invokeMethod("playClickSound");
    } catch (_) {
      // Ignore error in non-Android or test environments
    }
  }

  Future<void> startAmbientMode() async => await _methodChannel.invokeMethod("startAmbientMode");

  void addAppsChangedListener(void Function(Map<String, dynamic>) listener) =>
      _appsEventChannel.receiveBroadcastStream().listen((event) {
        Map<dynamic, dynamic> eventMap = event;
        listener(eventMap.cast<String, dynamic>());
      });

  Future<bool> checkNotificationListenerPermission() async =>
      await _methodChannel.invokeMethod("checkNotificationListenerPermission");

  Future<bool> requestNotificationListenerPermission() async {
    final bool? success = await _methodChannel.invokeMethod<bool>("requestNotificationListenerPermission");
    return success ?? false;
  }

  Future<bool> openAppNotificationSettings() async {
    final bool? success = await _methodChannel.invokeMethod<bool>("openAppNotificationSettings");
    return success ?? false;
  }

  Future<bool> checkOverlayPermission() async =>
      await _methodChannel.invokeMethod("checkOverlayPermission");

  Future<bool> requestOverlayPermission() async {
    final bool? success = await _methodChannel.invokeMethod<bool>("requestOverlayPermission");
    return success ?? false;
  }

  Future<bool> checkAccessibilityPermission() async =>
      await _methodChannel.invokeMethod("checkAccessibilityPermission");

  Future<bool> requestAccessibilityPermission() async {
    final bool? success = await _methodChannel.invokeMethod<bool>("requestAccessibilityPermission");
    return success ?? false;
  }

}
