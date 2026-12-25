import 'playback_priority.dart';
import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'resource.dart';
import 'pansou.dart';
import 'short_request_recovery.dart';
import 'search_trace.dart';

/// Owned by PlaybackController; exactly one operation, including retries, at a time.
class SerialTransferBatch extends ChangeNotifier {
  // The existing batch executor is the one cloud mutation lane across works.
  // Reserve one item at a time so a newly requested sample can interleave with
  // an older work's remaining episodes; no additional worker is created.
  static Future<void>? _serialOperations;
  static int _queued=0;
  Future<void> _processOne(Future<void> Function() operation) async {
    final gate=PlaybackPriority.shared,background=PlaybackPriority.shared.background;
    while(true) {
      waiting=true;notifyListeners();
      late void Function() release;
      try {release=await gate.admit(token);} catch (_) {waiting=false;notifyListeners();rethrow;}
      var deferred=false;
      try {
        final queuedAt=Stopwatch()..start();_queued++;
        searchTrace('cloudLane',{'state':'queued','depth':_queued});
        final previous=_serialOperations;
        final next=(previous??Future<void>.value()).then((_)async{
          _queued--;token.check();
          // Yield an old reservation outside the lane so a new user task can pass.
          if(background && gate.protected){deferred=true;return;}
          searchTrace('cloudLane',{'state':'started','depth':_queued,'waitMs':queuedAt.elapsedMilliseconds});
          if(mayStart?.call()==false)throw const PlaybackFailure('SESSION_PAUSED');
          waiting=false;executing=true;notifyListeners();
          try {await gate.essential(operation);}finally{executing=false;notifyListeners();}
        });
        final tail=next.catchError((Object _){});_serialOperations=tail;
        tail.then((_){if(identical(_serialOperations,tail))_serialOperations=null;});
        await next;
      } finally {release();if(!deferred)waiting=false;}
      if(!deferred)return;
    }
  }
  final bool Function()? mayStart;
  final Cancellation token = Cancellation();
  bool running = false, waiting=false, executing=false;
  int finished = 0;
  final media = <ShareFile>[];
  final outcomes = <String, String>{};
  final attempts = <String, int>{};
  final Future<void> Function(ShareFile, String)? onOutcome;
  SerialTransferBatch({this.onOutcome,this.mayStart});
  String? error;
  Future<void>? _work;
  Future<void> get completion => _work ?? Future<void>.value();
  static bool retryable(Object e) => ShortRequestRecovery.network(e) ||
      e is PlaybackFailure && const ['ARCHIVE_PRECHECK_NETWORK',
        'ARCHIVE_TASK_PENDING', 'ARCHIVE_OUTPUT_PENDING',
        'ARCHIVE_SUBMISSION_UNCERTAIN', 'ARCHIVE_SCOPE_UNCERTAIN',
        'ARCHIVE_PENDING_REVIEW', 'ARCHIVE_TASK_MISSING', 'ARCHIVE_SAVED_GONE'].contains(e.kind);
  Future<void> start(List<ShareFile> files,
          Future<void> Function(ShareFile, int) process) =>
      _work ??= _run(files, process);
  Future<void> _run(List<ShareFile> files,
      Future<void> Function(ShareFile, int) process) async {
    running = true;
    notifyListeners();
    final normal = Queue<int>.from(List.generate(files.length, (i) => i));
    final retry = Queue<int>();
    var retryTurn = false;
    Future<void> publish(ShareFile file, String state) async {
      outcomes[file.identity.id] = state;
      await onOutcome?.call(file, state);
      notifyListeners();
    }
    try {
      while (!token.cancelled && (normal.isNotEmpty || retry.isNotEmpty)) {
        if(mayStart?.call()==false)break;
        final useRetry = retry.isNotEmpty && (retryTurn || normal.isEmpty);
        if (useRetry && normal.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (token.cancelled) break;
        }
        final i = useRetry ? retry.removeFirst() : normal.removeFirst();
        retryTurn = !useRetry && retry.isNotEmpty;
        final file = files[i], id = file.identity.id;
        if ((attempts[id] ?? 0) >= 3) {
          finished++;
          if(outcomes[id] == 'RUNNING' || outcomes[id] == 'RETRY_WAIT' || outcomes[id] == 'RECONCILE_WAIT') await publish(file,'ATTEMPTS_EXHAUSTED');
          continue;
        }
        attempts[id] = (attempts[id] ?? 0) + 1;
        // Durable BEFORE calling process: a crash consumes this attempt too.
        await publish(file, 'RUNNING');
        if (token.cancelled) break;
        Object? failure;
        try { await _processOne(()=>process(file, i ~/ 24)); } catch (e) { failure = e; }
        if(failure is PlaybackFailure&&failure.kind=='SESSION_PAUSED'){attempts[id]=(attempts[id]!-1).clamp(0,3);await publish(file,'PAUSED');break;}
        if (token.cancelled || failure is PlaybackFailure && failure.kind == 'CANCELLED') break;
        if (failure == null) {
          finished++;
          error = null;
          await publish(file, attempts[id]! > 1 ? 'RECOVERED' : 'COMPLETED');
        } else {
          error = failure is PlaybackFailure ? failure.message : '任务暂未完成，请核对已有回执';
          if (retryable(failure) && attempts[id]! < 3) {
            retry.addLast(i);
            final reviewing = failure is PlaybackFailure && const [
              'ARCHIVE_SUBMISSION_UNCERTAIN','ARCHIVE_SCOPE_UNCERTAIN',
              'ARCHIVE_PENDING_REVIEW','ARCHIVE_TASK_MISSING'].contains(failure.kind);
            await publish(file, reviewing ? 'RECONCILE_WAIT' : 'RETRY_WAIT');
          } else {
            finished++;
            await publish(file, failure is PlaybackFailure ? failure.kind : 'READ_ERROR');
          }
          if (failure is PlaybackFailure && failure.kind == 'AUTH_REQUIRED') break;
        }
      }
    } catch (_) {
      // A persistence failure is not a network retry and must stop new writes.
      error = '任务记录保存失败，已停止新增操作；请保留现有结果';
    } finally {
      running = false;
      notifyListeners();
    }
  }
}
