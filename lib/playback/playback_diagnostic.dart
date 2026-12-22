import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'fault_evidence_relay.dart';

/// Best-effort, bounded telemetry. Only explicitly named numeric/enum fields
/// survive. URLs, filenames, headers and exception messages are never accepted.
class PlaybackDiagnostic {
  final Future<Directory> directory;
  final int segmentBytes, segments;
  final _queue = <String>[];
  Timer? _timer;
  Future<void> _writing = Future.value();
  bool _flushing = false;
  bool _closed = false;
  int dropped = 0;
  final evidence=FaultEvidenceRelay();
  late final passiveArchive=PassiveStageArchive(directory);
  PlaybackDiagnostic(this.directory,
      {this.segmentBytes = 2 * 1024 * 1024, this.segments = 4}) {
    // Observe directory discovery failures immediately, even before first flush.
    unawaited(directory.then<void>((_) {}, onError: (Object _) {}));
  }
  static String identity(String value) =>
      sha256.convert(utf8.encode(value)).toString().substring(0, 24);

  /// Dedicated memory/seal lane: never enters legacy relay, files or FaultStore.
  bool recordPassive(String event, Map<String, dynamic> fields) {
    try {
      if (_closed || !event.startsWith('passive_') || !_safeString(event)) return false;
      final row = <String, dynamic>{'event': event, 'time': DateTime.now().millisecondsSinceEpoch};
      for (final e in fields.entries) {
        if(e.key=='media'&&(e.value is! String||!RegExp(r'^[a-f0-9]{24}$').hasMatch(e.value as String)))return false;
        if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,62}$').hasMatch(e.key) ||
            RegExp(r'cookie|token|account|url|uri|password|filename|fid', caseSensitive: false).hasMatch(e.key)) return false;
        if (e.value is int || e.value is bool ||
            (const {'session','kind','phase','reason','coverage','media'}.contains(e.key) && e.value is String && _safeString(e.value as String))) {
          row[e.key] = e.value;
        } else { return false; }
      }
      // Native snapshot() has an 80-field bound. Reject rather than silently truncate.
      if (row.length > 70) return false;
      return passiveArchive.add(row);
    } catch (_) { return false; }
  }
  static const _fields = {
    'session', 'task', 'errorClass', 'causeAvailable',
    'nativeTimeMs',
    'resultCode',
    'firstMediaWaitMs',
    'firstMediaRequested',
    'firstLocalByteDelivered',
    'playerStateObservable',
    'request', 'lastSentMs', 'phase', 'phaseMs', 'queued', 'upstreamWaiting', 'validQueued', 'cancelledQueued', 'blockPhase', 'validResponses',
    'generation',
    'block',
    'start',
    'end',
    'sent',
    'attempt',
    'remainingMs',
    'delayMs',
    'status',
    'kind',
    'reason',
    'positionMs',
    'durationMs',
    'resumeMs',
    'hasPosition',
    'completed',
    'media',
    'hits',
    'waitMs',
    'bytes',
    'cacheBytes',
    'cacheCapacityBytes',
    'cachedBlocks',
    'contiguousForwardBytes',
    'contiguousEndExclusive',
    'elapsedMs',
    'upstreamReceivedBytes',
    'upstreamVerifiedBytes',
    'upstreamWindowBytes',
    'upstreamWindowMs',
    'upstreamWindowBps',
    'localDeliveredBytes',
    'cacheHits',
    'cacheMisses',
    'completedBlocks',
    'cursor',
    'cursorRequest',
    'cursorGeneration',
    'injectionActive',
    'injectionRemainingMs',
    'pendingRequired',
    'pendingSpeculative',
    'runningPrefetch',
    'windowAnchor',
    'responses',
    'closed',
    'enabled',
    'intervalsTruncated'
  };
  static bool _safeString(String value) =>
      value.length <= 80 && RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value);
  void record(String event, Map<String, dynamic> fields) {
    if (_closed || !_safeString(event)) return;
    final row = <String, dynamic>{
      'time': DateTime.now().millisecondsSinceEpoch,
      'event': event
    };
    fields.forEach((key, value) {
      if (_fields.contains(key) &&
          (value is bool ||
              value is int ||
              (value is String && _safeString(value)))) row[key] = value;
    });
    if(fields['stackFrames'] is List){row['stackFrames']=(fields['stackFrames'] as List).whereType<String>().where((f)=>RegExp(r'^[A-Za-z0-9_.$<>:-]{1,180}$').hasMatch(f)).take(32).toList();}
    evidence.record(row);
    if(FaultEvidenceRelay.compiledEnabled && FaultEvidenceRelay.blocks.contains(event))return;
    if (_queue.length >= 256) {
      _queue.removeAt(0);
      dropped++;
    }
    _queue.add('${jsonEncode(row)}\n');
    _timer ??= Timer(const Duration(seconds: 1), () {
      _timer = null;
      unawaited(flush());
    });
  }

  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    if (_queue.isEmpty || _flushing) return _writing;
    final batch = List<String>.of(_queue);
    _queue.clear();
    _flushing = true;
    return _writing = _writing.then((_) async {
      try {
        final root = await directory;
        await root.create(recursive: true);
        for (final line in batch) {
          if (utf8.encode(line).length > segmentBytes) continue;
          final current = File('${root.path}/playback-0.jsonl');
          if (await current.exists() &&
              await current.length() + utf8.encode(line).length >
                  segmentBytes) {
            for (var i = segments - 1; i >= 1; i--) {
              final dst = File('${root.path}/playback-$i.jsonl');
              final src = File('${root.path}/playback-${i - 1}.jsonl');
              if (await dst.exists()) await dst.delete();
              if (await src.exists()) await src.rename(dst.path);
            }
          }
          await current.writeAsString(line,
              mode: FileMode.append, flush: false);
        }
      } catch (_) {
        /* Diagnostics must never change a playback outcome. */
      } finally {
        _flushing = false;
        if (!_closed && _queue.isNotEmpty)
          _timer ??= Timer(const Duration(seconds: 1), () {
            _timer = null;
            unawaited(flush());
          });
      }
    });
  }

  Future<void> close() async {
    await evidence.close();
    _closed = true;
    await flush();
    if (_queue.isNotEmpty) await flush();
  }
}

