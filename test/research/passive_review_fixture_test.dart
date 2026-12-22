import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
Map<String,int> zeroSupply()=>{'pfActiveWindows':0,'pfCurrentRunning':0,'pfAnyRunning':0,'requiredLiveQueued':0,'requiredQueueTruncated':0,'pfStarts':0,'pfEnds':0,'pfIgnoredRunning':0,
 'pfWindow':-1,'pfStart':-1,'pfTarget':-1,'pfGeneration':-1,'pfWindowAgeUs':0,'pfBatch':-1,'pfBatchStart':-1,'pfBatchAgeUs':0,
 'pfExpected':0,'pfDone':0,'pfFailed':0,'pfPending':0,'pfOldestBlock':-1,'pfOldestTask':-1,'pfOldestTaskPhase':-1,'pfOldestWaiterAgeUs':0,
 'pfLastIgnoredOffset':-1,'pfLastEndUs':-1,'pfLastEndId':-1,'pfLastReason':0};
void main(){test('final c18a708 observer generates synthetic one-second/slow-span evidence',(){
 var clock=0;
 final rows=<Map<String,dynamic>>[];
 final p=PassiveStageProbe(session:'a'*48,workerLimit:24,supplySnapshot:zeroSupply,automatic:false,testClockUs:()=>clock,
  emit:(e,f){rows.add({'event':e,'time':1792506000000+clock~/1000,...f});return true;},
  snapshot:()=>{'workers':24,'cacheCapacityBytes':536870912,'fileBytes':50810206197,
   'receivedBytes':1000,'verifiedBytes':1000,'deliveredBytes':1000,'cursor':0,
   'generation':0,'cursorGeneration':0,'contiguousForwardBytes':1000,
   'pendingRequired':0,'pendingTruncated':0,'frontTruncated':0,'cacheBytes':1000});
 final ids=<String,int?>{};
 final initial={'TASK':'POOL_QUEUE','ATTEMPT':'PRE_HEADERS','COMMIT':'COMMIT_QUEUE',
  'READ':'CACHE_READ','WAIT':'BLOCK_WAIT','FLUSH':'ADD_FLUSH','CLIENT':'CLIENT_QUEUE'};
 for(final e in initial.entries){ids[e.key]=p.begin(e.key,e.value,{'task':1,'block':0,'generation':0,'request':1});}
 p.level('poolQueue',1);
 clock=100000;p.phase(ids['ATTEMPT'],'FIRST_BODY_WAIT');
 clock=200000;p.body(ids['ATTEMPT'],1000);
 clock=300000;p.level('bodyActive',-1);p.phase(ids['ATTEMPT'],'VERIFY');
 clock=500000;
 for(final k in initial.keys.where((k)=>k!='TASK'))p.end(ids[k],'SUCCESS',operationResult:k=='FLUSH'?1:null);
 for(var n=1;n<=12;n++){
  clock=n*1000000;p.tick();
  if(n==8){clock=8250000;p.level('poolQueue',-1);p.end(ids['TASK'],'SUCCESS');}
 }
 p.stop('SESSION_CLOSE');
 expect(p.rejected,0);expect(p.observerErrors,0);
 File('../evidence/observer-fixture.json').writeAsStringSync(jsonEncode(rows));
 final openRows=<Map<String,dynamic>>[];clock=0;
 final q=PassiveStageProbe(session:'a'*48,workerLimit:24,supplySnapshot:zeroSupply,automatic:false,testClockUs:()=>clock,
  emit:(e,f){openRows.add({'event':e,'time':1792506000000+clock~/1000,...f});return true;},
  snapshot:()=>{'workers':24,'cacheCapacityBytes':536870912,'fileBytes':50810206197,
   'receivedBytes':0,'verifiedBytes':0,'deliveredBytes':0,'cursor':0,'generation':0,'cursorGeneration':0,
   'contiguousForwardBytes':0,'pendingRequired':1,'pendingTruncated':0,'frontTruncated':0,'cacheBytes':0});
 q.begin('TASK','POOL_QUEUE',{'task':1,'block':0,'generation':0,'request':1});q.level('poolQueue',1);
 for(var n=1;n<=12;n++){clock=n*1000000;q.tick();}
 q.stop('SESSION_CLOSE');
 File('../evidence/censored-fixture.json').writeAsStringSync(jsonEncode(openRows));
});}
