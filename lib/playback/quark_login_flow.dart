import 'pansou.dart';
import 'resource.dart';
import 'quark_resolver.dart';
import 'search_trace.dart';

/// One UI-owned round. No background service or shared cloud-operation retry.
class QuarkLoginFlow {
  final QuarkShareResolver quark;
  final Cancellation cancellation = Cancellation();
  final Duration interval, limit;
  QuarkLoginFlow(this.quark,
      {this.interval = const Duration(seconds: 3),
      this.limit = const Duration(minutes: 5)});
  Future<void> run(void Function(String phase, String? token) update) async {
    final clock = Stopwatch()..start();
    void state(String phase, [String? token]) {
      cancellation.check();
      searchTrace('quarkLogin',
          {'phase': phase, 'elapsedMs': clock.elapsedMilliseconds});
      update(phase, token);
    }

    String? token;
    var initialFailures = 0, waitingFailures = 0;
    try {
      while (token == null) {
        cancellation.check();
        state('generating');
        try {
          token = await quark.beginLogin(cancellation);
        } catch (e) {
          if (!_network(e) || ++initialFailures >= 3) rethrow;
          state('network_retry');
          await Future<void>.delayed(interval);
        }
      }
      state('waiting', token);
      while (clock.elapsed < limit) {
        await Future<void>.delayed(interval);
        cancellation.check();
        try {
          if (await quark.pollLogin(token, cancellation,
              onStage: (phase) => state(phase))) {
            state('complete');
            return;
          }
          waitingFailures = 0;
          state('waiting', token);
        } catch (e) {
          cancellation.check();
          if (!_network(e) || ++waitingFailures >= 6) rethrow;
          state('network_retry', token);
        }
      }
      throw const PlaybackFailure('LOGIN_EXPIRED');
    } finally {
      clock.stop();
    }
  }

  static bool _network(Object e) =>
      e is PlaybackFailure &&
      const ['NETWORK_FAILED', 'NETWORK_TIMEOUT'].contains(e.kind);
  void cancel() => cancellation.cancel();
}
