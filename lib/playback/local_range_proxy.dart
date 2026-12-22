import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:pool/pool.dart';
import 'pansou.dart';
import 'resource.dart';
import 'search_trace.dart';
import 'network_client.dart';
import 'playback_budget.dart';
import 'playback_diagnostic.dart';
import 'playback_acceptance.dart';

List<String> _diagnosticFrames(StackTrace stack)=>stack.toString().split('\n').map((line){
  final match=RegExp(r'^#\d+\s+([A-Za-z0-9_.$<>]+)').firstMatch(line.trim());
  final number=RegExp(r':(\d+):\d+\)?$').firstMatch(line.trim());
  final name=match?.group(1);return name==null?null:number==null?name:'$name:${number.group(1)}';
}).whereType<String>().take(32).toList();

class ResolvedMedia {
  final ShareFile file;
  final Uri upstream;
  final Map<String, String> headers;
  final Future<ResolvedMedia> Function(Cancellation) refresh;
  Uint8List? verifiedPrefix;
  ResolvedMedia(
      {required this.file,
      required this.upstream,
      required this.headers,
      required this.refresh});
  // Deliberately no serialization: signed URLs and credentials are ephemeral.
}

class ByteRange {
  final int start, end;
  const ByteRange(this.start, this.end);
  int get length => end - start + 1;
  static ByteRange parse(String? header, int total) {
    if (total <= 0) throw const PlaybackFailure('RANGE_INVALID');
    if (header == null) return ByteRange(0, total - 1);
    final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header);
    if (m == null || (m[1]!.isEmpty && m[2]!.isEmpty))
      throw const PlaybackFailure('RANGE_INVALID');
    if (m[1]!.isEmpty) {
      final suffix = int.tryParse(m[2]!) ?? 0;
      if (suffix <= 0) throw const PlaybackFailure('RANGE_INVALID');
      return ByteRange(max(0, total - suffix), total - 1);
    }
    final start = int.tryParse(m[1]!) ?? total;
    final end =
        m[2]!.isEmpty ? total - 1 : min(int.tryParse(m[2]!) ?? -1, total - 1);
    if (start >= total || end < start)
      throw const PlaybackFailure('RANGE_INVALID');
    return ByteRange(start, end);
  }
}

class _PendingBlock {
  final cancellation = Cancellation();
  final BlockBudget budget;
  _PendingBlock(PlaybackTiming timing, bool required) : budget = BlockBudget(timing, required:required);
  late Future<Uint8List> future;
  int users = 0, task = 0, generation = 0;
  final queuedMs = DateTime.now().millisecondsSinceEpoch;
  String phase = 'WORKER_QUEUE';
  int? passiveTask;
}

class _ObservedPrefetch {
  final int id,start,target,generation,born;
  int batch=0,batchStart=-1,batchBorn=0,expected=0,done=0,failed=0;
  final pending=<int,(int,int?,int)>{}; // offset -> original task, span, waiter birth
  _ObservedPrefetch(this.id,this.start,this.target,this.generation,this.born);
}

// One arrival identity, retained only by its existing Pool waiter or active handler.
class _ClientRequest {
  final int id;
  final Cancellation token = Cancellation();
  final void Function(String, Map<String, dynamic>) emit;
  int sent = 0, phaseAt = DateTime.now().millisecondsSinceEpoch;
  int? lastSent, start, end, block;
  String phase = 'CLIENT_QUEUE', cancelSource = 'NONE';
  String passiveResult = 'SUCCESS';
  bool firstWrite = false, firstSent = false, finished = false;
  void Function()? onCancel;
  _ClientRequest(this.id, this.emit);
  Map<String, dynamic> get fields => {'request':id, 'start':start, 'end':end,
    'sent':sent, 'lastSentMs':lastSent, 'phase':phase,
    'phaseMs':DateTime.now().millisecondsSinceEpoch-phaseAt, 'block':block};
  void stage(String value) { phase=value; phaseAt=DateTime.now().millisecondsSinceEpoch; }
  void cancel(String source) {
    if (finished || token.cancelled) return;
    cancelSource=source;
    emit('client_cancel', {...fields, 'reason':source});
    onCancel?.call();
    token.cancel();
  }
  void submitting() {
    if (!firstWrite) {
      firstWrite=true;
      emit('client_headers_submit', fields); // First add submits headers; not peer receipt.
    }
    stage('SOCKET_WRITE');
  }
  void delivered(int bytes) {
    sent+=bytes; lastSent=DateTime.now().millisecondsSinceEpoch;
    if (!firstSent) { firstSent=true; emit('client_first_data',fields); }
  }
}

