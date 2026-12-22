import 'dart:async';
import 'dart:io';
import 'pansou.dart';
import 'resource.dart';

/// One retry for the whole preparation, not one retry at each network layer.
class ShortRequestRecovery {
  final Cancellation parent;
  final Cancellation token = Cancellation();
  final Duration limit;
  late final Timer _deadline;
  bool _expired = false;
  int retries = 0;
  final _clock = Stopwatch()..start();
  ShortRequestRecovery(this.parent, {this.limit = const Duration(seconds: 30)}) {
    parent.attach(token.cancel);
    _deadline = Timer(limit, () { _expired = true; token.cancel(); });
  }
  static bool network(Object e) => e is SocketException || e is TimeoutException ||
      e is PlaybackFailure && const ['NETWORK_FAILED', 'NETWORK_TIMEOUT',
        'TIMEOUT', 'BODY_INTERRUPTED'].contains(e.kind);
  void check() {
    parent.check();
    if (_expired) throw const PlaybackFailure('PREFLIGHT_TIMEOUT');
    token.check();
  }
  Future<T> stage<T>(Future<T> Function() operation,
      {bool Function(Object)? recoverable}) async {
    while (true) {
      check();
      try {
        final value = await operation().timeout(limit - _clock.elapsed, onTimeout: () {
          _expired = true; token.cancel();
          throw const PlaybackFailure('PREFLIGHT_TIMEOUT');
        });
        check();
        return value;
      } catch (e) {
        check();
        if (retries >= 1 || !(recoverable ?? network)(e)) rethrow;
        retries++;
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
  }
  void close() { _deadline.cancel(); parent.detach(token.cancel); token.cancel(); }
}