/// One capture per process, no media IO or MethodChannel calls. File IO occurs
/// only after stop; create-without-recursive refuses an existing capture.
class PassiveStageArchive {
  static const limit=2*1024*1024;
  static int _claimed=0,_completed=0;
  static bool eligible(int bytes)=>_claimed<2&&_completed==_claimed&&
    (bytes==PassiveStageProbe.targetBytes||bytes>=80000000000&&bytes<=100000000000);
  final Future<Directory> directory;
  final bool processGuard;
  final List<String> _lines=[];
  String state='IDLE',_session='';
  int bytes=0,rows=0,rejected=0,capture=0;
  Timer? _heartbeat;
  Future<void> sealed=Future.value();
  PassiveStageArchive(this.directory,{this.processGuard=true});
  void _status(){
    // Fixed-size enum/numeric status only. Never uses legacy diagnostic relay.
    try{print('LTV_PASSIVE_STATUS capture=$capture state=$state rows=$rows bytes=$bytes rejected=$rejected');}catch(_){}
  }
  bool add(Map<String,dynamic> row){
    try{
      if(state=='SEALED'&&row['event']=='passive_begin'&&row['session']!=_session){state='IDLE';bytes=0;rows=0;rejected=0;}
      if(state=='IDLE'){
        if(row['event']!='passive_begin'||(processGuard&&(_claimed>=2||_claimed!=_completed)))return false;
        capture=processGuard?++_claimed:1;
        final s=row['session'];if(s is! String||!RegExp(r'^[a-f0-9]{48}$').hasMatch(s)){state='ERROR';return false;}
        _session=s;state='BUFFERING';_status();
        _heartbeat=Timer.periodic(const Duration(seconds:5),(_)=>_status());
      }
      if(state!='BUFFERING'||row['session']!=_session)return false;
      final line='${jsonEncode({...row,'sequence':rows})}\n';
      final size=utf8.encode(line).length;
      if(bytes+size>limit){rejected++;state='ERROR';_lines.clear();_heartbeat?.cancel();_status();return false;}
      _lines.add(line);bytes+=size;rows++;
      if(row['event']=='passive_stop'){
        state='SEALING';_heartbeat?.cancel();_status();
        sealed=_seal(); // deliberately unawaited by playback/close paths
      }
      return true;
    }catch(_){rejected++;state='ERROR';_heartbeat?.cancel();_status();return false;}
  }
  Future<void> _seal()async{
    try{
      final parent=await directory;
      await parent.create(recursive:true);
      final base=Directory('${parent.path}/passive-stage-8227');await base.create(recursive:true);
      final root=Directory('${base.path}/capture-$capture');
      // A concurrent creator or pre-existing (also failed) capture is refused.
      if(await FileSystemEntity.type(root.path,followLinks:false)!=FileSystemEntityType.notFound)throw StateError('capture-exists');
      await root.create();
      await File('${root.path}/capture.lock').create(exclusive:true);
      final data=utf8.encode(_lines.join());_lines.clear();
      final hash=sha256.convert(data).toString();
      final tmp=File('${root.path}/data.tmp');
      await tmp.writeAsBytes(data,flush:true);await tmp.rename('${root.path}/data.jsonl');
      final manifest={'schema':1,'state':'SEALED','session':_session,'capture':capture,'rows':rows,'bytes':bytes,'sha256':hash,'rejected':rejected};
      final seal=File('${root.path}/seal.tmp');
      await seal.writeAsString(jsonEncode(manifest),flush:true);await seal.rename('${root.path}/seal.json');
      state='SEALED';if(processGuard)_completed=capture;_status();
    }catch(_){_lines.clear();state='ERROR';_status();}
  }
}