/// A session owns all connections, chunks and workers. Seek cancels old forward
/// ranges and prefetch while preserving the playback lifetime and tail probes.
class PlaybackSession {
  static const chunkSize = bool.fromEnvironment('PLAYBACK_2MIB_CHUNKS')
      ? 2 * 1024 * 1024 : 512 * 1024;
  static const rollingPrefetchEnabled=bool.fromEnvironment('ROLLING_PREFETCH');
  final bool rollingPrefetch;
  final String id;
  final int cacheBytes, workers;
  PassiveStageProbe? passive;
  final _observedPrefetch=<int,_ObservedPrefetch>{};
  int _pfId=0,_pfBatch=0,_pfStarts=0,_pfEnds=0,_pfIgnored=0,_pfLastIgnoredOffset=-1,
    _pfLastEndUs=-1,_pfLastEndId=-1,_pfLastReason=0;
  final PlaybackTiming timing;
  final PlaybackDiagnostic? log;
  final Directory directory;
  final bool acceptanceEnabled;
  PlaybackAcceptance? acceptance;
  Timer? _acceptanceSample, _metricsExpiry;
  int _blockTask = 0;
  final Cancellation lifetime = Cancellation();
  final Pool _pool;
  final Pool _clients = Pool(3);
  Cancellation? _runningPrefetch;
  Future<void> _diskWrites = Future.value();
  final _chunks = <int, int>{};
  final _pendingBlocks = <int, _PendingBlock>{};
  final _responses = <HttpResponse>{};
  final _rangeTokens = <HttpResponse, Cancellation>{};
  final _idleUpstreamClients = <HttpClient>[];
  ResolvedMedia _media;
  Future<ResolvedMedia>? _refreshing;
  Cancellation? _refreshToken;
  int _refreshUsers = 0;
  Future<void>? _closing;
  int _windowGeneration = 0;
  int _requestNumber = 0, _queuedClients = 0, _cancelledQueued = 0;
  final _activeClients = <int, _ClientRequest>{};
  Timer? _clientSample;
  int _upstreamWaiting=0;
  void _sampleClients() {
    // At most three rows every five seconds; no per-byte or per-write logging.
    for (final r in _activeClients.values) {
      _event('client_wait_sample', {...r.fields, 'responses':_responses.length,'validResponses':_activeClients.values.where((r)=>!r.token.cancelled).length,
        'queued':_queuedClients,'validQueued':_queuedClients-_cancelledQueued,'cancelledQueued':_cancelledQueued,'upstreamWaiting':_upstreamWaiting,
        'blockPhase':_pendingBlocks[r.block]?.phase ?? 'CACHE_READ', 'pendingRequired':_pendingBlocks.values.where((p)=>p.budget.required).length});
    }
  }
  final _requiredFailures = <String, String>{};
  int? _failureOverflowGeneration;
  String? get failureKind {
    if(_failureOverflowGeneration==_windowGeneration)return 'EVIDENCE_OVERFLOW';
    final current=_requiredFailures.entries.where((e)=>e.key.startsWith('$_windowGeneration:'));
    return current.isEmpty ? null : current.first.value;
  }
  void _event(String event, Map<String,dynamic> fields) {
    final row={'session':id,'generation':_windowGeneration,...fields};
    log?.record(event,row);
    acceptance?.trace(event,row);
  }
  void _recovered(int block, int generation) {
    if(_requiredFailures.remove('$generation:$block')!=null) {
      diagnostics['recoveredFailures']=(diagnostics['recoveredFailures'] as int? ?? 0)+1;
      _event('block_recovered',{'block':block,'generation':generation});
    }
  }
  final diagnostics = <String, dynamic>{'upstreamRequests': 0};
  Cancellation _prefetch = Cancellation();
  int _anchor = 0, _bytes = 0;
  bool get closed => lifetime.cancelled;
  PlaybackSession(
      {required this.id,
      required ResolvedMedia media,
      required this.directory,
      this.acceptanceEnabled = false,
      this.log,
      this.timing = const PlaybackTiming(),
      this.workers = 16,
      this.cacheBytes = 1024 * 1024 * 1024,
      this.rollingPrefetch=rollingPrefetchEnabled,
      PassiveStageProbe? passiveProbe})
      : _media = media,
        _pool = Pool(workers) {
    if (![8, 16, 24, 32].contains(workers) ||
        ![256, 512, 1024, 2048].contains(cacheBytes ~/ 1024 ~/ 1024))
      throw ArgumentError('Unsupported playback limits');
    passive = passiveProbe ?? (PassiveStageProbe.compiledEnabled && log != null &&
        PassiveStageArchive.eligible(total) ? PassiveStageProbe(session:id,
          emit:log!.recordPassive, snapshot:_passiveSnapshot,workerLimit:workers,supplySnapshot:_supplySnapshot,
          mediaId:PlaybackDiagnostic.identity(_media.file.identity.id),fileBytes:total) : null);
    if(passiveProbe!=null)passiveProbe.supplySnapshot=_supplySnapshot;
    if (acceptanceEnabled || const bool.fromEnvironment('PLAYBACK_DIAGNOSTIC_METRICS') || const bool.fromEnvironment('AUTO_FAULT_EVIDENCE')) {
      acceptance = PlaybackAcceptance(_event);
      _acceptanceSample = Timer.periodic(Duration(seconds: acceptanceEnabled ? 1 : const bool.fromEnvironment('AUTO_FAULT_EVIDENCE') ? 5 : 2), (_) {
        try {
          final row = acceptanceSnapshot();
          _event('cache_sample', {for (final e in row.entries)
            if (e.value is int || e.value is bool) e.key: e.value});
        } catch (_) { /* Sampling must never fail playback. */ }
      });
      if (!acceptanceEnabled && !const bool.fromEnvironment('AUTO_FAULT_EVIDENCE')) _metricsExpiry = Timer(const Duration(minutes: 15), () {
        _metricsExpiry?.cancel();
    _acceptanceSample?.cancel(); acceptance?.dispose(); acceptance=null;
      });
    }
  }
  Map<String,int> _passiveSnapshot() {
    // Walk only the contiguous front, with a fixed 128-block bound. Never scan
    // directories, sort the entire cache, or change the existing cache sampler.
    final a=acceptance;
    final cursor=a?.cursor;
    var end=cursor??0, walked=0;
    if(cursor!=null && a?.cursorGeneration==_windowGeneration){
      var base=(cursor~/chunkSize)*chunkSize;
      while(walked<128 && _chunks.containsKey(base) && base<=end){
        final length=_chunks[base]!;final next=base+length;
        if(next<=end)break;end=next;walked++;
        if(length<chunkSize)break;base+=chunkSize;
      }
    }
    return {'workers':workers,'cacheCapacityBytes':cacheBytes,'fileBytes':total,
      'receivedBytes':a?.receivedBytes??0,'verifiedBytes':a?.verifiedBytes??0,
      'deliveredBytes':a?.localBytes??0,'cacheBytes':_bytes,
      'cursor':cursor??-1,'cursorGeneration':a?.cursorGeneration??-1,
      'generation':_windowGeneration,'contiguousForwardBytes':cursor==null || a?.cursorGeneration!=_windowGeneration?-1:max(0,end-cursor),
      'pendingRequired':_pendingBlocks.values.take(128).where((p)=>p.budget.required).length,
      'pendingTruncated':_pendingBlocks.length>128?1:0,
      'frontTruncated':walked==128?1:0};
  }
  Map<String,int> _supplySnapshot(){
    final p=passive;final windows=_observedPrefetch.values;final w=windows.isEmpty?null:windows.last;
    final pending=w?.pending.entries.toList()??[]; // at most32, no cache scan
    final oldest=pending.isEmpty?null:pending.first;
    final liveRequiredQueued=_pendingBlocks.values.take(128).where((e)=>e.budget.required &&
      !e.cancellation.cancelled && !e.budget.expired.isCompleted && e.budget.remaining>Duration.zero && p?.phaseCode(e.passiveTask)==0).length;
    return {'pfMode':rollingPrefetch?1:0,'pfActiveWindows':windows.length,'pfCurrentRunning':identical(_runningPrefetch,_prefetch)?1:0,
      'pfAnyRunning':_runningPrefetch==null?0:1,'requiredLiveQueued':liveRequiredQueued,'requiredQueueTruncated':_pendingBlocks.length>128?1:0,
      'pfStarts':_pfStarts,'pfEnds':_pfEnds,'pfIgnoredRunning':_pfIgnored,
      'pfLastIgnoredOffset':_pfLastIgnoredOffset,'pfLastEndUs':_pfLastEndUs,'pfLastEndId':_pfLastEndId,'pfLastReason':_pfLastReason,
      'pfWindow':w?.id??-1,'pfStart':w?.start??-1,'pfTarget':w?.target??-1,'pfGeneration':w?.generation??-1,
      'pfWindowAgeUs':w==null?0:(p?.nowUs??w.born)-w.born,'pfBatch':w?.batch??-1,'pfBatchStart':w?.batchStart??-1,
      'pfBatchAgeUs':w==null||w.batch==0?0:(p?.nowUs??w.batchBorn)-w.batchBorn,
      'pfExpected':w?.expected??0,'pfDone':w?.done??0,'pfFailed':w?.failed??0,'pfPending':pending.length,
      'pfOldestBlock':oldest?.key??-1,'pfOldestTask':oldest?.value.$1??-1,
      'pfOldestTaskPhase':oldest==null?-1:p?.phaseCode(oldest.value.$2)??-1,
      'pfOldestWaiterAgeUs':oldest==null?0:(p?.nowUs??oldest.value.$3)-oldest.value.$3};
  }
  Map<String, dynamic> acceptanceSnapshot() {
    final probe = acceptance;
    if (probe == null) return {'enabled': false};
    final cursor = probe.cursor;
    var end = cursor ?? 0;
    if (cursor != null && probe.cursorGeneration == _windowGeneration) {
      var base = (cursor ~/ chunkSize) * chunkSize;
      while (_chunks.containsKey(base) && base <= end) {
        final next = base + _chunks[base]!;
        if (next <= end) break;
        end = next;
        if (_chunks[base]! < chunkSize) break;
        base += chunkSize;
      }
    }
    final offsets = _chunks.keys.toList()..sort();
    final intervals = <List<int>>[];
    for (final offset in offsets) {
      final endExclusive = offset + _chunks[offset]!;
      if (intervals.isNotEmpty && intervals.last[1] == offset) {
        intervals.last[1] = endExclusive;
      } else { intervals.add([offset, endExclusive]); }
    }
    return {...probe.snapshot(), 'enabled': true, 'generation': _windowGeneration,
      'cacheBytes': _bytes, 'cacheCapacityBytes': cacheBytes,
      'cachedBlocks': _chunks.length,
      'contiguousForwardBytes': cursor == null || probe.cursorGeneration != _windowGeneration ? null : max(0, end-cursor),
      'contiguousEndExclusive': cursor == null ? null : end,
      'cacheIntervals': intervals.take(64).toList(),
      'intervalsTruncated': intervals.length > 64,
      'pendingRequired': _pendingBlocks.values.where((p) => p.budget.required).length,
      'pendingSpeculative': _pendingBlocks.values.where((p) => !p.budget.required).length,
      'runningPrefetch': _runningPrefetch != null, 'windowAnchor': _anchor,
      'responses': _responses.length, 'closed': closed,
    };
  }
  int get total => _media.file.size;
  String get resourceId => _media.file.identity.id;
  File _chunkFile(int offset) => File('${directory.path}/$offset.chunk');
  Future<T> _await<T>(Future<T> operation, Cancellation token) async {
    final cancelled = Completer<T>();
    void abort() {
      if (!cancelled.isCompleted) {
        cancelled.completeError(const PlaybackFailure('CANCELLED'));
      }
    }

    lifetime.attach(abort);
    token.attach(abort);
    try {
      return await Future.any([operation, cancelled.future]);
    } finally {
      lifetime.detach(abort);
      token.detach(abort);
    }
  }

