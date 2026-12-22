import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flauncher/playback/fault_evidence_relay.dart';
void main(){TestWidgetsFlutterBinding.ensureInitialized();
 test('blocks aggregate and session ownership survives handoff',()async{
  final batches=<List<dynamic>>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(FaultEvidenceRelay.channel,(call)async{batches.add(call.arguments as List);return true;});
  final relay=FaultEvidenceRelay(enabled:true);
  for(final s in ['a'*48,'b'*48])for(var n=0;n<1000;n++)relay.record({'event':'cache_commit','session':s,'time':n,'bytes':524288,'task':n});
  relay.record({'event':'client_granted','session':'a'*48,'time':1,'request':8});await relay.flush();await relay.close();
  final rows=batches.expand((e)=>e).cast<Map>().toList();final summaries=rows.where((r)=>r['event']=='block_summary').toList();expect(summaries.length,2);expect(summaries.map((r)=>r['session']).toSet(),{'a'*48,'b'*48});for(final r in summaries){expect(r['cache_commit'],1000);expect(r['committedBytes'],524288000);}expect(rows.length,lessThan(100));expect(rows.any((r)=>r['event']=='client_granted'),true);
 });
 test('overflow and channel failures are bounded and observable',()async{
  final relay=FaultEvidenceRelay(enabled:true);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(FaultEvidenceRelay.channel,(call)async{throw PlatformException(code:'UNAVAILABLE');});
  for(var n=0;n<1000;n++)relay.record({'event':'client_arrival','session':'a'*48,'time':n});expect(relay.dropped,936);await relay.flush();expect(relay.sendFailures,1);expect(relay.dropped,1000);await relay.close();
 });
}
