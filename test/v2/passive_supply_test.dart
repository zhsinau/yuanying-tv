import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
void main(){
 test('required queue with actual free permits is integrated; promotion is not lost',(){
  var clock=0;final rows=<Map<String,dynamic>>[];
  final p=PassiveStageProbe(session:'a'*48,workerLimit:8,automatic:false,testClockUs:()=>clock,emit:(e,f){rows.add({'event':e,...f});return true;});
  p.level('poolHeld',8);final task=p.begin('TASK','POOL_QUEUE',{'prefetch':1});
  clock=1000000;p.promoteRequired(task); // full pool: no idle yet
  clock=2000000;p.level('poolHeld',-1);
  clock=3000000;p.phase(task,'DOWNLOAD_WAIT');
  clock=4000000;p.tick();p.stop('SESSION_CLOSE');
  final s=rows.lastWhere((r)=>r['event']=='passive_supply');
  expect(s['requiredTagIdleUs'],1000000);expect(s['requiredTagIdleSlotUs'],1000000);expect(s['requiredTagQueued'],0);
 });
 test('bounded supply events and broken snapshots stop only observer',(){
  final rows=<Map<String,dynamic>>[];
  final p=PassiveStageProbe(session:'a'*48,automatic:false,emit:(e,f){rows.add({'event':e,...f});return true;});
  for(var n=0;n<257;n++)p.supplyEvent('START',{'window':n});
  expect(p.stopReason,'PREFETCH_EVENT_LIMIT');expect(rows.where((r)=>r['event']=='passive_prefetch_event').length,256);
  expect(rows.last['event'],'passive_stop');
  final q=PassiveStageProbe(session:'a'*48,automatic:false,supplySnapshot:()=>throw StateError('fixture'),emit:(_,__)=>true);
  expect(q.tick,returnsNormally);expect(q.live,false);expect(q.stopReason,'SUPPLY_SNAPSHOT_ERROR');
 });
}