  Future<T> _budgetWait<T>(Future<T> work, Cancellation token, BlockBudget budget) =>
      _await(budget.wait(work), token);

  Future<ResolvedMedia> _refresh(ResolvedMedia snapshot, Cancellation token, BlockBudget budget) async {
    if (!identical(snapshot, _media)) return _media;
    if (_refreshing == null) {
      final c = Cancellation();
      _refreshToken = c;
      lifetime.attach(c.cancel);
      _refreshing = snapshot.refresh(c);
    }
    final pending = _refreshing!, c = _refreshToken!;
    _refreshUsers++;
    try {
      return await _budgetWait(pending, token, budget);
    } finally {
      _refreshUsers--;
      if (_refreshUsers == 0 && identical(_refreshing, pending)) {
        c.cancel(); lifetime.detach(c.cancel);
        _refreshing = null; _refreshToken = null;
      }
    }
  }

  Future<Uint8List> _download(int offset, Cancellation token, BlockBudget budget) async {
    var authRefreshed = false;
    // Keep telemetry tied to this block owner if a cancelled offset is replaced.
    final diagnosticBlock = _pendingBlocks[offset];
    Map<String,dynamic> blockFields() => {'task':diagnosticBlock?.task,'generation':diagnosticBlock?.generation,'block':offset};
    while (true) {
      lifetime.check(); token.check(); budget.check();
      budget.attempts++;
      final observed=passive?.begin('ATTEMPT','PRE_HEADERS',{'task':diagnosticBlock?.task??-1,
        'generation':diagnosticBlock?.generation??-1,'attempt':budget.attempts,'block':offset});
      passive?.level('httpActive',1);
      var observedResult='FAILED', observedBody=false;
      try {
      diagnosticBlock?.phase='UPSTREAM_CONNECT';
      _event('upstream_attempt',{...blockFields(),'attempt':budget.attempts,'remainingMs':budget.remaining.inMilliseconds});
      final snapshot = _media, end = min(offset + chunkSize - 1, total - 1);
      final client = _idleUpstreamClients.isNotEmpty ? _idleUpstreamClients.removeLast() :
          (playbackHttpClient()..connectionTimeout = const Duration(seconds:12)
            ..idleTimeout = const Duration(seconds:15)..autoUncompress=false);
      var reusable = false, aborted = false;
      void abort() { aborted=true;client.close(force:true); }
      final timedOut = Completer<void>();
      // The shared budget separately bounds this wait. A foreground subscriber
      // may promote speculative work without a stale speculative timer abort.
      final attemptLimit = timing.attempt;
      final timer = Timer(attemptLimit, () { if(!timedOut.isCompleted)timedOut.complete();abort(); });
      lifetime.attach(abort); token.attach(abort);
      _upstreamWaiting++;
      acceptance?.upstreamAborts.add(abort);
      Future<T> wait<T>(Future<T> work) => _budgetWait(Future.any([work,
        timedOut.future.then<T>((_)=>throw TimeoutException('attempt-budget'))]),token,budget);
      try {
        acceptance?.checkUpstream();
        diagnostics['upstreamRequests']=(diagnostics['upstreamRequests'] as int)+1;
        final request=await wait(client.getUrl(snapshot.upstream));
        snapshot.headers.forEach(request.headers.set);
        request.headers.set('Accept-Encoding','identity'); request.headers.set('Range','bytes=$offset-$end');
        diagnosticBlock?.phase='UPSTREAM_HEADERS';
        final response=await wait(request.close());
        passive?.phase(observed,'HEADERS');
        if(acceptance!=null) _event('upstream_headers',{...blockFields(),'status':response.statusCode,'attempt':budget.attempts});
        if([401,403,410].contains(response.statusCode)) {
          if(authRefreshed || budget.attempts>=7)throw const PlaybackFailure('RANGE_FAILED');
          abort();
          final fresh=await wait(_refresh(snapshot,token,budget));
          lifetime.check();token.check();budget.check();
          if(fresh.file.identity.id!=resourceId || fresh.file.size!=total)throw const PlaybackFailure('RESOURCE_CHANGED');
          _media=fresh;authRefreshed=true;
          continue;
        }
        diagnostics['lastStatus']=response.statusCode;
        if(response.statusCode!=206 || response.headers.value('content-range')!='bytes $offset-$end/$total' ||
            response.contentLength!=end-offset+1) {
          diagnostics['rangeFailure']={'status':response.statusCode,'contentLength':response.contentLength,
            'expectedLength':end-offset+1,'contentRangeMatches':response.headers.value('content-range')=='bytes $offset-$end/$total'};
          throw const PlaybackFailure('RANGE_FAILED');
        }
        diagnosticBlock?.phase='UPSTREAM_DATA';
        passive?.phase(observed,'FIRST_BODY_WAIT');
        final builder=BytesBuilder(copy:false);
        await wait(response.forEach((chunk){
          lifetime.check();token.check();budget.check();
          if(!diagnostics.containsKey('firstUpstreamByteEpochMs')) {
            diagnostics['firstUpstreamByteEpochMs']=DateTime.now().millisecondsSinceEpoch;
            searchTrace('playStartup',{'stageName':'T5_first_media_byte','sessionId':id});
          }
          builder.add(chunk);
          observedBody=true;
          passive?.body(observed,chunk.length);
          acceptance?.receive(chunk.length);
          if(builder.length>end-offset+1)throw const PlaybackFailure('RANGE_FAILED');
        }));
        if(observedBody){passive?.level('bodyActive',-1);observedBody=false;}
        if(builder.length!=end-offset+1)throw const PlaybackFailure('RANGE_FAILED');
        passive?.phase(observed,'VERIFY');
        budget.check();
        acceptance?.verified(builder.length);
        if(acceptance!=null) _event('block_verified',{...blockFields(),'bytes':builder.length});
        reusable=true;
        observedResult='SUCCESS';
        return builder.takeBytes();
      } on PlaybackFailure catch(e, stack) {
        if(acceptance!=null) _event('upstream_failure',{...blockFields(),'attempt':budget.attempts,'kind':e.kind,'errorClass':'PlaybackFailure','stackFrames':_diagnosticFrames(stack)});
        rethrow;
      }
      catch(e, stack) {
        if(observedBody){passive?.level('bodyActive',-1);observedBody=false;}
        passive?.phase(observed,'ATTEMPT_ERROR');
        lifetime.check();token.check();
        diagnostics['transportFailureType']=e.runtimeType.toString();
        if(acceptance!=null) _event('upstream_failure',{...blockFields(),'attempt':budget.attempts,'kind':e is TimeoutException?'TIMEOUT':'TRANSPORT','errorClass':e.runtimeType.toString(),'stackFrames':_diagnosticFrames(stack)});
        if(e is SocketException)diagnostics['socketErrorCode']=e.osError?.errorCode;
        if(!budget.canRetry || !(e is SocketException || e is HttpException || e is TimeoutException)) {
          throw const PlaybackFailure('RANGE_FAILED');
        }
        abort();
        diagnostics['transportRetries']=(diagnostics['transportRetries'] as int? ?? 0)+1;
        diagnosticBlock?.phase='UPSTREAM_BACKOFF';
        passive?.phase(observed,'BACKOFF');
        final delay=timing.backoff[min(budget.attempts-1,timing.backoff.length-1)];
        _event('transport_retry',{...blockFields(),'attempt':budget.attempts,'delayMs':delay.inMilliseconds,'kind':e is TimeoutException?'TIMEOUT':'TRANSPORT'});
        try { await _budgetWait(Future<void>.delayed(delay),token,budget); }
        on TimeoutException { throw const PlaybackFailure('RANGE_FAILED'); }
      } finally {
        _upstreamWaiting--;
        timer.cancel();lifetime.detach(abort);token.detach(abort);
        acceptance?.upstreamAborts.remove(abort);
        if(reusable && !aborted && !closed && !token.cancelled && !budget.expired.isCompleted)_idleUpstreamClients.add(client);
        else abort();
      }
      } finally {
        if(observedBody)passive?.level('bodyActive',-1);
        passive?.level('httpActive',-1);
        passive?.end(observed,token.cancelled || lifetime.cancelled?'CANCELLED':observedResult);
      }
    }
  }

