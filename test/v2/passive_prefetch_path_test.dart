import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'package:flauncher/playback/resource.dart';
Future<void> until(bool Function() ready)async{
 final end=DateTime.now().add(const Duration(seconds:4));
 while(!ready()){if(DateTime.now().isAfter(end))throw StateError('fixture deadline');await Future<void>.delayed(const Duration(milliseconds:10));}
}
void main(){
 test('real prefetch keeps fixed target, slow batch gates next batch, later trigger is visible',()async{
  final server=await HttpServer.bind(InternetAddress.loopbackIPv4,0),dir=await Directory.systemTemp.createTemp('supply-prefetch-');
  final gate=Completer<void>(),calls=<int>[],rows=<Map<String,dynamic>>[];
  const total=PlaybackSession.chunkSize*12;
  server.listen((r)async{
   final range=ByteRange.parse(r.headers.value('range'),total);calls.add(range.start);
   if(range.start==PlaybackSession.chunkSize*7)await gate.future;
   r.response.statusCode=206;r.response.contentLength=range.length;
   r.response.headers.set('Content-Range','bytes ${range.start}-${range.end}/$total');
   try{r.response.add(Uint8List(range.length));await r.response.close();}catch(_){}
  });
  late ResolvedMedia media;media=ResolvedMedia(file:ShareFile(share:const ShareCandidate(shareId:'fixture',name:'fixture'),id:'f',parentId:'0',name:'fixture.mkv',size:total),
   upstream:Uri.parse('http://127.0.0.1:${server.port}'),headers:const{},refresh:(_)async=>media);
  final p=PassiveStageProbe(session:'a'*48,workerLimit:8,automatic:false,emit:(e,f){rows.add({'event':e,...f});return true;});
  final session=PlaybackSession(id:'a'*48,media:media,directory:dir,workers:8,cacheBytes:256*1024*1024,passiveProbe:p,rollingPrefetch:false);
  try{
   session.prefetchFrom(0);
   await until(()=>calls.length==8 && p.supplySnapshot!()['pfDone']==7);
   session.prefetchFrom(PlaybackSession.chunkSize*2);p.tick();
   final slow=rows.lastWhere((r)=>r['event']=='passive_supply');
   expect(slow['pfDone'],7);expect(slow['pfPending'],1);expect(slow['pfExpected'],8);
   expect(slow['pfIgnoredRunning'],1);expect(slow['pfTarget'],total);expect(slow['pfLastIgnoredOffset'],PlaybackSession.chunkSize*2);
   expect(slow['pfOldestBlock'],PlaybackSession.chunkSize*7);expect(calls.contains(PlaybackSession.chunkSize*8),false);
   gate.complete();await until(()=>rows.any((r)=>r['event']=='passive_prefetch_event'&&r['reason']=='END'));
   expect(calls.contains(PlaybackSession.chunkSize*8),true);
   session.prefetchFrom(PlaybackSession.chunkSize*2);
   await until(()=>rows.where((r)=>r['event']=='passive_prefetch_event'&&r['reason']=='END').length==2);
   final starts=rows.where((r)=>r['event']=='passive_prefetch_event'&&r['reason']=='START').toList();
   expect(starts.length,2);expect(starts[1]['previousEndId'],starts[0]['window']);
   expect(starts[1]['previousEndUs'],greaterThanOrEqualTo(0));
   for(final end in rows.where((r)=>r['event']=='passive_prefetch_event'&&r['reason']=='BATCH_END')){
    expect(end['expected'],end['done']+end['failed']+end['pending']);
   }
  }finally{if(!gate.isCompleted)gate.complete();await session.close();await server.close(force:true);if(await dir.exists())await dir.delete(recursive:true);}
  File('../evidence/prefetch-path-fixture.json').writeAsStringSync(jsonEncode(rows));
 });
}
