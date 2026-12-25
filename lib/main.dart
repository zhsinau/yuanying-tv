import 'playback/quality_preference.dart';
import 'widgets/field_focus_diagnostics.dart';
import 'providers/local_metadata_index.dart';
import 'providers/watchlist.dart';
import 'playback/movie_watch_state.dart';
import 'playback/playback_controller.dart';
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
import 'dart:ui';

import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/database.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/bilibili_recommendations.dart';
import 'package:flauncher/providers/fongmi_search.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/providers/dock_service.dart';
import 'package:flauncher/providers/launcher_state.dart';
import 'package:flauncher/providers/settings_service.dart';
import 'package:flauncher/providers/notifications_service.dart';
import 'package:flauncher/providers/backup_service.dart';
import 'package:flutter/material.dart';
import 'playback/follow_up_check.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'flauncher_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FieldFocusDiagnostics.install();
  initializeDateFormatting();

  // Configure LRU Image Cache bounds to preserve RAM on Android TV devices
  PaintingBinding.instance.imageCache.maximumSizeBytes =
      50 * 1024 * 1024; // 50MB max RAM
  // Posters are decoded at card size (about 0.35 MB each), so 200 fit the byte cap.
  PaintingBinding.instance.imageCache.maximumSize = 200;

  // Global Error Boundary & Crash Protection
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    debugPrint('FLauncher Error Boundary: ${details.exception}');
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    debugPrint('FLauncher Platform Error Boundary: $error');
    return true; // handled, don't crash process
  };

  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Material(
      color: const Color(0xFF0F0F0F),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.warning_amber_rounded,
                  color: Colors.amber, size: 48),
              const SizedBox(height: 12),
              const Text(
                'Something went wrong',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                details.exceptionAsString(),
                style: const TextStyle(color: Colors.white70, fontSize: 11),
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  };

  final sharedPreferences = await SharedPreferences.getInstance();
  FrozenMovieSources.panSou.load(sharedPreferences);
  await QualityPreference.load(sharedPreferences);
  unawaited(QualityPreference.readDevice(sharedPreferences));
  final fLauncherChannel = FLauncherChannel();
  final fLauncherDatabase = FLauncherDatabase(connect());

  runApp(MultiProvider(providers: [
    Provider<SharedPreferences>.value(value: sharedPreferences),
    ChangeNotifierProvider(create: (_) => MovieWatchStateStore(sharedPreferences)),
    ChangeNotifierProvider(create: (context) => WatchlistStore(sharedPreferences,context.read<MovieWatchStateStore>())),
    ChangeNotifierProvider(create: (context) => PlaybackController(sharedPreferences,context.read<MovieWatchStateStore>(), watchlist: context.read<WatchlistStore>())..quark.relay.load(), lazy: false),
    Provider(create: (_) => FongMiSearch(channel: fLauncherChannel)),
    ChangeNotifierProvider(
        create: (_) => Personalization(sharedPreferences), lazy: false),
    ChangeNotifierProvider(
        // Not needed for the first frame: start once the home screen is up.
        create: (_) => BilibiliRecommendations()
          ..enabled = DiscoveryHub.bilibiliVisibleIn(sharedPreferences)
          ..refreshAfterStartup(), lazy: false),
    ChangeNotifierProvider(create: (_) => DockService(sharedPreferences)),
    ChangeNotifierProvider(create: (_) => LocalMetadataIndex()..initialize()),
    ChangeNotifierProvider(create: (_) => DiscoveryHub(sharedPreferences)),
    ChangeNotifierProvider(
        create: (_) => DiscoveryService()..initialize(), lazy: false),
    Provider<FollowUpCheck>(
        create: (context) => FollowUpCheck(context.read<PlaybackController>(),
            context.read<DiscoveryService>(), sharedPreferences),
        dispose: (_, check) => check.dispose(), lazy: false),
    Provider<BackupService>(
      create: (_) => BackupService(fLauncherDatabase, sharedPreferences),
    ),
    ChangeNotifierProvider(
        create: (_) => SettingsService(sharedPreferences), lazy: false),
    ChangeNotifierProvider(
        create: (_) => AppsService(fLauncherChannel, fLauncherDatabase)),
    ChangeNotifierProvider(create: (_) => LauncherState()),
    ChangeNotifierProvider(
        create: (_) => NotificationsService(fLauncherChannel)),
  ], child: FLauncherApp()));
}