  Future<Uint8List> _block(int offset, Cancellation token,
      {bool prefetch = false, int requestId = -1}) async {
    lifetime.check();
    token.check();
    if (_chunks.containsKey(offset)) {
      final observed=passive?.begin('READ','CACHE_READ',{'block':offset,'generation':_windowGeneration,'request':requestId,'prefetch':prefetch?1:0});
      passive?.level('readActive',1);
      var observedResult='FAILED';
      try {
        if (acceptance != null) acceptance!.hits++;
        _event('cache_hit',{'block':offset});
        final bytes=await _chunkFile(offset).readAsBytes();
        observedResult='SUCCESS';return bytes;
      } on FileSystemException {
        final removed = _chunks.remove(offset);
        _bytes -= removed ?? 0;
      } finally {passive?.level('readActive',-1);passive?.end(observed,observedResult);}
    }
    if (acceptance != null) acceptance!.misses++;
    // Download a block once. Each range/prefetch subscribes independently;
    // cancelling one subscriber never cancels another subscriber's block.
    var pending = _pendingBlocks[offset];
    if (pending == null || pending.cancellation.cancelled) {
      pending = _PendingBlock(timing, !prefetch);
      final entry = pending, owner = entry.cancellation;
      entry.task=++_blockTask;entry.generation=_windowGeneration;
      entry.passiveTask=passive?.begin('TASK','POOL_QUEUE',{'task':entry.task,'generation':entry.generation,'block':offset,'prefetch':prefetch?1:0});
      passive?.level('poolQueue',1);
      Map<String,dynamic> blockFields() => {'block':offset,'task':entry.task,'generation':entry.generation,'elapsedMs':DateTime.now().millisecondsSinceEpoch-entry.queuedMs};
      _pendingBlocks[offset] = entry;
      if (acceptance != null) _event('block_queued', {...blockFields(),'reason':prefetch?'SPECULATIVE':'REQUIRED'});
      entry.future = _budgetWait(_pool.withResource(() async {
        passive?.level('poolQueue',-1);passive?.level('poolHeld',1);
        passive?.phase(entry.passiveTask,'DOWNLOAD_WAIT');
        var taskResult='FAILED';
        try {
        if (acceptance != null) _event('worker_start', {...blockFields(),'reason':entry.budget.required?'REQUIRED':'SPECULATIVE'});
        lifetime.check();
        owner.check();
        entry.budget.check();
        final bytes = await _download(offset, owner, entry.budget);
        lifetime.check();
        owner.check();
        entry.phase='CACHE_COMMIT';
        passive?.phase(entry.passiveTask,'COMMIT_WAIT');
        final commit=passive?.begin('COMMIT','COMMIT_QUEUE',{'task':entry.task,'generation':entry.generation,'block':offset});
        passive?.level('commitQueue',1);
        await (_diskWrites =
            _diskWrites.catchError((Object _) {}).then((_) async {
          passive?.level('commitQueue',-1);passive?.level('commitActive',1);
          passive?.phase(commit,'COMMIT_CALLBACK');
          var commitResult='FAILED';
          try {
          lifetime.check();
          owner.check();
          if (!_chunks.containsKey(offset)) {
            final file = _chunkFile(offset),
                staging = File('${_chunkFile(offset).path}.tmp');
            passive?.phase(commit,'WRITE');
            await staging.writeAsBytes(bytes, flush: false);
            passive?.phase(commit,'RENAME');
            lifetime.check();
            owner.check();
            await staging.rename(file.path);
            _chunks[offset] = bytes.length;
            _bytes += bytes.length;
            passive?.phase(commit,'REGISTERED_TAIL');
            if (acceptance != null) _event('cache_commit', {...blockFields(),'bytes':bytes.length});
            await _evict();
          }
          commitResult='SUCCESS';
          } finally {
            passive?.level('commitActive',-1);
            passive?.end(commit,owner.cancelled || lifetime.cancelled?'CANCELLED':commitResult);
          }
        }));
        taskResult='SUCCESS';
        return bytes;
        } finally {
          // This is INSIDE the real Pool callback. A timed-out outer waiter
          // cannot prematurely report callback exit or free an observed slot.
          passive?.level('poolHeld',-1);
          passive?.end(entry.passiveTask,owner.cancelled || lifetime.cancelled?'CANCELLED':taskResult);
        }
      }), owner, entry.budget);
      void remove() {
        entry.budget.dispose();
        if (identical(_pendingBlocks[offset], entry)) {
          _pendingBlocks.remove(offset);
        }
      }

      unawaited(
          entry.future.then((_) {
            if (acceptance != null) _event('block_complete', {...blockFields(),'reason':entry.budget.required?'REQUIRED':'SPECULATIVE'});
            remove();
          }, onError: (Object _) {
            if (acceptance != null) _event('block_not_completed', {...blockFields(),'reason':owner.cancelled?'CANCELLED':entry.budget.required?'REQUIRED_FAILED':'SPECULATIVE_FAILED'});
            remove();
          }));
    }
    final entry = pending;
    if (!prefetch) {entry.budget.promote();passive?.promoteRequired(entry.passiveTask);}
    entry.users++;
    try {
      return await _await(entry.future, token);
    } finally {
      entry.users--;
      if (entry.users == 0) {
        entry.cancellation.cancel();
        if (identical(_pendingBlocks[offset], entry)) {
          _pendingBlocks.remove(offset);
        }
      }
    }
  }

