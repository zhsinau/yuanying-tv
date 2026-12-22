import 'dart:async';
import 'pansou.dart';
import 'search_trace.dart';

/// Admission only. Never cancels an in-flight request or owns cloud receipts.
class PlaybackPriority {
  static final shared = PlaybackPriority();
  static final _background = Object();
  static final _deadline = Object();
  T withDeadline<T>(PriorityDeadline deadline,T Function() action)=>runZoned(action,zoneValues:{_deadline:deadline});
  final Stopwatch Function() _stopwatch;
  final Stopwatch _clock;
  PlaybackPriority({Stopwatch Function()? stopwatch})
      : _stopwatch=stopwatch??Stopwatch.new,_clock=(stopwatch??Stopwatch.new)()..start();
  final _changes = <void Function()>{};
  final _leases = <Object>{};
  final _renew = <void Function()>{};
  final _waiters = <Completer<void>>{};
  bool _safe = false;
  int _stableSamples = 0, activeBackground = 0, _paused = 0;
  int? _blockedAt;
  int _parked=0;
  static const idleBackgroundLimit=16;
  bool get background => Zone.current[_background] == true;
  bool get protected => _leases.isNotEmpty && !_safe;
  int get pausedMs => _paused + (_blockedAt == null ? 0 : _clock.elapsedMilliseconds - _blockedAt!);
  T inBackground<T>(T Function() action) => runZoned(action, zoneValues: {_background:true});
  T essential<T>(T Function() action) => runZoned(action, zoneValues: {_background:false});
  void _changed() {
    if(protected || _parked>0) {_blockedAt ??= _clock.elapsedMilliseconds;}
    else if(_blockedAt!=null) {_paused+=_clock.elapsedMilliseconds-_blockedAt!;_blockedAt=null;}
    for(final f in _changes.toList()) {f();}
    for(final w in _waiters.toList()) {if(!w.isCompleted)w.complete();}
  }
  void Function() begin() {
    final id=Object();_leases.add(id);_safe=false;_stableSamples=0;_changed();
    searchTrace('playbackPriority',{'event':'protect','leases':_leases.length,'background':activeBackground});
    var done=false;
    // Lost UI/native callbacks must not freeze background work permanently.
    late Timer watchdog; late void Function() release;
    void renew(){watchdog.cancel();watchdog=Timer(const Duration(seconds:90),release);}
    release=(){if(done)return;done=true;watchdog.cancel();_renew.remove(renew);_leases.remove(id);if(_leases.isEmpty){_safe=false;_stableSamples=0;}_changed();};
    watchdog=Timer(const Duration(seconds:90),release);_renew.add(renew);
    return release;
  }
  Future<T> user<T>(Future<T> Function() action) async {
    final release=begin();try{return await essential(action);}finally{release();}
  }
  void observe({required bool ready,required int bufferedMs,required bool disrupted,bool paused=false,bool terminal=false}) {
    if(_leases.isEmpty)return;
    for(final renew in _renew.toList()){renew();}
    if(terminal){_safe=true;_stableSamples=10;}
    else if(paused && !disrupted){_safe=true;_stableSamples=10;}
    else if(disrupted || !ready || bufferedMs<15000){_safe=false;_stableSamples=0;}
    else {_stableSamples++;_safe=_stableSamples>=3;}
    _changed();
  }
  Future<void Function()> admit(Cancellation? token) async {
    if(!background)return (){};
    final budget=Zone.current[_deadline] as PriorityDeadline?;
    var parked=false;
    final waiting=Completer<void>();
    void abort(){if(!waiting.isCompleted)waiting.complete();}
    token?.attach(abort);
    try {
      while(true){
        token?.check();
        // Idle: search sources and share inspection run together (8 share
        // workers plus the sources' own requests). Playback limits unchanged.
        final limit=_leases.isEmpty?idleBackgroundLimit:(_stableSamples<10?1:2);
        if(!protected && activeBackground<limit)break;
        if(!parked){budget?.pause();parked=true;_parked++;_changed();}
        final changed=Completer<void>();_waiters.add(changed);
        try{await Future.any([changed.future,waiting.future]);}finally{_waiters.remove(changed);}
      }
      token?.check();activeBackground++;
      var done=false;
      return (){if(done)return;done=true;activeBackground--;_changed();};
    } finally {if(parked){budget?.resume();_parked--;_changed();}token?.detach(abort);}
  }
  /// Background preflight is read-only: wait before starting its own recovery clock.
  Future<T> readOnly<T>(Cancellation token,Future<T> Function() action) async {
    final release=await admit(token);
    try {token.check();return await essential(action);} finally {release();}
  }
  PriorityDeadline deadline(Duration duration,void Function() expire) => PriorityDeadline(this,duration,expire,background);
}

/// Source discovery budgets exclude playback admission pauses, not network IO.
class PriorityDeadline {
  final PlaybackPriority owner;
  final void Function() expire;
  final bool pausable;
  final Stopwatch _clock;
  Duration remaining;
  Timer? _timer;
  bool _done=false;
  int _pauses=0;
  void pause(){_pauses++;_change();}
  void resume(){if(_pauses>0)_pauses--;_change();}
  PriorityDeadline(this.owner,this.remaining,this.expire,this.pausable):_clock=owner._stopwatch(){owner._changes.add(_change);_change();}
  void _change(){
    if(_done)return;
    if(_clock.isRunning){remaining-= _clock.elapsed;_clock..stop()..reset();}
    _timer?.cancel();
    if(pausable && (owner.protected || _pauses>0))return;
    _clock.start();_timer=Timer(remaining.isNegative?Duration.zero:remaining,(){cancel();expire();});
  }
  void cancel(){if(_done)return;_done=true;_timer?.cancel();owner._changes.remove(_change);}
}

class DiscoveryClock {
  final PlaybackPriority _owner;
  final Stopwatch _clock;
  final int _paused;
  DiscoveryClock({PlaybackPriority? priority})
      : _owner=priority??PlaybackPriority.shared,
        _clock=(priority??PlaybackPriority.shared)._stopwatch()..start(),
        _paused=(priority??PlaybackPriority.shared).pausedMs;
  Duration get elapsed => Duration(milliseconds:(_clock.elapsedMilliseconds-(_owner.pausedMs-_paused)).clamp(0,1<<40));
}