import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'search_trace.dart';

/// Shares that Quark reported as gone (token 404). Search sources keep
/// returning the same dead links for days, and each costs a 1-7 s token round
/// trip, so discovery skips them for [ttl].
///
/// Only a short hash of the share id is stored, never the link itself.
class DeadShareRegistry {
  static const _key = 'search.deadShares.v1';
  static const ttl = Duration(days: 7);
  static const capacity = 3000;
  final SharedPreferences? _prefs;
  final DateTime Function() _now;
  Map<String, int>? _entries;
  bool _dirty = false;

  DeadShareRegistry(this._prefs, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  Map<String, int> get _map {
    if (_entries != null) return _entries!;
    final out = <String, int>{};
    try {
      final raw = _prefs?.getString(_key);
      if (raw != null) {
        final data = jsonDecode(raw);
        if (data is Map) {
          final cutoff = _now().subtract(ttl).millisecondsSinceEpoch;
          data.forEach((k, v) {
            if (k is String && v is int && v > cutoff) out[k] = v;
          });
        }
      }
    } catch (_) {
      // Unreadable record: start empty, nothing depends on it.
    }
    return _entries = out;
  }

  bool isDead(String shareId) {
    final at = _map[searchShareKey(shareId)];
    if (at == null) return false;
    if (_now().millisecondsSinceEpoch - at > ttl.inMilliseconds) {
      _map.remove(searchShareKey(shareId));
      _dirty = true;
      return false;
    }
    return true;
  }

  void markDead(String shareId) {
    final m = _map;
    m.remove(searchShareKey(shareId));
    m[searchShareKey(shareId)] = _now().millisecondsSinceEpoch;
    while (m.length > capacity) {
      m.remove(m.keys.first);
    }
    _dirty = true;
  }

  int get size => _map.length;

  Future<void> flush() async {
    if (!_dirty || _prefs == null) return;
    _dirty = false;
    await _prefs.setString(_key, jsonEncode(_map));
  }
}