  Future<void> _evict() async {
    // Keep a forward window; far behind or beyond the window leaves first.
    final offsets = _chunks.keys.toList()
      ..sort((a, b) => (b - _anchor).abs().compareTo((a - _anchor).abs()));
    for (final offset in offsets) {
      if (_bytes <= cacheBytes) break;
      _bytes -= _chunks.remove(offset) ?? 0;
      try {
        await _chunkFile(offset).delete();
      } catch (_) {}
    }
  }

  void seek(int offset, {HttpResponse? keepResponse}) {
    _event('seek',{'block':offset,'reason':'WINDOW_REPLACED'});
    _windowGeneration++;
    if (closed) return;
    _prefetch.cancel();
    _prefetch = Cancellation();
    _anchor = offset;
    // Old forward ranges must release their client slots on a distant seek.
    // Tail probes are not in this map. The playback lifetime remains intact.
    for (final entry in List.of(_rangeTokens.entries)) {
      if (identical(entry.key, keepResponse)) continue;
      _activeClients.values.where((r)=>identical(r.token,entry.value)).forEach((r)=>r.cancel('SEEK_CANCELLED'));
      entry.value.cancel();
      _abortResponse(entry.key);
    }
  }

  void prefetchFrom(int offset) {
    if (closed || identical(_runningPrefetch, _prefetch)) {
      if(!closed && passive?.live==true){_pfIgnored++;_pfLastIgnoredOffset=offset;}
      return;
    }
    final token = _prefetch;
    _runningPrefetch = token;
    final probe=passive;
    _ObservedPrefetch? observed;
    if(probe?.observing==true){
      if(_observedPrefetch.length>=4){probe!.stop('PREFETCH_WINDOW_LIMIT');}
      else {
        observed=_ObservedPrefetch(++_pfId,offset,min(total,offset+cacheBytes),_windowGeneration,probe!.nowUs);
        _observedPrefetch[observed.id]=observed;_pfStarts++;
        probe.supplyEvent('START',{'window':observed.id,'start':offset,'target':observed.target,'generation':_windowGeneration,
          'previousEndId':_pfLastEndId,'previousEndUs':_pfLastEndUs});
      }
    }
    if (acceptance != null) _event('prefetch_start', {'start':offset,'end':min(total,offset+cacheBytes)});
    unawaited(() async {
      var observedReason=1; // 1 FINISHED,2 CANCELLED,3 FAILED; observer cutoff is censored
      try {
        if(rollingPrefetch){
          await _prefetchRolling(offset,token,probe,observed);
        }else{
        for (var start = (offset ~/ chunkSize) * chunkSize;
            start < min(total, offset + cacheBytes);
            start += workers * chunkSize) {
          lifetime.check();
          token.check();
          final w=observed;
          if(probe?.observing==true && w!=null){
            w.batch=++_pfBatch;w.batchStart=start;w.batchBorn=probe!.nowUs;
            w.expected=0;w.done=0;w.failed=0;w.pending.clear();
            probe.supplyEvent('BATCH_START',{'window':w.id,'batch':w.batch,'start':start,'target':w.target,'generation':w.generation});
          }
          var observedBatchSuccess=false;
          try {
          await Future.wait(List.generate(workers, (i) => start + i * chunkSize)
              .where((p) => p < total && p < offset + cacheBytes)
              .map((p) {
                final future=_block(p, token, prefetch: true);
                if(probe?.observing==true && w!=null){
                  w.expected++;final task=_pendingBlocks[p];w.pending[p]=(task?.task??-1,task?.passiveTask,probe!.nowUs);
                  unawaited(future.then<void>((_){if(probe.observing){w.pending.remove(p);w.done++;}},onError:(Object _,StackTrace __){if(probe.observing){w.pending.remove(p);w.failed++;}}));
                }
                return future; // preserve original Future, never substitute observer chain
              }));
          observedBatchSuccess=true;
          } finally {
            if(probe?.observing==true && w!=null){probe!.supplyEvent('BATCH_END',{'window':w.id,'batch':w.batch,
              'expected':w.expected,'done':w.done,'failed':w.failed,'pending':w.pending.length,'success':observedBatchSuccess?1:0});}
          }
        }
        }
      } catch (_) {
        observedReason=token.cancelled?2:3;
        _event('prefetch_end',{'reason':token.cancelled?'WINDOW_CANCELLED':'PREFETCH_FAILED'});
      }
      finally {
        final w=observed;
        if(w!=null){
          if(probe?.observing==true){observedReason=token.cancelled?2:observedReason;
            _pfEnds++;_pfLastEndUs=probe!.nowUs;_pfLastEndId=w.id;_pfLastReason=observedReason;
            probe.supplyEvent('END',{'window':w.id,'generation':w.generation,'endReason':observedReason});}
          _observedPrefetch.remove(w.id);
        }
        if (acceptance != null) _event('prefetch_released', {'reason':token.cancelled?'WINDOW_CANCELLED':'WINDOW_FINISHED'});
        // An older cancelled window must not release a newer window's marker.
        if (identical(_runningPrefetch, token)) _runningPrefetch = null;
      }
    }());
  }

