import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// Separate, capability-gated loopback reader. Never opens media, flushes the
/// writer, creates directories, or changes playback/retained diagnostics.
class PlaybackDiagnosticExport {
  static const compiledEnabled =
      bool.fromEnvironment('PLAYBACK_DIAGNOSTIC_EXPORT');
  final Future<Directory> directory;
  final bool enabled;
  final Duration lifetime;
  final void Function(int port, String capability)? onReady;
  HttpServer? _server;
  Timer? _expiry;
  bool _closed = false, _busy = false;
  Future<void>? _starting;
  String? _capability;
  PlaybackDiagnosticExport(this.directory,
      {this.enabled = compiledEnabled,
      this.lifetime = const Duration(minutes: 30), this.onReady});

  Future<void> start() => _starting ??= _start();
  Future<void> _start() async {
    if (!enabled || _closed) return;
    try {
      // Validate directory discovery, but never create it: old 8194 files work.
      await directory;
      if (_closed) return;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      if (_closed) { await server.close(force: true); return; }
      _server = server;
      final random = Random.secure();
      _capability = List.generate(32,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      _expiry = Timer(lifetime, () { unawaited(close()); });
      server.listen((request) { unawaited(_serve(request)); });
      onReady?.call(server.port, _capability!);
    } catch (_) {
      // Failed diagnostics may not affect the application or playback.
      await close();
    }
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    response.headers.set('Cache-Control', 'no-store');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    try {
      final local = request.connectionInfo?.remoteAddress.isLoopback == true;
      final authorized = !_closed && local &&
          request.headers.value('Authorization') == 'Bearer $_capability';
      if (!authorized) { response.statusCode = 403; }
      else if (request.method != 'GET') { response.statusCode = 405; }
      else if (request.uri.hasQuery ||
          !['/diagnostic/log', '/diagnostic/index'].contains(request.uri.path)) {
        response.statusCode = 404;
      } else if (_busy) { response.statusCode = 503; }
      else {
        _busy = true;
        try {
          final snapshot = await readSnapshot(directory);
          if (request.uri.path.endsWith('/index')) {
            response.headers.contentType = ContentType.json;
            response.write(jsonEncode(snapshot.index));
          } else {
            response.headers.contentType = ContentType.text;
            response.write(snapshot.log);
          }
        } finally { _busy = false; }
      }
    } catch (_) {
      try { response.statusCode = 503; } catch (_) {}
    } finally {
      try { await response.close(); } catch (_) {}
    }
  }

  Future<void> close() async {
    _closed = true;
    _capability = null;
    _expiry?.cancel();
    final server = _server; _server = null;
    try { await server?.close(force: true); } catch (_) {}
  }

  static const _events = {
    'upstream_headers','upstream_failure',
    'client_arrival','client_queued','client_granted','client_response_start',
    'client_headers_submit','client_first_data','client_cancel','client_ended',
    'client_slot_released','client_wait_sample',
    'player_launch','player_return','session_close','range_begin','range_end',
    'block_queued','worker_start','upstream_attempt','transport_retry',
    'cache_commit','block_complete','block_wait','block_not_completed',
    'block_recovered','cache_hit','cache_sample','seek','prefetch_start',
    'prefetch_end','prefetch_released','injection_start','injection_stop'
  };
  static const _numbers = {
    'task', 'validResponses','lastSentMs','phaseMs','queued','validQueued','cancelledQueued','upstreamWaiting',
    'request','generation','block','start','end','sent','attempt','remainingMs',
    'delayMs','status','positionMs','durationMs','resumeMs','hits','waitMs',
    'bytes','cacheBytes','cacheCapacityBytes','cachedBlocks',
    'contiguousForwardBytes','contiguousEndExclusive','elapsedMs',
    'upstreamReceivedBytes','upstreamVerifiedBytes','upstreamWindowBytes',
    'upstreamWindowMs','upstreamWindowBps','localDeliveredBytes','cacheHits',
    'cacheMisses','completedBlocks','cursor','cursorRequest','cursorGeneration',
    'injectionRemainingMs','pendingRequired','pendingSpeculative','windowAnchor',
    'responses'
  };
  static const _booleans = {
    'hasPosition','completed','injectionActive','runningPrefetch','closed',
    'enabled','intervalsTruncated'
  };
  static const _enums = {
    'NONE','TRANSPORT','RANGE_FAILED','REQUIRED','SPECULATIVE','REQUIRED_FAILED',
    'REQUIRED_BLOCK_FAILED','COMPLETE','HEAD_COMPLETE','INVALID_RANGE',
    'METHOD_REJECTED','CANCELLED','CLIENT_CANCELLED','OWNER_CLOSE','AUTO_RESTORE',
    'COMPLETED','RECEIPT_RETURN','RETURN_CAUSE_UNKNOWN','PREFETCH_FAILED',
    'WINDOW_CANCELLED','SEEK_CANCELLED','UPSTREAM_FAILED','TIMEOUT','FAILED',
    'CLOSED','WINDOW_END','RELEASED','NORMAL','CANCEL','EXPIRED',
    'SPECULATIVE_FAILED','WINDOW_REPLACED','WINDOW_FINISHED',
    'CLIENT_OR_WINDOW_CANCELLED','SERVER_CLOSED','UNEXPECTED_FAILED',
    'CLIENT_TRANSPORT','SESSION_CANCELLED','RESPONSE_DONE','RESPONSE_ERROR',
    'WORKER_QUEUE','UPSTREAM_CONNECT','UPSTREAM_HEADERS','UPSTREAM_DATA','UPSTREAM_BACKOFF','CACHE_COMMIT','CACHE_READ',
    'CLIENT_QUEUE','RESPONSE_START','SOCKET_WRITE','CACHE_BLOCK','UPSTREAM_BLOCK','RESPONSE_END'
  };
  static Map<String, dynamic>? _sanitize(dynamic value) {
    if (value is! Map || !_events.contains(value['event']) ||
        value['time'] is! int || (value['time'] as int) < 0) return null;
    final row = <String, dynamic>{'time': value['time'], 'event': value['event']};
    final session = value['session'];
    if (session is String && RegExp(r'^[a-f0-9]{48}$').hasMatch(session)) {
      row['session'] = session;
    }
    final media = value['media'];
    if (media is String && RegExp(r'^[a-f0-9]{24}$').hasMatch(media)) {
      row['media'] = media; // Existing one-way diagnostic hash, never raw fid.
    }
    // No raw identity, URI, filename, message, credential or arbitrary string.
    for (final key in _numbers) {
      if (value[key] is int) row[key] = value[key];
    }
    for (final key in _booleans) {
      if (value[key] is bool) row[key] = value[key];
    }
    for (final key in ['reason','kind','phase','blockPhase']) {
      if (_enums.contains(value[key])) row[key] = value[key];
    }
    final errorClass=value['errorClass'];
    if (errorClass is String && RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,79}$').hasMatch(errorClass)) row['errorClass']=errorClass;
    return row;
  }

  /// Bounded scan of existing fixed filenames only. Rotation/partial tails are
  /// reported as gaps; a missing terminal record is never called a process kill.
  static Future<DiagnosticExportSnapshot> readSnapshot(
      Future<Directory> directory) async {
    final root = await directory;
    final retained = ListQueue<Map<String, dynamic>>(32768);
    final ranges = <Map<String, dynamic>>[];
    final missingSegments = <int>[];
    final observedStats = <int, FileStat>{};
    var inputBytes = 0, scanned = 0, valid = 0, skipped = 0,
        damaged = 0, oversized = 0, incomplete = false;
    for (var segment = 3; segment >= 0; segment--) {
      final file = File('${root.path}/playback-$segment.jsonl');
      try {
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          missingSegments.add(segment);
          ranges.add({'segment':segment,'state':'MISSING','bytesRead':0,'records':0});
          continue;
        }
        if (type != FileSystemEntityType.file) {
          incomplete = true;
          ranges.add({'segment':segment,'state':'NON_REGULAR_FILE','bytesRead':0,'records':0});
          continue;
        }
        observedStats[segment] = await file.stat();
        final size = await file.length();
        final take = min(size, 2 * 1024 * 1024);
        if (size > take) incomplete = true;
        final bytes = <int>[];
        await for (final chunk in file.openRead(0, take)) { bytes.addAll(chunk); }
        inputBytes += bytes.length;
        final text = utf8.decode(bytes, allowMalformed: true);
        final lines = const LineSplitter().convert(text);
        var accepted = 0;
        for (var i = 0; i < lines.length; i++) {
          scanned++;
          // Yield even when rejecting malformed rows; hostile data cannot
          // bypass the existing cooperative scan cadence.
          if (i % 256 == 0) await Future<void>.delayed(Duration.zero);
          if (lines[i].length > 16 * 1024) {
            skipped++; oversized++; incomplete = true; continue;
          }
          // Leave interrupted append tails out even if accidentally valid JSON.
          if (i == lines.length - 1 && !text.endsWith('\n')) {
            skipped++; damaged++; incomplete = true; continue;
          }
          try {
            final row = _sanitize(jsonDecode(lines[i]));
            if (row == null) { skipped++; continue; }
            row['_segment'] = segment;
            row['_sequence'] = valid++;
            // O(1) replacement, never holds more than32768 valid records.
            if (retained.length == 32768) retained.removeFirst();
            retained.addLast(row); accepted++;
          } catch (_) { skipped++; damaged++; incomplete = true; }
        }
        ranges.add({'segment':segment,'state':'READ','bytesRead':bytes.length,'records':accepted});
      } on FileSystemException {
        incomplete = true;
        ranges.add({'segment':segment,'state':'READ_ERROR','records':0});
      }
    }
    var sourceChanged = false;
    for (final e in observedStats.entries) {
      try {
        final stat = await File('${root.path}/playback-${e.key}.jsonl').stat();
        if (stat.type != e.value.type || stat.size != e.value.size ||
            stat.modified != e.value.modified) sourceChanged = true;
      } on FileSystemException { sourceChanged = true; }
    }
    final rows = retained.toList()
      ..sort((a,b) {
        final time = (a['time'] as int).compareTo(b['time'] as int);
        return time != 0 ? time : (a['_sequence'] as int).compareTo(b['_sequence'] as int);
      });
    final sessions = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final id = row['session'];
      if (id is! String) continue;
      final entry = sessions.putIfAbsent(id, () => {
        'session':id, 'firstObservedMs':row['time'], 'lastObservedMs':row['time'],
        'records':0, 'segments':<int>{}, 'launchObserved':false,
        'returnObserved':false, 'ownerCloseObserved':false,
        'requestFailuresObserved':0, 'blockRecoveriesObserved':0
      });
      entry['firstObservedMs'] = min(entry['firstObservedMs'] as int,row['time'] as int);
      entry['lastObservedMs'] = max(entry['lastObservedMs'] as int,row['time'] as int);
      entry['records'] = (entry['records'] as int) + 1;
      (entry['segments'] as Set<int>).add(row['_segment'] as int);
      if (row['event'] == 'player_launch') entry['launchObserved'] = true;
      if (row['event'] == 'player_return') {
        entry['returnObserved'] = true;
        entry['returnReason'] = row['reason'] ?? 'UNKNOWN';
      }
      if (row['event'] == 'session_close') entry['ownerCloseObserved'] = true;
      if (row['event'] == 'range_end' && row['reason'] == 'REQUIRED_BLOCK_FAILED') {
        entry['requestFailuresObserved'] = (entry['requestFailuresObserved'] as int) + 1;
      }
      if (row['event'] == 'block_recovered') {
        entry['blockRecoveriesObserved'] = (entry['blockRecoveriesObserved'] as int) + 1;
      }
    }
    final recent = sessions.values.toList()
      ..sort((a,b)=>(b['lastObservedMs'] as int).compareTo(a['lastObservedMs'] as int));
    for (final row in recent) {
      row['segments'] = (row['segments'] as Set<int>).toList()..sort();
      row['exitObservation'] = row['returnObserved'] == true ? 'PLAYER_RETURN_OBSERVED'
          : row['ownerCloseObserved'] == true ? 'OWNER_CLOSE_ONLY' : 'NO_TERMINAL_RECORD';
      row['actualExitCause'] = 'UNKNOWN';
    }
    final output = StringBuffer();
    final first = rows.isEmpty ? null : rows.first['time'];
    final last = rows.isEmpty ? null : rows.last['time'];
    for (final row in rows) {
      row.remove('_segment'); row.remove('_sequence'); output.writeln(jsonEncode(row));
    }
    return DiagnosticExportSnapshot(output.toString(), {
      'schema':2, 'maxInputBytes':8*1024*1024, 'inputBytes':inputBytes,
      'segments':ranges, 'incomplete':incomplete, 'skippedRecords':skipped,
      'scannedRecords':scanned, 'validRecords':valid, 'retainedRecords':rows.length,
      'exportTruncated':valid>rows.length, 'exportTruncatedRecords':valid-rows.length,
      'retainedFirstMs':first, 'retainedLastMs':last,
      'retentionOrder':'LATEST_LOG_APPEND_RECORDS', 'outputOrder':'TIME_THEN_APPEND',
      'damagedRecords':damaged, 'oversizedRecords':oversized,
      'missingSegments':missingSegments, 'sourceChangedDuringScan':sourceChanged,
      'historicalRotationOrLoss':'UNKNOWN',
      'sessionsTruncated':recent.length>32, 'sessions':recent.take(32).toList(),
      'scope':'RETAINED_LOG_ONLY_NOT_COMPLETE_PLAYBACK_HISTORY',
      'snapshotAtomic':false
    });
  }
}

class DiagnosticExportSnapshot {
  final String log;
  final Map<String, dynamic> index;
  DiagnosticExportSnapshot(this.log, this.index);
}
