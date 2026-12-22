import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'package:flauncher/playback/resource.dart';

Future<void> until(bool Function() ok,{int seconds=8})async{
 final deadline=DateTime.now().add(Duration(seconds:seconds));
 while(!ok()){if(DateTime.now().isAfter(deadline))throw StateError('fixture timeout');await Future<void>.delayed(const Duration(milliseconds:10));}
}
class RollingFixture {
 final int blocks,tailTrim;final bool rolling,brokenObserver;final int? invalid;
 final hold=<int,Completer<void>>{},calls=<int,int>{},rows=<Map<String,dynamic>>[];
 late HttpServer upstream,local;late Directory dir;late PlaybackSession s;late PassiveStageProbe probe;
 final client=HttpClient();int active=0,peak=0;
 RollingFixture({this.blocks=48,this.rolling=true,this.invalid,this.brokenObserver=false,this.tailTrim=0});
 int get size=>blocks*PlaybackSession.chunkSize-tailTrim;
 void gate(int block)=>hold[block]=Completer<void>();
 Future<void> init()async{
  upstream=await HttpServer.bind(InternetAddress.loopbackIPv4,0);dir=await Directory.systemTemp.createTemp('rolling-fixture-');
  upstream.listen((r)async{
   final range=ByteRange.parse(r.headers.value('range'),size),index=range.start~/PlaybackSession.chunkSize;
   calls[index]=(calls[index]??0)+1;active++;if(active>peak)peak=active;
   try{
    if(hold[index]!=null)await hold[index]!.future;
    r.response.statusCode=index==invalid?200:206;r.response.contentLength=range.length;
    r.response.headers.set('Content-Range','bytes ${range.start}-${range.end}/$size');
    final data=Uint8List(range.length)..fillRange(0,range.length,index%251);
    r.response.add(data);await r.response.close();
   }catch(_){}finally{active--;}
  });
  late ResolvedMedia m;m=ResolvedMedia(file:ShareFile(share:const ShareCandidate(shareId:'fixture',name:'fixture'),id:'fixture',parentId:'0',name:'fixture.mkv',size:size),upstream:Uri.parse('http://127.0.0.1:${upstream.port}'),headers:const{},refresh:(_)async=>m);
  probe=PassiveStageProbe(session:'a'*48,workerLimit:24,automatic:false,emit:(e,f){rows.add({'event':e,...f});return !brokenObserver;});
  s=PlaybackSession(id:'a'*48,media:m,directory:dir,workers:24,cacheBytes:256*1024*1024,rollingPrefetch:rolling,passiveProbe:probe);
  local=await HttpServer.bind(InternetAddress.loopbackIPv4,0);local.listen((r){unawaited(s.serve(r));});
 }
 bool get ended=>rows.any((r)=>r['event']=='passive_prefetch_event'&&r['reason']=='END');
 Future<Uint8List> read([String? range])async{
  final req=await client.getUrl(Uri.parse('http://127.0.0.1:${local.port}'));if(range!=null)req.headers.set('Range',range);
  final response=await req.close();final bytes=BytesBuilder(copy:false);await for(final b in response){bytes.add(b);}return bytes.takeBytes();
 }
 void verify(Uint8List bytes){expect(bytes.length,size);for(var i=0;i<blocks;i++){expect(bytes[i*PlaybackSession.chunkSize],i%251);expect(bytes[(i+1)*PlaybackSession.chunkSize-1],i%251);}}
 Future<void> close()async{
  client.close(force:true);for(final g in hold.values){if(!g.isCompleted)g.complete();}
  await s.close();await upstream.close(force:true);await local.close(force:true);await Future<void>.delayed(const Duration(milliseconds:50));
  if(await dir.exists())await dir.delete(recursive:true);
 }
}
void main(){
 test('24 lanes replace completed tasks while a slow sibling still waits; baseline waits',()async{
  for(final rolling in [false,true]){
   final f=RollingFixture(rolling:rolling);f.gate(23);await f.init();
   try{
    f.s.prefetchFrom(0);await until(()=>f.calls.length>=(rolling?48:24)&&f.probe.supplySnapshot!()['pfDone']==(rolling?47:23));
    expect(f.calls.containsKey(24),rolling);expect(f.peak,lessThanOrEqualTo(24));
    f.s.prefetchFrom(PlaybackSession.chunkSize*2);f.probe.tick();
    final sample=f.rows.lastWhere((r)=>r['event']=='passive_supply');expect(sample['pfTarget'],f.size);expect(sample['pfMode'],rolling?1:0);expect(sample['pfPending'],1);
    f.hold[23]!.complete();await until(()=>f.ended);expect(f.calls.length,48);expect(f.calls.values.every((n)=>n==1),true);
   }finally{await f.close();}
   await File('../../maintenance_chunk_8229/evidence/prefetch-${rolling?1:0}-${PlaybackSession.chunkSize}.json').writeAsString(jsonEncode(f.rows));
  }
 });
 test('demand slow first block does not prevent rolling supply; delivery remains ordered',()async{
  final f=RollingFixture();f.gate(0);await f.init();
  try{
   final body=f.read();await until(()=>f.calls.containsKey(24));expect(f.hold[0]!.isCompleted,false);
   f.hold[0]!.complete();f.verify(await body.timeout(const Duration(seconds:10)));expect(f.calls.values.every((n)=>n==1),true);expect(f.peak,lessThanOrEqualTo(24));
  }finally{await f.close();}
 });
 test('two range consumers and speculative work share block tasks',()async{
  final f=RollingFixture(blocks:30);await f.init();
  try{final bodies=await Future.wait([f.read(),f.read()]);for(final b in bodies){f.verify(b);}expect(f.calls.values.every((n)=>n==1),true);}finally{await f.close();}
 });
 test('seek cancels old refill, old completion cannot clear or overwrite new window',()async{
  final f=RollingFixture(blocks:64);for(var i=0;i<24;i++){f.gate(i);}f.gate(63);await f.init();
  try{
   f.s.prefetchFrom(0);await until(()=>f.calls.length==24);
   f.s.seek(32*PlaybackSession.chunkSize);f.s.prefetchFrom(32*PlaybackSession.chunkSize);
   await until(()=>f.calls.containsKey(63));for(var i=0;i<24;i++){f.hold[i]!.complete();}
   await Future<void>.delayed(const Duration(milliseconds:100));
   expect(f.probe.supplySnapshot!()['pfCurrentRunning'],1);expect(f.calls.keys.any((n)=>n>=24&&n<32),false);
   f.hold[63]!.complete();await until(()=>f.probe.supplySnapshot!()['pfAnyRunning']==0);
   expect(f.s.acceptanceSnapshot()['cacheBytes'],lessThanOrEqualTo(32*PlaybackSession.chunkSize));
   for(var i=0;i<24;i++){expect(await File('${f.dir.path}/${i*PlaybackSession.chunkSize}.chunk').exists(),false);}
   for(var i=32;i<64;i++){expect(await File('${f.dir.path}/${i*PlaybackSession.chunkSize}.chunk').exists(),true);}
  }finally{await f.close();}
 });
 test('close prevents further refill and late old task registration',()async{
  final f=RollingFixture();for(var i=0;i<24;i++){f.gate(i);}await f.init();
  try{
   f.s.prefetchFrom(0);await until(()=>f.calls.length==24);await f.s.close();
   for(final g in f.hold.values){g.complete();}await Future<void>.delayed(const Duration(milliseconds:100));
   expect(f.calls.length,24);expect(f.s.acceptanceSnapshot()['cacheBytes'],0);
  }finally{await f.close();}
 });
 test('first range validation error stops refill without introducing retries',()async{
  final f=RollingFixture(invalid:7);for(var i=0;i<24;i++){if(i!=7)f.gate(i);}await f.init();
  try{
   f.s.prefetchFrom(0);await until(()=>f.calls.length==24);await Future<void>.delayed(const Duration(milliseconds:100));
   for(final g in f.hold.values){g.complete();}await until(()=>f.ended);
   expect(f.calls.length,24);expect(f.calls[7],1);expect(f.rows.lastWhere((r)=>r['event']=='passive_prefetch_event'&&r['reason']=='END')['endReason'],3);
  }finally{await f.close();}
 });
 test('diagnostic rejection cannot stop rolling playback supply',()async{
  final f=RollingFixture(brokenObserver:true);await f.init();
  try{f.verify(await f.read().timeout(const Duration(seconds:10)));expect(f.probe.live,false);expect(f.calls.length,48);}finally{await f.close();}
 });
 test('fixed cache window stops scheduling at capacity; no whole-file prefetch',()async{
  final f=RollingFixture(blocks:520);await f.init();
  try{f.s.prefetchFrom(0);await until(()=>f.ended,seconds:40);final limit=256*1024*1024~/PlaybackSession.chunkSize;expect(f.calls.length,limit);expect(f.calls.containsKey(limit),false);expect(f.s.acceptanceSnapshot()['cacheBytes'],256*1024*1024);expect(f.peak,lessThanOrEqualTo(24));}finally{await f.close();}
 });
}