  // Keep the existing fixed forward-window/capacity and real Pool. Each lane
  // replaces its completed subscriber immediately; it never owns a new permit.
  // Data still goes through _block, serialized commit and the original eviction.
  Future<void> _prefetchRolling(int offset,Cancellation token,PassiveStageProbe? probe,_ObservedPrefetch? w)async{
    var next=(offset~/chunkSize)*chunkSize;
    final end=min(total,offset+cacheBytes);
    Object? failure;StackTrace? failedStack;
    if(probe?.observing==true&&w!=null){
      w.batch=++_pfBatch;w.batchStart=next;w.batchBorn=probe!.nowUs;
      probe.supplyEvent('BATCH_START',{'window':w.id,'batch':w.batch,'start':next,'target':end,'generation':w.generation,'mode':1});
    }
    Future<void> lane()async{
      while(failure==null&&next<end){
        final block=next;next+=chunkSize;
        try{
          lifetime.check();token.check();
          final future=_block(block,token,prefetch:true);
          if(probe?.observing==true&&w!=null){
            w.expected++;final task=_pendingBlocks[block];w.pending[block]=(task?.task??-1,task?.passiveTask,probe!.nowUs);
          }
          await future;
          if(probe?.observing==true&&w!=null){w.pending.remove(block);w.done++;}
        }catch(e,stack){
          if(probe?.observing==true&&w!=null&&w.pending.remove(block)!=null)w.failed++;
          failure??=e;failedStack??=stack;
        }
      }
    }
    try{
      await Future.wait(List.generate(workers,(_)=>lane()));
      if(failure!=null)Error.throwWithStackTrace(failure!,failedStack!);
    }finally{
      if(probe?.observing==true&&w!=null)probe!.supplyEvent('BATCH_END',{'window':w.id,'batch':w.batch,'expected':w.expected,
        'done':w.done,'failed':w.failed,'pending':w.pending.length,'success':failure==null?1:0,'mode':1});
    }
  }

  Future<void> serve(HttpRequest request) async {
    final number=++_requestNumber;
    final r=_ClientRequest(number,_event);
    final observed=passive?.begin('CLIENT','CLIENT_QUEUE',{'request':number,'generation':_windowGeneration});
    diagnostics['localRequests']=number;
    try { final range=ByteRange.parse(request.headers.value('range'),total); r.start=range.start;r.end=range.end; } on PlaybackFailure {}
    _event('client_arrival',r.fields);
    if(number<=12)searchTrace('proxyRequest',{'sessionId':id,'request':number,'number':number,'range':request.headers.value('range'),'active':_responses.length});
    var queued=false;
    r.onCancel=(){if(queued)_cancelledQueued++;};
    void ownerCancel(){r.cancel('SESSION_CANCELLED');_abortResponse(request.response);}
    lifetime.attach(ownerCancel);
    unawaited(request.response.done.then((_)=>r.cancel('RESPONSE_DONE'),onError:(Object _)=>r.cancel('RESPONSE_ERROR')));
    try {
      // Detect a seek before acquiring a client slot. Otherwise two abandoned
      // ranges can occupy both slots and prevent the new range from ever running.
      if (request.method == 'GET') {
        try {
          final range = ByteRange.parse(request.headers.value('range'), total);
          if (range.start < total - chunkSize * 2 &&
              (range.start - _anchor).abs() > workers * chunkSize * 2) {
            seek(range.start);
          }
        } on PlaybackFailure {}
      }
      lifetime.check(); r.token.check();
      // Pool waiters cannot be removed. Cancellation marks this waiter only;
      // a late grant must be released without entering the response handler.
      _queuedClients++; queued=true;
      passive?.level('clientQueue',1);
      _event('client_queued',{...r.fields,'queued':_queuedClients});
      await _clients.withResource(() async {
        passive?.level('clientQueue',-1);passive?.level('clientHeld',1);
        passive?.phase(observed,'CLIENT_CALLBACK');
        _queuedClients--;if(r.token.cancelled)_cancelledQueued--;queued=false;
        _event('client_granted',r.fields);
        if(number<=12)searchTrace('proxyGranted',{'sessionId':id,'number':number,'request':number});
        try {
          lifetime.check();r.token.check();
          _activeClients[number]=r;
          if(log!=null) _clientSample ??= Timer.periodic(const Duration(seconds:5),(_)=>_sampleClients());
          r.stage('RESPONSE_START');
          _event('client_response_start',r.fields);
          await _serve(request,r);
        } finally {
          _activeClients.remove(number);
          if(_activeClients.isEmpty){_clientSample?.cancel();_clientSample=null;}
          r.finished=true;
          passive?.level('clientHeld',-1);
        }
      });
      _event('client_slot_released',r.fields);
    } catch (_) {
      r.passiveResult=r.token.cancelled?'CANCELLED':'FAILED';
      _abortResponse(request.response);
      _event('client_ended',{...r.fields,'reason':r.cancelSource});
      // Pool.withResource releases in its finally before propagating errors.
      if(!queued && r.finished) _event('client_slot_released',r.fields);
    } finally {
      if(queued){_queuedClients--;if(r.token.cancelled)_cancelledQueued--;passive?.level('clientQueue',-1);}
      r.finished=true;r.onCancel=null;
      lifetime.detach(ownerCancel);
      passive?.end(observed,r.passiveResult);
    }
  }

