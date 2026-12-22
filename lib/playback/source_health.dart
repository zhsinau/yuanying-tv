import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One search attempt or share check, as kept for the health page.
class SourceOutcome {
  /// ok, empty or fail.
  final String state;
  final int ms;
  final int at;
  const SourceOutcome(this.state, this.ms, this.at);
  Map<String, dynamic> toJson() => {'s': state, 'ms': ms, 'at': at};
  static SourceOutcome? fromJson(Object? v) {
    if (v is! Map) return null;
    final s = v['s'], ms = v['ms'], at = v['at'];
    if (s is! String || ms is! int || at is! int) return null;
    return SourceOutcome(s, ms, at);
  }
}

class SourceHealth {
  final String id;
  final List<SourceOutcome> searches;
  int liveShares, deadShares;
  SourceHealth(this.id, this.searches, {this.liveShares = 0, this.deadShares = 0});

  int get attempts => searches.length;
  int get answered => searches.where((o) => o.state != 'fail').length;
  int get withResults => searches.where((o) => o.state == 'ok').length;
  double? get successRate => attempts == 0 ? null : answered / attempts;
  int? get medianMs {
    final ms = [for (final o in searches) if (o.state != 'fail') o.ms]..sort();
    return ms.isEmpty ? null : ms[ms.length ~/ 2];
  }
  double? get liveRate {
    final total = liveShares + deadShares;
    return total == 0 ? null : liveShares / total;
  }
  DateTime? get lastAt => searches.isEmpty
      ? null
      : DateTime.fromMillisecondsSinceEpoch(searches.last.at);
  /// Down: the last three attempts all failed.
  bool get down =>
      searches.length >= 3 && searches.reversed.take(3).every((o) => o.state == 'fail');
}

/// Rolling per-source statistics shown under Settings, replacing the weekly
/// manual check of which public search sources still work. Local only.
class SourceHealthStore extends ChangeNotifier {
  /// The live app's store, for sessions created without the controller.
  static SourceHealthStore? shared;
  static const _key = 'search.sourceHealth.v1';
  static const window = 20;
  final SharedPreferences? _prefs;
  final DateTime Function() _now;
  final _sources = <String, SourceHealth>{};
  bool _loaded = false, _saveQueued = false;

  SourceHealthStore(this._prefs, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  void _load() {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = _prefs?.getString(_key);
      if (raw == null) return;
      final data = jsonDecode(raw);
      if (data is! Map) return;
      data.forEach((id, v) {
        if (id is! String || v is! Map) return;
        final list = [
          for (final o in (v['o'] as List? ?? const [])) SourceOutcome.fromJson(o)
        ].whereType<SourceOutcome>().toList();
        _sources[id] = SourceHealth(id, list,
            liveShares: v['live'] is int ? v['live'] : 0,
            deadShares: v['dead'] is int ? v['dead'] : 0);
      });
    } catch (_) {
      _sources.clear();
    }
  }

  List<SourceHealth> get sources {
    _load();
    return _sources.values.toList()..sort((a, b) => a.id.compareTo(b.id));
  }

  SourceHealth _of(String id) {
    _load();
    return _sources.putIfAbsent(id, () => SourceHealth(id, []));
  }

  /// [state]: ok (returned shares), empty (answered, nothing) or fail.
  void recordSearch(String id, String state, int ms) {
    final h = _of(id);
    h.searches.add(SourceOutcome(state, ms, _now().millisecondsSinceEpoch));
    if (h.searches.length > window) h.searches.removeRange(0, h.searches.length - window);
    _changed();
  }

  void recordShare(String id, {required bool live}) {
    final h = _of(id);
    if (live) {
      h.liveShares++;
    } else {
      h.deadShares++;
    }
    // Keep the ratio recent: halve both once the sample grows large.
    if (h.liveShares + h.deadShares > 400) {
      h.liveShares ~/= 2;
      h.deadShares ~/= 2;
    }
    _changed();
  }

  void _changed() {
    notifyListeners();
    if (_saveQueued || _prefs == null) return;
    _saveQueued = true;
    // Coalesce a burst of updates into one write, without a timer.
    scheduleMicrotask(() async {
      _saveQueued = false;
      await _prefs.setString(_key, jsonEncode({
        for (final h in _sources.values)
          h.id: {
            'o': [for (final o in h.searches) o.toJson()],
            'live': h.liveShares,
            'dead': h.deadShares
          }
      }));
    });
  }
}
