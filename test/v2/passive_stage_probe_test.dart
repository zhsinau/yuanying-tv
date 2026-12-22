import 'dart:io';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:pool/pool.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'package:flauncher/playback/playback_budget.dart';

class Harness {
  int clock=0;
  final rows=<Map<String,dynamic>>[];
  late final PassiveStageProbe p;
  Harness({int limit=PassiveStageProbe.maxOutputBytes,int durationUs=180000000}) {
    p=PassiveStageProbe(session:'a'*48,automatic:false,testClockUs:()=>clock,
      outputLimit:limit,lifetime:Duration(microseconds:durationUs),emit:(e,f){rows.add({'event':e,...f});return true;});
  }
  Map<String,dynamic> account(String kind)=>rows.lastWhere((r)=>r['event']=='passive_account'&&r['kind']==kind);
}
void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  test('independent shared task, attempts, reads, waits and flushes reconcile',(){
    final h=Harness();
    final task=h.p.begin('TASK','POOL_QUEUE',{'task':7,'block':524288,'generation':2});
    h.p.level('poolQueue',1);h.clock=1000000;h.p.level('poolQueue',-1);h.p.level('poolHeld',1);h.p.phase(task,'POOL_CALLBACK');
    final attempt=h.p.begin('ATTEMPT','PRE_HEADERS',{'task':7,'attempt':1,'block':524288});h.p.level('httpActive',1);
    final w1=h.p.begin('WAIT','BLOCK_WAIT',{'task':7,'request':1,'block':524288});
    final w2=h.p.begin('WAIT','BLOCK_WAIT',{'task':7,'request':2,'block':524288});
    h.clock=2000000;h.p.phase(attempt,'FIRST_BODY_WAIT');h.p.body(attempt,100);
    h.clock=3000000;h.p.body(attempt,200);h.p.level('bodyActive',-1);h.p.level('httpActive',-1);h.p.end(attempt,'SUCCESS');
    h.clock=3500000;h.p.level('poolHeld',-1);h.p.end(task,'SUCCESS');h.p.end(w1,'SUCCESS');h.p.end(w2,'SUCCESS');
    final read=h.p.begin('READ','CACHE_READ',{'request':3,'block':524288});h.clock=3600000;h.p.end(read,'SUCCESS');
    for(var request=1;request<=3;request++){final f=h.p.begin('FLUSH','ADD_FLUSH',{'request':request,'block':524288});h.p.end(f,'SUCCESS');}
    h.p.stop('TEST_END');
    expect(h.account('TASK')['created'],1);expect(h.account('ATTEMPT')['created'],1);
    expect(h.account('WAIT')['created'],2);expect(h.account('FLUSH')['created'],3);expect(h.account('READ')['created'],1);
    final held=h.rows.lastWhere((r)=>r['event']=='passive_occupancy');
    expect(held['poolHeldSlotUs'],2500000);expect(held['poolHeld'],0);
    for(final k in ['TASK','ATTEMPT','WAIT','FLUSH','READ']){
      final a=h.account(k);expect(a['initialInFlight']+a['created'],a['ended']+a['inFlight']);
    }
  });
  test('birth selection survives several buckets and right-censors slow task',(){
    final h=Harness();h.p.begin('TASK','POOL_QUEUE',{'task':1});
    for(var i=1;i<=4;i++){h.clock=i*5000000;h.p.tick();}
    final unfinished=h.rows.where((r)=>r['event']=='passive_unfinished'&&r['kind']=='TASK').toList();
    expect(unfinished.length,4);expect(unfinished.last['ageUs'],20000000);
    h.clock=21000000;h.p.stop('TEST_END');
    expect(h.rows.any((r)=>r['event']=='passive_censored'&&r['kind']=='TASK'&&r['ageUs']==21000000),true);
    expect(h.account('TASK')['ended'],0);expect(h.account('TASK')['inFlight'],1);
    expect(h.rows.any((r)=>r['event']=='passive_open_distribution'&&r['reason']=='RIGHT_CENSORED'),true);
  });
  test('unselected failures count in population distributions and quota denied is explicit',(){
    final h=Harness();
    for(var i=0;i<320;i++){
      final id=h.p.begin('TASK','POOL_QUEUE',{'task':i});h.clock+=100;
      h.p.end(id,i%3==0?'FAILED':i%3==1?'CANCELLED':'SUCCESS');
    }
    h.p.stop('TEST_END');final a=h.account('TASK');
    expect(a['created'],320);expect(a['ended'],320);expect(a['selected'],2);expect(a['quotaDenied'],3);
    expect(a['success']+a['failed']+a['cancelled'],320);
    final counts=h.rows.where((r)=>r['event']=='passive_distribution'&&r['kind']=='TASK').fold<int>(0,(n,r)=>n+List.generate(r['groups'] as int,(i)=>r['c${i}Count'] as int).fold<int>(0,(a,b)=>a+b));
    expect(counts,320);
  });
  test('overlapping occupancy is slot-time, not summed wall shares',(){
    final h=Harness();h.p.level('poolHeld',2);h.clock=1000000;h.p.level('poolHeld',-1);h.clock=3000000;h.p.stop('TEST_END');
    final x=h.rows.lastWhere((r)=>r['event']=='passive_occupancy');
    expect(x['poolHeldSlotUs'],4000000);expect(x['windowUs'],3000000);expect(x['poolHeld'],1);
  });
  test('outer budget timeout does not release actual Pool callback observation',()async{
    final h=Harness();final pool=Pool(1);final gate=Completer<void>();
    final task=h.p.begin('TASK','POOL_QUEUE',{'task':1});h.p.level('poolQueue',1);
    final actual=pool.withResource(()async{
      h.p.level('poolQueue',-1);h.p.level('poolHeld',1);h.p.phase(task,'POOL_CALLBACK');
      try{await gate.future;}finally{h.p.level('poolHeld',-1);h.p.end(task,'CANCELLED');}
    });
    final budget=BlockBudget(const PlaybackTiming(demand:Duration(milliseconds:5),speculative:Duration(milliseconds:5)),required:true);
    await expectLater(budget.wait(actual),throwsA(isA<TimeoutException>()));
    h.clock=1000000;h.p.tick();expect(h.account('TASK')['ended'],0);
    expect(h.rows.lastWhere((r)=>r['event']=='passive_second')['poolHeld'],1);
    gate.complete();await actual;h.clock=2000000;h.p.stop('TEST_END');
    expect(h.account('TASK')['ended'],1);expect(h.account('TASK')['cancelled'],1);
    budget.dispose();await pool.close();
  });
  test('cancelled flush subscriber remains unfinished until original future ends',()async{
    final h=Harness();final gate=Completer<void>();final id=h.p.begin('FLUSH','ADD_FLUSH',{'request':9});
    h.p.level('flushActive',1);h.p.followFlush(id,gate.future);h.p.cancelled(id);
    h.clock=5000000;h.p.tick();expect(h.account('FLUSH')['ended'],0);
    gate.complete();await Future<void>.delayed(Duration.zero);h.clock=6000000;h.p.stop('TEST_END');
    expect(h.account('FLUSH')['cancelled'],1);
    expect(h.account('FLUSH')['operationSuccess'],1);
    expect(h.rows.lastWhere((r)=>r['event']=='passive_end'&&r['kind']=='FLUSH')['operationResult'],1);
  });
  test('body hot path emits no rows, bytes and recent-arrival separate from body stage',(){
    final h=Harness();final id=h.p.begin('ATTEMPT','FIRST_BODY_WAIT',{'task':1,'attempt':1});
    final before=h.rows.length;h.clock=1000;h.p.body(id,32);h.clock=2000;h.p.body(id,64);
    expect(h.rows.length,before);h.clock=1000000;h.p.tick();
    final x=h.rows.lastWhere((r)=>r['event']=='passive_second');expect(x['bodyBytes'],96);expect(x['lastBodyUs'],2000);expect(x['bodyActive'],1);
    h.p.stop('TEST_END');
  });
  test('deadline clamps observation to180sec and original caller is not cancelled',(){
    final h=Harness();h.p.begin('TASK','POOL_QUEUE',{'task':1});h.clock=181000000;h.p.tick();
    expect(h.p.live,false);final x=h.rows.last;expect(x['event'],'passive_stop');expect(x['reason'],'TIME_LIMIT');expect(x['elapsedUs'],180000000);
  });
  test('2MiB budget and reserve preserve terminal coverage without exception',(){
    final h=Harness(limit:300000);
    for(var n=0;n<10000 && h.p.live;n++){
      final id=h.p.begin('ATTEMPT','PRE_HEADERS',{'task':n});h.clock+=500000;h.p.end(id,'SUCCESS');h.p.tick();
    }
    if(h.p.live)h.p.stop('TEST_END');
    expect(h.p.outputBytes,lessThanOrEqualTo(300000));expect(h.rows.last['event'],'passive_stop');
    expect(h.rows.last['reason'],'OUTPUT_LIMIT');
  });
  test('throwing or rejecting sink stops only observer and retains no growing spans',(){
    final p=PassiveStageProbe(session:'a'*48,automatic:false,emit:(_,__)=>throw StateError('broken'));
    expect(p.live,false);expect(p.observerErrors,greaterThan(0));
    expect(()=>p.begin('TASK','POOL_QUEUE',{}),returnsNormally);expect(p.activeCount,0);
  });
  test('snapshot failure closes only additional observer with explicit stop reason',(){
    var clock=0;final rows=<Map<String,dynamic>>[];
    final p=PassiveStageProbe(session:'a'*48,automatic:false,testClockUs:()=>clock,
      emit:(e,f){rows.add({'event':e,...f});return true;},snapshot:()=>throw StateError('snapshot'));
    p.begin('TASK','POOL_QUEUE',{'task':1});clock=1000000;p.tick();
    expect(p.live,false);expect(rows.last['reason'],'SNAPSHOT_ERROR');
    expect(rows.last['observerErrors'],1);expect(rows.any((r)=>r['event']=='passive_censored'),true);
  });
  test('legacy relay has no passive channel or queue',(){
    final source=File('lib/playback/fault_evidence_relay.dart').readAsStringSync();
    expect(source.contains('recordPassive'),false);expect(source.contains('flushPassive'),false);
  });
  test('restored relay exactly matches protected 8222 behavior source',(){
    final current=File('lib/playback/fault_evidence_relay.dart').readAsBytesSync();
    final original=File('../../maintenance_8222/source/lib/playback/fault_evidence_relay.dart').readAsBytesSync();
    expect(current,original);
  });
}