  Future<void> _serve(HttpRequest request, _ClientRequest r) async {
    final response = request.response, token = r.token;
    final requestId=r.id;
    var generation=_windowGeneration, sent=0;
    int? waitingBlock;
    var outcome='UNKNOWN';
    _responses.add(response);
    // The arrival-time response.done observer cancels only this request.
    try {
      lifetime.check();
      if (!['GET', 'HEAD'].contains(request.method)) {
        outcome='METHOD_REJECTED';
        response.statusCode = 405;
        return;
      }
      ByteRange range;
      try {
        range = ByteRange.parse(request.headers.value('range'), total);
      } on PlaybackFailure {
        outcome='INVALID_RANGE';
        response.statusCode = 416;
        response.headers.set('Content-Range', 'bytes */$total');
        response.contentLength = 0;
        return;
      }
      final partial = request.headers.value('range') != null;
      response.statusCode = partial ? 206 : 200;
      response.bufferOutput = false;
      response.headers.set('Accept-Ranges', 'bytes');
      response.headers.set('Content-Type', 'application/octet-stream');
      response.contentLength = range.length;
      if (partial)
        response.headers
            .set('Content-Range', 'bytes ${range.start}-${range.end}/$total');
      if (request.method == 'HEAD') {outcome='HEAD_COMPLETE';return;}
      // Tail probes do not rotate the forward cache. Independent requests remain
      // valid even when a distant request replaces the speculative window.
      if (range.start < total - chunkSize * 2 &&
          (range.start - _anchor).abs() > workers * chunkSize * 2)
        seek(range.start, keepResponse: response);
      generation = _windowGeneration;
      _event('range_begin',{'request':requestId,'start':range.start,'end':range.end});
      final tailProbe = range.start >= total - chunkSize * 2;
      if (!tailProbe) _rangeTokens[response] = token;
      var deliveredEnd = range.start;
      final prefix = _media.verifiedPrefix;
      if (prefix != null && range.start < prefix.length) {
        deliveredEnd = min(prefix.length, range.end + 1);
        token.check();r.submitting();
        final flush=passive?.begin('FLUSH','ADD_FLUSH',{'request':requestId,'generation':generation,'block':range.start,'bytesPlanned':deliveredEnd-range.start});
        passive?.level('flushActive',1);
        var flushObserved=false;
        try {
          response.add(Uint8List.sublistView(prefix, range.start, deliveredEnd));
          final actualFlush=response.flush();passive?.followFlush(flush,actualFlush);flushObserved=true;
          await _await(actualFlush, token);
        } catch (_) {
          if(token.cancelled || closed)passive?.cancelled(flush);
          if(!flushObserved){passive?.level('flushActive',-1);passive?.end(flush,'FAILED',operationResult:0);}
          rethrow;
        }
        sent+=deliveredEnd-range.start;r.delivered(deliveredEnd-range.start);
        acceptance?.delivered(deliveredEnd, deliveredEnd-range.start, requestId,generation,
          cursorEligible:!tailProbe && generation==_windowGeneration);
        _recordFirstLocalByte();
        if (deliveredEnd > range.end) {outcome='COMPLETE';return;}
      }
      for (var base = (range.start ~/ chunkSize) * chunkSize;
          base <= range.end;
          ) {
        lifetime.check();
        token.check();
        // The verified header lets the demuxer request its tail/index before
        // a large forward batch can consume all upstream slots.
        final batchCount = prefix != null && base == 0 ? 1 : workers;
        final offsets = List.generate(batchCount, (i) => base + i * chunkSize)
            .where((p) => p <= range.end)
            .toList();
        // Start the bounded batch together but stream its first available block
        // immediately; a slow later worker must not delay startup/seek data.
        // Capture errors immediately so an out-of-order failure is never unhandled.
        final observedTasks=passive?.live==true?<int,int>{}:const <int,int>{};
        final blocks = offsets
            .map((p) {
              final original=_block(p, token, requestId: requestId);
              // Capture while the original call is creating/joining the task;
              // later waits may occur after that task has left _pendingBlocks.
              if(passive?.live==true)observedTasks[p]=_pendingBlocks[p]?.task??-1;
              return original
                .then<(Uint8List?, Object?, StackTrace?)>(
                    (data) {
                      // A completed ordinary demand block can fill vacant
                      // slots even while an earlier sibling awaits delivery.
                      // Preserve the verified-prefix first-block and tail rules.
                      if(rollingPrefetch&&!tailProbe&&batchCount>1&&!closed&&!token.cancelled&&generation==_windowGeneration)
                        prefetchFrom(offsets.first+chunkSize);
                      return (data,null,null);
                    },
                    onError: (Object e, StackTrace stack) => (null, e, stack)); })
            .toList();
        for (var i = 0; i < blocks.length; i++) {
          lifetime.check();
          token.check();
          waitingBlock=offsets[i];
          final observedWait=passive?.begin('WAIT','BLOCK_WAIT',{'request':requestId,'generation':generation,'block':offsets[i],'task':observedTasks[offsets[i]]??-1});
          passive?.level('waitActive',1);
          final waiting=Stopwatch()..start();
          r.block=offsets[i];r.stage(_chunks.containsKey(offsets[i])?'CACHE_BLOCK':'UPSTREAM_BLOCK');
          final (block, error, stack) = await blocks[i];
          passive?.level('waitActive',-1);
          passive?.end(observedWait,error==null?'SUCCESS':token.cancelled?'CANCELLED':'FAILED');
          _event('block_wait',{'request':requestId,'block':offsets[i],'waitMs':waiting.elapsedMilliseconds});
          if (error != null) Error.throwWithStackTrace(error, stack!);
          _recovered(offsets[i],generation);
          final from = max(0, deliveredEnd - offsets[i]),
              to = min(block!.length, range.end - offsets[i] + 1);
          token.check();r.submitting();
          final flush=passive?.begin('FLUSH','ADD_FLUSH',{'request':requestId,'generation':generation,'block':offsets[i],'task':observedTasks[offsets[i]]??-1,'bytesPlanned':to-from});
          passive?.level('flushActive',1);
          var flushObserved=false;
          try {
            response.add(Uint8List.sublistView(block, from, to));
            waitingBlock=null;
            final actualFlush=response.flush();passive?.followFlush(flush,actualFlush);flushObserved=true;
            await _await(actualFlush, token);
          } catch (_) {
            if(token.cancelled || closed)passive?.cancelled(flush);
            if(!flushObserved){passive?.level('flushActive',-1);passive?.end(flush,'FAILED',operationResult:0);}
            rethrow;
          }
          sent+=to-from;r.delivered(to-from);
          acceptance?.delivered(offsets[i]+to,to-from,requestId,generation,
            cursorEligible:!tailProbe && generation==_windowGeneration);
          _recordFirstLocalByte();
          if (!tailProbe &&
              generation == _windowGeneration &&
              offsets[i] + chunkSize < total)
            prefetchFrom(offsets[i] + chunkSize);
        }
        if (!tailProbe && generation == _windowGeneration)
          _anchor = min(range.end, base + batchCount * chunkSize);
        base += batchCount * chunkSize;
      }
      outcome='COMPLETE';
    } catch (e, stack) {
      r.passiveResult=closed || token.cancelled?'CANCELLED':'FAILED';
      if (!closed && !token.cancelled) {
        _event('proxy_fault',{'request':requestId,'kind':e is PlaybackFailure?e.kind:'UNEXPECTED_FAILED','errorClass':e.runtimeType.toString(),'stackFrames':_diagnosticFrames(stack),'causeAvailable':false});
        final kind=e is PlaybackFailure ? e.kind : 'RANGE_FAILED';
        if(waitingBlock!=null && generation==_windowGeneration) {
          _requiredFailures.removeWhere((k,_)=>!k.startsWith('$generation:'));
          final key='$generation:$waitingBlock';
          if(_requiredFailures.length>=64 && !_requiredFailures.containsKey(key)) {
            _failureOverflowGeneration=generation;
          }else {_requiredFailures[key]=kind;}
        }
        outcome=waitingBlock==null?'CLIENT_TRANSPORT':'REQUIRED_BLOCK_FAILED';
        searchTrace('proxyServeFailure',{'sessionId':id,'kind':kind});
      }else {outcome=closed?'SESSION_CANCELLED':generation!=_windowGeneration?'SEEK_CANCELLED':'CLIENT_CANCELLED';}
      _abortResponse(response);
    } finally {
      r.stage('RESPONSE_END');
      _event('range_end',{...r.fields,'generation':generation,'sent':sent,'reason':outcome});
      r.finished=true;
      token.cancel();
      _responses.remove(response);
      _rangeTokens.remove(response);
      // A cancelled response must not retain a client slot while its transport
      // finishes closing. The deadline has already destroyed its connection.
      if (!r.firstWrite && const ['HEAD_COMPLETE','METHOD_REJECTED','INVALID_RANGE'].contains(outcome)) {
        r.firstWrite=true;
        _event('client_headers_submit',r.fields);
      }
      final closing = response.close().catchError((Object _) => response);
      if (closed || token.cancelled) {
        unawaited(closing);
      } else {
        await closing;
      }
    }
  }

