import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'search_trace.dart';

/// Whether a run of failures was the copies or the whole home network.
///
/// Asked only once every copy has failed, never per failure, so playback
/// does not wait on it. Android's own view comes first (free): lost at any
/// moment since the round began, or not reaching the internet now, is an
/// outage. Otherwise a 2 s connection to the Quark API host decides.
class NetworkHealth {
  static final shared = NetworkHealth();
  static const _native = MethodChannel('ltv/playback');

  /// Test seam: replaces the whole judgement.
  @visibleForTesting
  Future<bool> Function(int since)? outageOverride;

  final _restored = StreamController<void>.broadcast();
  /// Fires when Android reports the internet back after a loss.
  Stream<void> get restored => _restored.stream;
  void notifyRestored() {
    searchTrace('networkRestored', const {});
    _restored.add(null);
  }

  int now() => DateTime.now().millisecondsSinceEpoch;

  Future<bool> outageSince(int since) async {
    final override = outageOverride;
    if (override != null) return override(since);
    if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
    var system = 'unknown';
    try {
      final row = await _native.invokeMapMethod<String, dynamic>('networkState', {'since': since});
      if (row?['disturbed'] == true) {
        searchTrace('networkCheck', {'system': 'disturbed'});
        return true;
      }
      if (row != null) system = 'ok';
    } catch (_) {}
    var up = false;
    try {
      final socket = await Socket.connect('drive-pc.quark.cn', 443, timeout: const Duration(seconds: 2));
      socket.destroy();
      up = true;
    } catch (_) {}
    searchTrace('networkCheck', {'system': system, 'probe': up});
    return !up;
  }

  /// Undo the unreachable-server records an outage left since [since].
  Future<void> forgetSince(int since) async {
    if (outageOverride != null || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      await _native.invokeMethod('forgetUnreachable', {'since': since});
    } catch (_) {}
  }
}