class _PassiveSpan {
  bool requiredQueued = false;
  final int id, born;
  final String kind;
  final Map<String, int> links;
  final bool selected;
  String phase;
  int since, bytes = 0, lastBody = -1;
  bool cancelledSeen = false;
  final spent = <String, int>{};
  _PassiveSpan(this.id, this.kind, this.born, this.phase, this.links, this.selected) : since = born;
}

class _PassiveKind {
  int created = 0, ended = 0, success = 0, failed = 0, cancelled = 0;
  int candidates = 0, selected = 0, denied = 0;
  int operationSuccess = 0, operationFailed = 0;
}

class _PassiveLevel {
  int value = 0, maxValue = 0, last = 0, area = 0;
  void integrate(int now) { area += value * (now - last); last = now; }
}

class _PassiveDistribution {
  int count = 0, sumUs = 0, maxUs = 0;
  final bins = List<int>.filled(8, 0);
  void add(int us) {
    count++; sumUs += us; if (us > maxUs) maxUs = us;
    const limits = [1000, 10000, 100000, 500000, 1000000, 5000000, 30000000];
    var i = 0; while (i < limits.length && us >= limits[i]) { i++; }
    bins[i]++;
  }
}

/// Launcher-only observer. No await, IO, URI, payload, account or application control.
/// A TASK ends at the actual Pool resource callback exit, not the outer subscriber.
/// Durations are per span. Level areas are slot-microseconds, never wall-time shares.
class PassiveStageProbe {
  static const compiledEnabled = bool.fromEnvironment('PASSIVE_STAGE_DIAGNOSTICS');
  static const targetBytes = int.fromEnvironment('PASSIVE_STAGE_TARGET_BYTES', defaultValue: 50810206197);
  static const maxOutputBytes = 2 * 1024 * 1024;
  static const reserveBytes = 256 * 1024;
  static const maxSpans = 512, maxSelected = 16, sampleEvery = 64;
  static const phases = ['POOL_QUEUE','DOWNLOAD_WAIT','COMMIT_WAIT','PRE_HEADERS','HEADERS',
    'FIRST_BODY_WAIT','BODY','VERIFY','COMMIT_QUEUE','COMMIT_CALLBACK','WRITE','RENAME',
    'REGISTERED_TAIL','CACHE_READ','BLOCK_WAIT','ADD_FLUSH','CLIENT_QUEUE','CLIENT_CALLBACK','POOL_CALLBACK',
    'ATTEMPT_ERROR','BACKOFF'];
  final String session;
  final String? mediaId;
  final int fileBytes;
  final bool Function(String, Map<String, dynamic>) emit;
  final int Function()? testClockUs;
  final int limitUs, outputLimit;
  final Stopwatch _clock = Stopwatch()..start();
  final _active = <int, _PassiveSpan>{};
  final _kinds = <String, _PassiveKind>{};
  final _levels = <String, _PassiveLevel>{};
  final _dist = <String, _PassiveDistribution>{};
  final _birthQuota = <String, int>{};
  Timer? _timer, _deadline;
  bool _live = true, _stopping = false;
  int _id = 0, _lastTick = -1, _lastBucket = -1, _selectedActive = 0;
  int outputBytes = 0, outputRows = 0, rejected = 0, observerErrors = 0;
  int bodyBytes = 0, lastBodyUs = -1;
  int spanDenied = 0, _previousSecondUs = 0, _previousBodyBytes = 0;
  final _previousBytes = <String,int>{};
  String stopReason = 'RUNNING';
  final Map<String, int> Function()? snapshot;
  Map<String, int> Function()? supplySnapshot;
  final int workerLimit;
  int _requiredQueued=0,_demandSince=0,_requiredTagIdleUs=0,_requiredTagIdleSlotUs=0,_supplyEvents=0;
  int? _recordAtUs,_stoppedAtUs;
  int phaseCode(int? id)=>_active[id]==null?-1:phases.indexOf(_active[id]!.phase);
  void _integrateDemand(){final n=nowUs,dt=n-_demandSince;final free=workerLimit-(_levels['poolHeld']?.value??0);
    if(_requiredQueued>0 && workerLimit>0 && free>0){_requiredTagIdleUs+=dt;_requiredTagIdleSlotUs+=dt*free;}_demandSince=n;}
  void promoteRequired(int? id){if(!_check())return;final s=_active[id];
    if(s!=null && s.kind=='TASK' && s.phase=='POOL_QUEUE' && !s.requiredQueued){_integrateDemand();s.requiredQueued=true;_requiredQueued++;}}
  void supplyEvent(String reason,Map<String,int> fields){
    if(!_check())return;if(_supplyEvents>=256){stop('PREFETCH_EVENT_LIMIT');return;}
    _supplyEvents++;_send('passive_prefetch_event',{'reason':reason,...fields});
  }
  void _supply(){
    _integrateDemand();final fields=<String,int>{'workerLimit':workerLimit,'requiredTagQueued':_requiredQueued,
      'requiredTagIdleUs':_requiredTagIdleUs,'requiredTagIdleSlotUs':_requiredTagIdleSlotUs,'prefetchEventCount':_supplyEvents};
    try{if(supplySnapshot!=null)fields.addAll(supplySnapshot!());}
    catch(_){observerErrors++;fields['supplySnapshotFailed']=1;if(!_stopping){stop('SUPPLY_SNAPSHOT_ERROR');return;}}
    _send('passive_supply',fields);
  }
  PassiveStageProbe({required this.session, required this.emit, this.snapshot,
    this.supplySnapshot,this.workerLimit=0,this.mediaId,this.fileBytes=0,
    this.testClockUs, bool automatic = true, Duration lifetime = const Duration(seconds: 180),
    this.outputLimit = maxOutputBytes}) : limitUs = lifetime.inMicroseconds.clamp(1, 180000000) {
    for (final k in ['TASK','ATTEMPT','COMMIT','READ','WAIT','FLUSH','CLIENT']) { _kinds[k] = _PassiveKind(); }
    for (final k in ['poolQueue','poolHeld','httpActive','bodyActive','commitQueue','commitActive','readActive','waitActive','flushActive','clientQueue','clientHeld']) { _levels[k] = _PassiveLevel(); }
    _send('passive_begin', {'sampleEvery':sampleEvery, 'maxSelected':maxSelected,
      'maxSpans':maxSpans,'limitUs':limitUs,'outputLimit':outputLimit,'initialInFlight':0,'elapsedUs':0,
      if(mediaId!=null)'media':mediaId,if(fileBytes>0)'fileBytes':fileBytes});
    if (automatic && _live) _timer = Timer.periodic(const Duration(seconds:1), (_) => tick());
    if (automatic && _live) _deadline = Timer(Duration(microseconds:limitUs), () => stop('TIME_LIMIT'));
  }
  int get nowUs => _stoppedAtUs ?? _recordAtUs ?? (testClockUs?.call() ?? _clock.elapsedMicroseconds).clamp(0,limitUs);
  bool get live => _live;
  bool get observing => _check();
  int get activeCount => _active.length;
  bool _check() {
    if (!_live) return false;
    if (nowUs >= limitUs) { stop('TIME_LIMIT'); return false; }
    return true;
  }
  void _send(String event, Map<String, dynamic> fields) {
    if (!_live && !_stopping) return;
    try {
      final row = {'session':session, 'elapsedUs':nowUs, ...fields};
      // Charge UTF8 +256 bytes: more than native timestamp, three relay counters
      // and JSONL separators can add. This budget is for new diagnostic rows.
      final charge = utf8.encode(jsonEncode({'event':event, ...row})).length + 256;
      final ceiling = event=='passive_stop' ? outputLimit : _stopping ? outputLimit-2048 : (outputLimit - reserveBytes).clamp(0, outputLimit);
      if (outputBytes + charge > ceiling) {
        rejected++;
        if (!_stopping) stop('OUTPUT_LIMIT');
        return;
      }
      outputBytes += charge; outputRows++;
      if (!emit(event,row)) { rejected++; if (!_stopping) stop('OUTPUT_REJECTED'); }
    } catch (_) { observerErrors++; if (!_stopping) stop('OBSERVER_ERROR'); }
  }
  int? begin(String kind, String phase, Map<String,int> links) {
    try {
      if (!_check()) return null;
      if (_active.length >= maxSpans) { spanDenied++; stop('ACTIVE_LIMIT'); return null; }
      final k = _kinds[kind]; if(k == null) { stop('INVALID_KIND'); return null; }
      k.created++;
      final bucket = nowUs ~/ 5000000;
      final quotaKey = '$kind:$bucket';
      _birthQuota.removeWhere((key, _) => !key.endsWith(':$bucket'));
      final candidate = (k.created - 1) % sampleEvery == 0;
      var selected = false;
      if(candidate) {
        k.candidates++;
        if (_selectedActive < maxSelected && (_birthQuota[quotaKey] ?? 0) < 2) {
          selected=true; k.selected++; _selectedActive++; _birthQuota[quotaKey]=(_birthQuota[quotaKey]??0)+1;
        } else { k.denied++; }
      }
      final id=++_id;
      final s=_PassiveSpan(id,kind,nowUs,phase,Map.unmodifiable(links),selected);_active[id]=s;
      if(kind=='TASK' && links['prefetch']==0){_integrateDemand();s.requiredQueued=true;_requiredQueued++;}
      if(selected)_send('passive_birth',{'kind':kind,'phase':phase,'span':id,'bornUs':s.born,...links});
      return id;
    } catch (_) { observerErrors++; stop('OBSERVER_ERROR'); return null; }
  }
  void phase(int? id, String phase) {
    try {
      if(!_check())return;final s=_active[id];if(s==null)return;
      if(s.requiredQueued && phase!='POOL_QUEUE'){_integrateDemand();s.requiredQueued=false;_requiredQueued--;}
      s.spent[s.phase]=(s.spent[s.phase]??0)+nowUs-s.since;s.phase=phase;s.since=nowUs;
    } catch (_) { observerErrors++;stop('OBSERVER_ERROR'); }
  }
  void body(int? id, int bytes) {
    // Hot path: primitive updates only. No timer checks, allocation or output.
    if(!_live || nowUs>=limitUs)return;
    final s=_active[id];if(s==null)return;
    final now=nowUs;
    if(s.phase=='FIRST_BODY_WAIT'){
      s.spent[s.phase]=(s.spent[s.phase]??0)+now-s.since;s.phase='BODY';s.since=now;
      final l=_levels['bodyActive']!;l.integrate(now);l.value++;if(l.value>l.maxValue)l.maxValue=l.value;
    }
    s.bytes+=bytes;s.lastBody=now;bodyBytes+=bytes;lastBodyUs=now;
  }
  void cancelled(int? id) { if(_live){final s=_active[id];if(s!=null)s.cancelledSeen=true;} }
  /// Observe the original Future without substituting it into the control path.
  /// Cancellation of its subscriber is a flag, not underlying completion.
  void followFlush(int? id, Future<dynamic> future) {
    if(!_live || id==null)return;
    unawaited(future.then<void>((_) {
      level('flushActive',-1);end(id,_active[id]?.cancelledSeen==true?'CANCELLED':'SUCCESS',operationResult:1);
    },onError:(Object _,StackTrace __){
      level('flushActive',-1);end(id,_active[id]?.cancelledSeen==true?'CANCELLED':'FAILED',operationResult:0);
    }));
  }
  void level(String name, int delta) {
    try {
      if(!_check())return;final l=_levels[name];if(l==null)return;
      if(name=='poolHeld')_integrateDemand();
      l.integrate(nowUs);l.value+=delta;if(l.value<0){stop('LEVEL_UNDERFLOW');return;}
      if(l.value>l.maxValue)l.maxValue=l.value;
    } catch (_) { observerErrors++;stop('OBSERVER_ERROR'); }
  }
  void end(int? id, String result, {int? operationResult}) {
    try {
      if(!_check())return;final s=_active.remove(id);if(s==null)return;
      if(s.requiredQueued){_integrateDemand();_requiredQueued--;}
      s.spent[s.phase]=(s.spent[s.phase]??0)+nowUs-s.since;
      final k=_kinds[s.kind]!;k.ended++;
      if(operationResult==1)k.operationSuccess++;
      if(operationResult==0)k.operationFailed++;
      if(result=='SUCCESS') { k.success++; } else if(result=='CANCELLED') { k.cancelled++; } else { k.failed++; }
      for(final e in s.spent.entries) {
        final key='${s.kind}:${e.key}:$result';(_dist[key]??=_PassiveDistribution()).add(e.value);
      }
      if(s.selected){
        _selectedActive--;
        _send('passive_end',{'kind':s.kind,'phase':s.phase,'reason':result,'span':s.id,
          'bornUs':s.born,'ageUs':nowUs-s.born,'bytes':s.bytes,'lastBodyUs':s.lastBody,
          'operationResult':operationResult??-1,...s.links,..._sampleStages(s)});
      }
    } catch (_) { observerErrors++;stop('OBSERVER_ERROR'); }
  }
  Map<String,int> _sampleStages(_PassiveSpan s) {
    final out=<String,int>{'stageCount':s.spent.length,'stageTruncated':s.spent.length>8?1:0};
    var i=0;for(final e in s.spent.entries.take(8)){
      out['s${i}Code']=phases.indexOf(e.key);out['s${i}Us']=e.value;i++;
    }return out;
  }
  void _distributions(String event, Map<String,_PassiveDistribution> source, {String? result}) {
    final groups=<String,List<MapEntry<String,_PassiveDistribution>>>{};
    for(final e in source.entries){final p=e.key.split(':');
      (groups['${p[0]}:${result??p[2]}']??=[]).add(MapEntry(p[1],e.value));
    }
    for(final g in groups.entries){
      final key=g.key.split(':');
      for(var base=0;base<g.value.length;base+=4){
        final row=<String,dynamic>{'kind':key[0],'phase':'PACKED','reason':key[1]};
        var n=0;
        for(final e in g.value.skip(base).take(4)){
          final d=e.value;row['c${n}Code']=phases.indexOf(e.key);row['c${n}Count']=d.count;
          row['c${n}SumUs']=d.sumUs;row['c${n}MaxUs']=d.maxUs;
          for(var j=0;j<8;j++)row['c${n}h$j']=d.bins[j];n++;
        }
        row['groups']=n;_send(event,row);
      }
    }
  }
  void _report(bool finalReport) {
    final now=nowUs;
    final occupancy=<String,dynamic>{'windowUs':now};
    for(final e in _levels.entries) { e.value.integrate(now);
      occupancy[e.key]=e.value.value;occupancy['${e.key}Max']=e.value.maxValue;occupancy['${e.key}SlotUs']=e.value.area;
    }
    _send('passive_occupancy',occupancy);
    for(final e in _kinds.entries) {
      final k=e.value;
      _send('passive_account',{'kind':e.key,'initialInFlight':0,'created':k.created,'ended':k.ended,
        'success':k.success,'failed':k.failed,'cancelled':k.cancelled,'inFlight':k.created-k.ended,
        'operationSuccess':k.operationSuccess,'operationFailed':k.operationFailed,
        'candidates':k.candidates,'selected':k.selected,'quotaDenied':k.denied,'sampleEvery':sampleEvery});
    }
    _distributions('passive_distribution',_dist);
    final open=<String,_PassiveDistribution>{};
    final censoredSpent=<String,_PassiveDistribution>{};
    for(final s in _active.values) {
      (open['${s.kind}:${s.phase}']??=_PassiveDistribution()).add(now-s.since);
      if(finalReport){for(final e in s.spent.entries){
        (censoredSpent['${s.kind}:${e.key}']??=_PassiveDistribution()).add(e.value);
      }}
      if(s.selected)_send(finalReport?'passive_censored':'passive_unfinished',{'kind':s.kind,'phase':s.phase,
        'span':s.id,'bornUs':s.born,'ageUs':now-s.born,'phaseAgeUs':now-s.since,
        'bytes':s.bytes,'lastBodyUs':s.lastBody,...s.links,..._sampleStages(s)});
    }
    _distributions('passive_distribution',censoredSpent,result:'CENSORED_COMPLETE_STAGE');
    _distributions('passive_open_distribution',open,result:finalReport?'RIGHT_CENSORED':'IN_FLIGHT');
  }
  void tick() {
    try {
      if(!_check())return;
      _recordAtUs=nowUs; // one coherent timestamp for deltas, supply and this bucket
      final second=nowUs~/1000000;if(second==_lastTick)return;_lastTick=second;
      final row=<String,dynamic>{'bodyBytes':bodyBytes,'lastBodyUs':lastBodyUs,'activeSpans':_active.length,
        'bodyDeltaBytes':bodyBytes-_previousBodyBytes,'deltaWindowUs':nowUs-_previousSecondUs,
        'outputBytes':outputBytes,'outputRows':outputRows,'outputRejected':rejected,'observerErrors':observerErrors};
      for(final e in _levels.entries) { e.value.integrate(nowUs);row[e.key]=e.value.value;row['${e.key}SlotUs']=e.value.area; }
      try{final extra=snapshot?.call();if(extra!=null){row.addAll(extra);
        for(final key in ['receivedBytes','verifiedBytes','deliveredBytes']){
          final value=extra[key];if(value!=null){row['${key}Delta']=value-(_previousBytes[key]??0);_previousBytes[key]=value;}
        }
      }}catch(_){observerErrors++;stop('SNAPSHOT_ERROR');return;}
      _previousBodyBytes=bodyBytes;_previousSecondUs=nowUs;
      _send('passive_second',row);
      _supply();
      final bucket=nowUs~/5000000;if(bucket!=_lastBucket){_lastBucket=bucket;_report(false);}
    } catch (_) { observerErrors++;stop('OBSERVER_ERROR'); }
    finally {_recordAtUs=null;}
  }
  void stop(String reason) {
    if(!_live || _stopping)return;
    _stoppedAtUs=nowUs; // every final row shares the actual observation cutoff
    _stopping=true;stopReason=reason;_timer?.cancel();_timer=null;_deadline?.cancel();_deadline=null;
    // The last integration is frozen at the observation boundary. Underlying IO
    // can continue after this; in-flight rows are right-censored, never successes.
    try{_supply();_report(true);_send('passive_stop',{'reason':reason,'activeSpans':_active.length,
      'outputBytes':outputBytes,'outputRows':outputRows,'outputRejected':rejected,'observerErrors':observerErrors,'spanDenied':spanDenied});}catch(_){observerErrors++;}
    _live=false;_stopping=false;_active.clear();
  }
}
