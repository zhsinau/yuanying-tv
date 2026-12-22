import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'resource.dart';

/// Bounded existing evidence relay. Never includes a filename, URL or credential.
Future<void> recordPreflightFailure(
    String identity, String phase, Object error, int elapsedMs) async {
  try {
    await const MethodChannel('ltv/playback').invokeMethod('evidenceBatch', [
      {
        'session':
            sha256.convert(utf8.encode(identity)).toString().substring(0, 48),
        'event': 'preflight_failure',
        'phase': phase,
        'kind': error is PlaybackFailure ? error.kind : 'NETWORK_FAILED',
        'elapsedMs': elapsedMs,
        'time': DateTime.now().millisecondsSinceEpoch,
      }
    ]);
  } catch (_) {
    /* Evidence failure cannot block playback or hide the original error. */
  }
}
