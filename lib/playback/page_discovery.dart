import 'playback_priority.dart';
import 'dart:async';
import 'pansou.dart';
import 'search_trace.dart';

/// One work/profile scope. Page leases never own cloud jobs or playback requests.
class PageDiscovery {
  final String work;
  final _owners = <Object>{};
  _ReadRun? _run;
  bool finished = false;
  bool wasCancelled = false;
  static int _sequence = 0, active = 0, draining = 0;
  PageDiscovery(String identity) : work = searchShareKey(identity);
  bool get hasConsumers => _owners.isNotEmpty || (_run?.independent ?? 0)>0;
  Duration get elapsed => _run?.clock.elapsed ?? Duration.zero;
  bool get running => _run != null && !_run!.token.cancelled;
  void _trace(String event, [_ReadRun? run, Object? owner]) =>
      searchTrace('discoveryLifecycle', {
        'event': event,
        'work': work,
        'request': run?.id,
        if (owner != null) 'owner': identityHashCode(owner),
        'owners': _owners.length,
        'active': active,
        'draining': draining,
        if (run?.cancelledAt != null)
          'releaseMs':
              DateTime.now().difference(run!.cancelledAt!).inMilliseconds
      });
  void attach(Object owner) {
    if (_owners.add(owner)) _trace('attach', null, owner);
  }

  void detach(Object owner) {
    if (!_owners.remove(owner)) return;
    _trace('detach', null, owner);
    if (_owners.isEmpty && (_run?.independent ?? 0) == 0) cancel();
  }

  void cancel() {
    final run = _run;
    if (run == null) return;
    _run = null;
    wasCancelled = true;
    active--;
    draining++;
    run.cancelledAt = DateTime.now();
    _trace('cancel_requested', run);
    run.token.cancel();
    run.cancelled.complete();
  }

  Future<void> run(Future<void> Function(Cancellation) action,
      {Object? owner}) async {
    if (owner != null && !_owners.contains(owner)) return;
    var run = _run;
    if (run == null) {
      run = _ReadRun(++_sequence);
      if (owner == null) run.independent++;
      _run = run;
      finished = false;
      wasCancelled = false;
      active++;
      final current = run;
      // Start after storing the run: synchronous callbacks can safely detach.
      current.done =
          Future<void>.sync(() => PlaybackPriority.shared.inBackground(() => action(current.token))).whenComplete(() {
        if (current.cancelledAt != null) draining--;
        if (identical(_run, current)) {
          _run = null;
          finished = true;
          active--;
        }
        _trace(current.token.cancelled ? 'released_cancelled' : 'released',
            current);
      });
      _trace('start', run);
    } else if (owner == null) {
      run.independent++;
    }
    try {
      await Future.any([run.done, run.cancelled.future]);
    } finally {
      if (owner == null) run.independent--;
      if (_owners.isEmpty && run.independent == 0 && identical(_run, run))
        cancel();
    }
  }
}

class _ReadRun {
  final clock = Stopwatch()..start();
  final int id;
  final token = Cancellation();
  final cancelled = Completer<void>();
  late Future<void> done;
  DateTime? cancelledAt;
  int independent = 0;
  _ReadRun(this.id);
}
