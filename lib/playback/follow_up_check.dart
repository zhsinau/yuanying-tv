import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/discovery_service.dart';
import 'playback_controller.dart';
import 'playback_priority.dart';
import 'search_trace.dart';

/// Looks for new episodes of shows being followed, in the background.
///
/// Strict on purpose, so it adds little work:
/// - only series and variety shows still airing whose every prepared episode
///   this profile has already finished (caught up);
/// - only when TMDB reports an aired episode the catalogue lacks (without TMDB
///   data at most once a day per show);
/// - starts 90 s after launch or wake, one show at a time, at background
///   priority (it yields to playback), and never while a show's page is open.
class FollowUpCheck with WidgetsBindingObserver {
  final PlaybackController controller;
  final DiscoveryService discovery;
  final SharedPreferences preferences;
  Timer? _timer;
  bool _running = false, _disposed = false;
  DateTime? _lastRun;
  static const startDelay = Duration(seconds: 90);

  FollowUpCheck(this.controller, this.discovery, this.preferences) {
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer(startDelay, _run);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || _running || _timer != null) return;
    if (_lastRun != null && DateTime.now().difference(_lastRun!) < const Duration(minutes: 30)) return;
    _timer = Timer(startDelay, _run);
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }

  String _key(String id) => 'followup.v1:$id';

  Future<void> _run() async {
    _timer = null;
    if (_running || _disposed) return;
    _running = true;
    var checked = 0, ran = 0;
    try {
      await for (final (key, smart) in controller.savedSmartPlans()) {
        if (_disposed) return;
        if (!smart.followUpCandidate) continue;
        checked++;
        final last = DateTime.tryParse(preferences.getString(_key(key)) ?? '');
        final since = last == null ? null : DateTime.now().difference(last);
        if (since != null && since < const Duration(hours: 6)) continue;
        bool? aired;
        if (smart.target.contentType == 'variety') {
          aired = smart.followUpAired(airLabels: await discovery.varietyAirLabels(smart.target));
        } else {
          aired = smart.followUpAired(tmdbShow: await discovery.tmdbShow(smart.target));
        }
        // Unknown on TMDB: at most once a day.
        if (aired == false || (aired == null && since != null && since < const Duration(hours: 24))) continue;
        await preferences.setString(_key(key), DateTime.now().toIso8601String());
        ran++;
        await PlaybackPriority.shared.inBackground(() => smart.followUp()).catchError((Object _) {});
        await Future<void>.delayed(const Duration(seconds: 20));
      }
    } finally {
      _running = false;
      _lastRun = DateTime.now();
      searchTrace('followUpCheck', {'candidates': checked, 'ran': ran});
    }
  }
}
