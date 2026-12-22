import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_diagnostic_export.dart';
import 'playback_acceptance_test.dart' show Rig, block;
void main() {
 test('metrics build exports real blocks through authorized readonly API without injection',()async {
  final r=await Rig.create(enabled:false,logging:true);
  PlaybackDiagnosticExport? export;
  final client=HttpClient();
  try {
   expect(r.proxy.current!.acceptance,isNotNull);
   expect((await r.api('snapshot')).$1,404);
   expect((await r.api('outage',method:'POST',ms:1000)).$1,404);
   expect(await r.read(0,block-1),block);
   await Future<void>.delayed(const Duration(milliseconds:2200));await r.log!.flush();
   late int port;late String cap;
   export=PlaybackDiagnosticExport(Future.value(Directory('${r.scratch.path}/log')),enabled:true,
      onReady:(p,c){port=p;cap=c;});await export.start();
   final url=Uri.parse('http://127.0.0.1:$port/diagnostic/log');
   var q=await client.getUrl(url);var response=await q.close();expect(response.statusCode,403);await response.drain();
   q=await client.getUrl(url);q.headers.set('Authorization','Bearer $cap');response=await q.close();expect(response.statusCode,200);
   final body=await utf8.decoder.bind(response).join();
   final events=const LineSplitter().convert(body).map((x)=>jsonDecode(x) as Map).toList();
   for(final event in ['client_arrival','client_granted','client_headers_submit','client_first_data','client_slot_released','upstream_attempt','upstream_headers','cache_commit','block_complete','cache_sample']) {
    expect(events.any((r)=>r['event']==event),true,reason:event);
   }
   final commit=events.firstWhere((r)=>r['event']=='cache_commit');expect(commit['task'],isA<int>());expect(commit['bytes'],block);
   final sample=events.lastWhere((r)=>r['event']=='cache_sample');expect(sample['contiguousForwardBytes'],isA<int>());expect(sample['upstreamVerifiedBytes'],greaterThanOrEqualTo(block));
   expect(body, isNot(contains('DO_NOT_EXPORT')));expect(body,isNot(contains('http://')));expect(body,isNot(contains(cap)));
   q=await client.postUrl(url);q.headers.set('Authorization','Bearer $cap');response=await q.close();expect(response.statusCode,405);await response.drain();
  } finally {client.close(force:true);await export?.close();await r.close();}
 },skip:const bool.fromEnvironment('PLAYBACK_DIAGNOSTIC_METRICS')?false:'needs --dart-define=PLAYBACK_DIAGNOSTIC_METRICS=true');
}
