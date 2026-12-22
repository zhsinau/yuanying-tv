import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';

Map<String,dynamic> run(bool enabled,{bool retain=false}) {
  var clock=0,bytes=0,rows=0,encodedBytes=0;
  final retained=<Map<String,dynamic>>[];
  final watch=Stopwatch()..start();
  final p=enabled?PassiveStageProbe(session:'a'*48,workerLimit:24,automatic:false,testClockUs:()=>clock,
    supplySnapshot:()=>{'pfActiveWindows':1,'pfCurrentRunning':1,'pfAnyRunning':1,'requiredLiveQueued':0,'requiredQueueTruncated':0,'pfStarts':1,'pfEnds':0,'pfIgnoredRunning':0,
      'pfWindow':1,'pfStart':0,'pfTarget':536870912,'pfGeneration':0,'pfWindowAgeUs':clock,'pfBatch':1,
      'pfBatchStart':0,'pfBatchAgeUs':0,'pfExpected':24,'pfDone':0,'pfFailed':0,'pfPending':24,
      'pfOldestBlock':0,'pfOldestTask':1,'pfOldestTaskPhase':1,'pfOldestWaiterAgeUs':0,
      'pfLastIgnoredOffset':-1,'pfLastEndUs':-1,'pfLastEndId':-1,'pfLastReason':0},
    snapshot:()=>{'receivedBytes':bytes,'verifiedBytes':bytes,'deliveredBytes':bytes,'workers':24,
      'cacheCapacityBytes':536870912,'contiguousForwardBytes':0,'pendingRequired':24},
    emit:(e,f){final row={'event':e,...f};encodedBytes+=utf8.encode(jsonEncode(row)).length;rows++;if(retain)retained.add(row);return true;}):null;
  for(var wave=0;wave<65;wave++){
    final base=wave*2500000;clock=base;
    p?.supplyEvent('BATCH_START',{'window':1,'batch':wave,'start':wave*24*524288,'target':536870912,'generation':0});
    final tasks=<int?>[],attempts=<int?>[];
    for(var n=0;n<24;n++){
      tasks.add(p?.begin('TASK','POOL_QUEUE',{'task':wave*24+n,'block':(wave*24+n)*524288}));
      p?.level('poolQueue',1);p?.level('poolQueue',-1);p?.level('poolHeld',1);p?.phase(tasks.last,'DOWNLOAD_WAIT');
      attempts.add(p?.begin('ATTEMPT','PRE_HEADERS',{'task':wave*24+n,'attempt':1}));p?.level('httpActive',1);
    }
    clock=base+500000;for(final a in attempts)p?.phase(a,'FIRST_BODY_WAIT');
    for(var n=0;n<24;n++){for(var b=0;b<8;b++){bytes+=65536;p?.body(attempts[n],65536);}}
    for(final t in [base+510000,base+1510000,base+2010000]){clock=t;p?.tick();}
    clock=base+2400000;
    for(var n=0;n<24;n++){
      p?.phase(attempts[n],'VERIFY');p?.level('bodyActive',-1);p?.level('httpActive',-1);p?.end(attempts[n],'SUCCESS');
      p?.phase(tasks[n],'COMMIT_WAIT');final c=p?.begin('COMMIT','COMMIT_QUEUE',{'task':wave*24+n});p?.level('commitQueue',1);
      p?.level('commitQueue',-1);p?.level('commitActive',1);p?.phase(c,'WRITE');clock+=500;p?.phase(c,'RENAME');clock+=500;p?.phase(c,'REGISTERED_TAIL');p?.level('commitActive',-1);p?.end(c,'SUCCESS');
      p?.level('poolHeld',-1);p?.end(tasks[n],'SUCCESS');
      final w=p?.begin('WAIT','BLOCK_WAIT',{'task':wave*24+n,'request':1});p?.end(w,'SUCCESS');
      final f=p?.begin('FLUSH','ADD_FLUSH',{'block':(wave*24+n)*524288,'request':1});p?.end(f,'SUCCESS');
    }
    p?.supplyEvent('BATCH_END',{'window':1,'batch':wave,'expected':24,'done':24,'failed':0,'pending':0,'success':1});
  }
  clock=163000000;p?.stop('BENCHMARK_END');watch.stop();
  if(retain)File('../overhead-native-rows.json').writeAsStringSync(jsonEncode(retained));
  return {'enabled':enabled,'wallUs':watch.elapsedMicroseconds,'logicalWindowUs':clock,'taskCount':1560,
    'bodyCallbacks':12480,'outputRows':rows,'actualEncodedBytes':encodedBytes,'chargedBytes':p?.outputBytes??0,
    'reason':p?.stopReason??'DISABLED','observerErrors':p?.observerErrors??0};
}
void main(){
 test('offline synthetic overhead with warmup and repeated samples; no network or media',(){
  for(var n=0;n<2;n++){run(false);run(true);}
  final result=<Map<String,dynamic>>[];
  for(var n=0;n<7;n++){result.add(run(false));result.add(run(true));}
  final audit=run(true,retain:true);
  expect(audit['reason'],'BENCHMARK_END');expect(audit['observerErrors'],0);
  expect(audit['chargedBytes'],lessThanOrEqualTo(2097152));
  final enabled=result.where((x)=>x['enabled']==true).map((x)=>x['wallUs'] as int).toList()..sort();
  final disabled=result.where((x)=>x['enabled']==false).map((x)=>x['wallUs'] as int).toList()..sort();
  final data={'environment':'Windows PC Flutter test / Dart JIT; synthetic lifecycle callbacks, not television/network timing',
    'warmupPairs':2,'repeatedPairs':7,'disabledMedianUs':disabled[3],'enabledMedianUs':enabled[3],
    'enabledMinUs':enabled.first,'enabledMaxUs':enabled.last,'medianIncrementUs':enabled[3]-disabled[3],
    'samples':result,'audit':audit,'limitations':'Includes JSON serialization, excludes MethodChannel/native writer/TV runtime; no zero-overhead claim.'};
  File('../overhead-result.json').writeAsStringSync(jsonEncode(data));print('PASSIVE_BENCHMARK ${jsonEncode(data)}');
 });
}
