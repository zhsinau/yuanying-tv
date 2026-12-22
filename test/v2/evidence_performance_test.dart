import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/fault_evidence_relay.dart';
import 'playback_acceptance_test.dart' show Rig,block;
double p(List<int> times,double percentile){times.sort();return times[((times.length*percentile).ceil()-1).clamp(0,times.length-1)]/1000;}
void main(){TestWidgetsFlutterBinding.ensureInitialized();
 test('PC A B producer and actual Range response costs',()async{
  final override=HttpOverrides.current;HttpOverrides.global=null;
  final result=<Map<String,dynamic>>[];var batches=0,rows=0;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(FaultEvidenceRelay.channel,(call)async{batches++;rows+=(call.arguments as List).length;return true;});
  for(var round=0;round<3;round++)for(final enabled in round.isEven?[false,true]:[true,false]){
   final relay=FaultEvidenceRelay(enabled:enabled);final times=<int>[];final rss=ProcessInfo.currentRss;final sw=Stopwatch()..start();
   for(var i=0;i<30000;i++){final t=Stopwatch()..start();relay.record({'event':i%10==0?'cache_commit':'block_complete','session':'0123456789abcdef','bytes':524288,'elapsedMs':50,'time':DateTime.now().millisecondsSinceEpoch});t.stop();times.add(t.elapsedMicroseconds);if(i%1000==0)await relay.flush();}
   await relay.close();sw.stop();result.add({'scenario':'aggregated-block-producer','enabled':enabled,'round':round,'events':30000,'wallMs':sw.elapsedMilliseconds,'p95Ms':p(times,.95),'p99Ms':p(times,.99),'maxMs':p(times,1),'rssStartBytes':rss,'rssEndBytes':ProcessInfo.currentRss,'rssProcessMaxBytes':ProcessInfo.maxRss,'dropped':relay.dropped,'sendFailures':relay.sendFailures});
   final rig=await Rig.create(enabled:false,logging:enabled);final rangeTimes=<int>[];final rssRange=ProcessInfo.currentRss;final rangeWatch=Stopwatch()..start();
   try{for(var i=0;i<48;i++){if(i%3==0)rig.proxy.current!.seek(i.isEven?0:block*8);final t=Stopwatch()..start();expect(await rig.read((i%16)*block,(i%16+1)*block-1),block);t.stop();rangeTimes.add(t.elapsedMicroseconds);await Future<void>.delayed(const Duration(milliseconds:30));}await rig.log?.evidence.flush();result.add({'scenario':'real-loopback-range-seek','enabled':enabled,'round':round,'requests':48,'mediaBytes':48*block,'wallMs':rangeWatch.elapsedMilliseconds,'rangeP50Ms':p(rangeTimes,.5),'rangeP95Ms':p(rangeTimes,.95),'rangeP99Ms':p(rangeTimes,.99),'rangeMaxMs':p(rangeTimes,1),'rssStartBytes':rssRange,'rssEndBytes':ProcessInfo.currentRss,'upstreamRequests':rig.requests,'relayDropped':rig.log?.evidence.dropped??0,'relaySendFailures':rig.log?.evidence.sendFailures??0,'legacyDropped':rig.log?.dropped??0});}finally{await rig.close();}
  }
  HttpOverrides.global=override;final file=File('${Directory.systemTemp.path}/dart-benchmark.json');await file.writeAsString(const JsonEncoder.withIndent('  ').convert({'environment':'PC_FLUTTER_DEBUG_TEST_VM_NOT_TV','nativeMethodChannelMocked':true,'cpuNotMeasuredForDart':true,'queueBatchCount':batches,'nativeRows':rows,'results':result}));
 },timeout:const Timeout(Duration(minutes:5)));
}
