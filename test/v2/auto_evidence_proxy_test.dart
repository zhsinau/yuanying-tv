import 'package:flutter_test/flutter_test.dart';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flauncher/playback/fault_evidence_relay.dart';
import 'playback_acceptance_test.dart' show Rig,block;
void main(){TestWidgetsFlutterBinding.ensureInitialized();
 test('real proxy feeds bounded native evidence without real-time ADB',()async{
  expect(FaultEvidenceRelay.compiledEnabled,true);
  // This is a real loopback proxy test, not a widget HTTP stub.
  final oldOverride=HttpOverrides.current;HttpOverrides.global=null;
  final batches=<List<dynamic>>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(FaultEvidenceRelay.channel,(call)async{batches.add(call.arguments as List);return true;});
  final rig=await Rig.create(enabled:false,logging:true);
  try{
   expect(await rig.read(0,block-1),block);
   await Future<void>.delayed(const Duration(milliseconds:5200));await rig.log!.evidence.flush();
   final rows=batches.expand((b)=>b).cast<Map>().toList();
   for(final event in ['client_arrival','client_granted','client_headers_submit','client_first_data','client_slot_released','cache_sample','block_summary','upstream_headers','block_verified','cache_commit'])expect(rows.any((r)=>r['event']==event),true,reason:event);
   expect(rows.where((r)=>r['event']=='cache_commit').length,lessThanOrEqualTo(2));expect(rows.every((r)=>r['session']!=null),true);
   final cache=rows.firstWhere((r)=>r['event']=='cache_sample');expect(cache['contiguousForwardBytes'],isA<int>());
  }finally{await rig.close();HttpOverrides.global=oldOverride;}
 });
}
