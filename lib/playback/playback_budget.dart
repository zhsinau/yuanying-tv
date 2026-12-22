import 'dart:async';

/// One shared block, not a whole movie/Range. Tests may shorten these limits.
class PlaybackTiming {
  final Duration demand, speculative, attempt;
  final List<Duration> backoff;
  const PlaybackTiming(
      {this.demand = const Duration(seconds: 30),
      this.speculative = const Duration(seconds: 25),
      this.attempt = const Duration(seconds: 25),
      this.backoff = const [
        Duration(milliseconds: 250),
        Duration(milliseconds: 500),
        Duration(seconds: 1),
        Duration(milliseconds: 1500),
        Duration(seconds: 2),
        Duration(seconds: 2)
      ]});
}

class BlockBudget {
  final PlaybackTiming timing;
  final Stopwatch clock = Stopwatch()..start();
  final Completer<void> expired = Completer<void>();
  Timer? _timer;
  bool required = false;
  int attempts = 0;
  int _deadline = 0;
  BlockBudget(this.timing, {bool required = false}) {
    _arm(timing.speculative);
    if (required) promote();
  }
  void _arm(Duration duration) {
    _timer?.cancel();
    _deadline = clock.elapsedMicroseconds + duration.inMicroseconds;
    _timer = Timer(duration, () {
      if (!expired.isCompleted) expired.complete();
    });
  }

  void promote() {
    if (required || expired.isCompleted) return;
    required = true;
    _arm(timing.demand);
  }

  Duration get remaining =>
      Duration(microseconds: _deadline - clock.elapsedMicroseconds);
  void check() {
    if (expired.isCompleted || remaining <= Duration.zero)
      throw TimeoutException('block-budget');
  }

  Future<T> wait<T>(Future<T> operation) {
    check();
    return Future.any([
      operation,
      expired.future.then<T>((_) => throw TimeoutException('block-budget'))
    ]);
  }

  bool get canRetry =>
      required &&
      attempts < 7 &&
      remaining > Duration.zero &&
      !expired.isCompleted;
  void dispose() => _timer?.cancel();
}
