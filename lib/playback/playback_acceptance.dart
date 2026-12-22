import 'dart:async';
import 'dart:io';

/// Acceptance-build-only instrumentation. No media/credential serialization.
/// The cursor is proxy-delivered bytes, NOT the player's decoded playhead.
class PlaybackAcceptance {
  final clock = Stopwatch()..start();
  final void Function(String, Map<String, dynamic>) event;
  final upstreamAborts = <void Function()>{};
  final _buckets = <int, int>{};
  final _events = <Map<String,dynamic>>[];
  Timer? _outageTimer;
  int _outageUntil = 0;
  int receivedBytes = 0, verifiedBytes = 0, localBytes = 0;
  int hits = 0, misses = 0, completedBlocks = 0;
  int? cursor, cursorRequest, cursorGeneration;
  bool disposed = false;
  PlaybackAcceptance(this.event);
  void trace(String name, Map<String,dynamic> fields) {
    if (_events.length >= 128) _events.removeAt(0);
    _events.add({'elapsedMs':clock.elapsedMilliseconds,'event':name,
      for(final e in fields.entries)
        if(e.value is int || e.value is bool ||
            (['session','reason','kind'].contains(e.key) && e.value is String &&
            RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(e.value))) e.key:e.value});
  }
  List<Map<String,dynamic>> get events => List.unmodifiable(_events);
  bool get blocked => !disposed && clock.elapsedMilliseconds < _outageUntil;
  void checkUpstream() {
    if (blocked) throw const SocketException('acceptance-upstream-outage');
  }
  void receive(int bytes) {
    receivedBytes += bytes;
    final second = clock.elapsedMilliseconds ~/ 1000;
    _buckets[second] = (_buckets[second] ?? 0) + bytes;
    _buckets.removeWhere((key, _) => key < second - 60);
  }
  void verified(int bytes) { verifiedBytes += bytes; completedBlocks++; }
  void delivered(int endExclusive, int bytes, int request, int generation,
      {bool cursorEligible=true}) {
    localBytes += bytes;
    if(cursorEligible) {
      cursor = endExclusive;
      cursorRequest = request; cursorGeneration = generation;
    }
  }
  void outage(int milliseconds) {
    if (disposed || milliseconds < 0 || milliseconds > 60000) {
      throw ArgumentError('invalid duration');
    }
    _outageTimer?.cancel();
    _outageUntil = clock.elapsedMilliseconds + milliseconds;
    event(milliseconds == 0 ? 'injection_stop' : 'injection_start',
        {'durationMs': milliseconds});
    if (milliseconds > 0) {
      // Abort upstream sockets only; subscribers, local HTTP and cache survive.
      for (final abort in List.of(upstreamAborts)) { abort(); }
      _outageTimer = Timer(Duration(milliseconds: milliseconds), () {
        _outageUntil = 0;
        event('injection_stop', {'reason': 'AUTO_RESTORE'});
      });
    }
  }
  Map<String, dynamic> snapshot() {
    final second = clock.elapsedMilliseconds ~/ 1000;
    // Last five COMPLETED 1s buckets, excludes the partial current second.
    final elapsedSeconds = second < 5 ? second : 5;
    final bytes = _buckets.entries.where((e) =>
        e.key >= second - elapsedSeconds && e.key < second)
        .fold<int>(0, (sum, e) => sum + e.value);
    return {
      'elapsedMs': clock.elapsedMilliseconds,
      'upstreamReceivedBytes': receivedBytes,
      'upstreamVerifiedBytes': verifiedBytes,
      'upstreamWindowBytes': bytes,
      'upstreamWindowMs': elapsedSeconds * 1000,
      'upstreamWindowBps': elapsedSeconds == 0 ? 0 : bytes * 8 ~/ elapsedSeconds,
      'localDeliveredBytes': localBytes,
      'cacheHits': hits, 'cacheMisses': misses,
      'completedBlocks': completedBlocks,
      'cursor': cursor, 'cursorRequest': cursorRequest,
      'cursorGeneration': cursorGeneration,
      'cursorMeaning': 'PROXY_DELIVERY_NOT_DECODED_PLAYHEAD',
      'injectionActive': blocked,
      'injectionRemainingMs': blocked ? _outageUntil - clock.elapsedMilliseconds : 0,
    };
  }
  void dispose() {
    disposed = true; _outageTimer?.cancel(); _outageUntil = 0;
    upstreamAborts.clear();
  }
}