  void _recordFirstLocalByte() {
    if(diagnostics.containsKey('firstLocalByteEpochMs'))return;
    diagnostics['firstLocalByteEpochMs']=DateTime.now().millisecondsSinceEpoch;
    searchTrace('playStartup',{'stageName':'T5b_first_local_media_byte','sessionId':id});
  }

  void _abortResponse(HttpResponse response) {
    // Closing a streaming response must also work after headers are sent.
    try {
      response.deadline = Duration.zero;
    } catch (_) {}
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    passive?.stop('SESSION_CLOSE');
    _metricsExpiry?.cancel();
    _acceptanceSample?.cancel(); acceptance?.dispose();
    _clientSample?.cancel();_clientSample=null;
    _event('session_close',{'reason':'OWNER_CLOSE'});
    lifetime.cancel();
    for (final client in _idleUpstreamClients) {
      client.close(force: true);
    }
    _idleUpstreamClients.clear();
    _prefetch.cancel();
    for (final response in List.of(_responses)) {
      _abortResponse(response);
    }
    await _pool.close();
    await _clients.close();
    await _diskWrites.catchError((Object _) {});
    _chunks.clear();
    _bytes = 0;
    // This absolute session directory is created only by LocalRangeProxy.
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}

class LocalRangeProxy {
  final Directory root;
  final PlaybackTiming timing;
  final PlaybackDiagnostic? log;
  final bool acceptanceEnabled;
  HttpServer? _server;
  PlaybackSession? current;
  Future<void> _operations = Future.value();
  LocalRangeProxy(this.root, {this.timing = const PlaybackTiming(),this.log,
    this.acceptanceEnabled = const bool.fromEnvironment('PLAYBACK_ACCEPTANCE')});
  Future<Uri> open(ResolvedMedia media,
      {int workers = 16, int cacheBytes = 1024 * 1024 * 1024}) async {
    final completer = Completer<Uri>();
    _operations = _operations.catchError((Object _) {}).then((_) async {
      try {
        await current?.close();
        current = null;
        _server ??= await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        if (_server!.isBroadcast == false && _serverSubscription == null)
          _serverSubscription = _server!.listen((request) {
            final session = current;
            if (acceptanceEnabled && session != null &&
                request.uri.path.startsWith('/acceptance/${session.id}/')) {
              unawaited(_acceptanceRequest(request,session));
              return;
            }
            if (session == null ||
                request.uri.path != '/session/${session.id}/video') {
              request.response.statusCode = 404;
              request.response.close();
            } else {
              if(!session.diagnostics.containsKey('firstMediaRequestEpochMs')) {
                session.diagnostics['firstMediaRequestEpochMs']=DateTime.now().millisecondsSinceEpoch;
                searchTrace('playStartup',{'stageName':'T4_first_media_request','sessionId':session.id});
              }
              unawaited(session.serve(request));
            }
          });
        final random = Random.secure(),
            id = List.generate(
                    24,
                    (_) =>
                        random.nextInt(256).toRadixString(16).padLeft(2, '0'))
                .join();
        final directory =
            await Directory('${root.path}/$id').create(recursive: true);
        current = PlaybackSession(
            id: id,
            timing: timing,
            log: log,
            media: media,
            directory: directory,
            acceptanceEnabled: acceptanceEnabled,
            workers: workers,
            cacheBytes: cacheBytes);
        if (acceptanceEnabled) searchTrace('acceptanceEndpoint', {'port':_server!.port,'sessionId':id});
        completer.complete(
            Uri.parse('http://127.0.0.1:${_server!.port}/session/$id/video'));
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  StreamSubscription<HttpRequest>? _serverSubscription;
  Future<void> _acceptanceRequest(HttpRequest request, PlaybackSession session) async {
    final response = request.response;
    response.headers.contentType = ContentType.json;
    response.headers.set('Cache-Control','no-store');
    try {
      final path = request.uri.path;
      if (path == '/acceptance/${session.id}/snapshot' && request.method == 'GET') {
        response.write(jsonEncode(session.acceptanceSnapshot()));
      } else if (path == '/acceptance/${session.id}/events' && request.method == 'GET') {
        response.write(jsonEncode({'events':session.acceptance!.events,'capacity':128}));
      } else if (path == '/acceptance/${session.id}/log' && request.method == 'GET') {
        // Existing redacted log, at most four 2MiB segments; no private app dump.
        response.headers.contentType=ContentType.text;
        if (log != null) {
          final root=await log!.directory;
          var remaining=8*1024*1024;
          for(var i=3;i>=0 && remaining>0;i--) {
            final file=File('${root.path}/playback-$i.jsonl');
            try {
              if(!await file.exists())continue;
              final bytes=min(remaining,min(await file.length(),2*1024*1024));
              remaining-=bytes;
              await response.addStream(file.openRead(0,bytes));
            } on FileSystemException { /* Rotation may move a segment. */ }
          }
        }
      } else if (path == '/acceptance/${session.id}/outage' && request.method == 'POST') {
        final ms = int.tryParse(request.uri.queryParameters['ms'] ?? '');
        if (ms == null || ms < 0 || ms > 60000 || session.closed) {
          response.statusCode=400;
        } else {
          session.acceptance!.outage(ms);
          response.write(jsonEncode({'accepted':true,'durationMs':ms}));
        }
      } else { response.statusCode=405; }
    } catch (_) {
      try { response.statusCode=500; } catch (_) {}
    }
    try { await response.close(); } catch (_) { /* Diagnostic client left. */ }
  }
  Future<void> closePlayback(String id) {
    return _operations = _operations.catchError((Object _) {}).then((_) async {
      if (current?.id == id) {
        await current!.close();
        current = null;
      }
    });
  }

  Future<void> dispose() async {
    await _operations;
    await current?.close();
    current = null;
    await _serverSubscription?.cancel();
    await _server?.close(force: true);
    _server = null;
  }
}

