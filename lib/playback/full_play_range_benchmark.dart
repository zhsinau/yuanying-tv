import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'local_range_proxy.dart';
import 'pansou.dart';
import 'resource.dart';

/// Standalone byte sink calling the unchanged production proxy.
class FullPlayRangeBenchmark {
  static Future<Map<String,Object?>> run(String label,ResolvedMedia media,Cancellation cancel,
      void Function(Map<String,Object?>) emit,{Duration duration=const Duration(seconds:30)}) async {
    final root=await Directory.systemTemp.createTemp('ltv-preview-ab-');
    final proxy=LocalRangeProxy(root);
    final sink=HttpClient();
    final clock=Stopwatch();
    Timer? deadline,sample;
    var timedOut=false,localBytes=0;
    String outcome='COMPLETE';
    Map<String,Object?> result={};
    void abort(){sink.close(force:true);final s=proxy.current;if(s!=null)unawaited(s.close());}
    cancel.attach(abort);
    Map<String,Object?> snapshot() {
      final s=proxy.current;
      final a=s?.acceptance;
      return {'elapsedMs':clock.elapsedMilliseconds,'receivedBytes':a?.receivedBytes??0,
        'verifiedBytes':a?.verifiedBytes??0,'completedBlocks':a?.completedBlocks??0,
        'sinkReadBytes':localBytes,'httpRequests':s?.diagnostics['upstreamRequests']??0,
        'transportRetries':s?.diagnostics['transportRetries']??0,
        'lastHttpStatus':s?.diagnostics['lastStatus'],
        'rangeFailure':s?.diagnostics['rangeFailure'],
        'transportFailureType':s?.diagnostics['transportFailureType']};
    }
    try {
      cancel.check();
      final uri=await proxy.open(media,workers:24,cacheBytes:512*1024*1024);
      cancel.check();
      clock.start();
      deadline=Timer(duration,(){timedOut=true;abort();});
      sample=Timer.periodic(const Duration(seconds:1),(_)=>emit({'event':'sample','label':label,...snapshot()}));
      final request=await sink.getUrl(uri);
      request.headers.set('Range','bytes=0-${min(128 * 1024 * 1024,media.file.size)-1}');
      final response=await request.close();
      if(response.statusCode!=206)throw const PlaybackFailure('LOCAL_RANGE_FAILED');
      await for(final data in response){cancel.check();localBytes+=data.length;}
    } catch(e) {
      outcome=cancel.cancelled?'CANCELLED':timedOut?'TIME_LIMIT':e is PlaybackFailure?e.kind:'ERROR';
    } finally {
      deadline?.cancel();sample?.cancel();clock.stop();
      result={'event':'phaseResult','label':label,'outcome':outcome,...snapshot(),
        'verifiedMbps':clock.elapsedMicroseconds==0?0:(proxy.current?.acceptance?.verifiedBytes??0)*8/clock.elapsedMicroseconds,
        'note':'CUMULATIVE_VERIFIED_INCLUDING_PREFETCH_NOT_PLAYER_BYTES'};
      emit(result);
      cancel.detach(abort);sink.close(force:true);
      await proxy.dispose();
      if(await root.exists())await root.delete(); // Own fresh empty root only.
    }
    return result;
  }
}
