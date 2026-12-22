import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'package:flauncher/playback/resource.dart';
import '../support/wait.dart';

class Fixture {
  final rows=<Map<String,dynamic>>[];
  final calls=<int,int>{};
  final data=Uint8List.fromList(List.generate(PlaybackSession.chunkSize*3+17,(i)=>i%251));
  late HttpServer server;late Directory dir;late LocalRangeProxy proxy;late Uri uri;
  final client=HttpClient();
  Future<void> init({bool observed=true,bool invalid=false,bool failFirstBody=false}) async {
    server=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
    server.listen((r)async{
      final range=ByteRange.parse(r.headers.value('range'),data.length);
      calls[range.start]=(calls[range.start]??0)+1;
      await Future<void>.delayed(const Duration(milliseconds:10));
      r.response.statusCode=invalid?200:206;
      r.response.headers.set('Content-Range','bytes ${range.start}-${range.end}/${data.length}');
      r.response.contentLength=range.length;
      if(failFirstBody && range.start==0 && calls[0]==1){
        final socket=await r.response.detachSocket(writeHeaders:true);
        socket.add(Uint8List.sublistView(data,0,1024));await socket.flush();
        await socket.close();return;
      }
      try{r.response.add(Uint8List.sublistView(data,range.start,range.end+1));await r.response.close();}catch(_){}
    });
    dir=await Directory.systemTemp.createTemp('passive-http-');proxy=LocalRangeProxy(dir);
    late ResolvedMedia m;
    m=ResolvedMedia(file:ShareFile(share:const ShareCandidate(shareId:'fixture',name:'fixture'),id:'file',parentId:'0',name:'fixture.mkv',size:data.length),
      upstream:Uri.parse('http://127.0.0.1:${server.port}'),headers:const{},refresh:(_)async=>m);
    uri=await proxy.open(m,workers:8,cacheBytes:256*1024*1024);
    if(observed)proxy.current!.passive=PassiveStageProbe(session:proxy.current!.id,
      emit:(e,f){rows.add({'event':e,...f});return true;});
  }
  Future<List<int>> read([String? range])async{
    final r=await client.getUrl(uri);if(range!=null)r.headers.set('Range',range);
    final response=await r.close();return response.fold<List<int>>([], (a,b)=>a..addAll(b)).timeout(const Duration(seconds:5));
  }
  Future<void> close() async {client.close(force:true);await disposeProxy(proxy);await server.close(force:true);await deleteWhenReleased(dir);}
}
void main(){
  test('actual partial body retry has separate backoff and no occupied body slot',()async{
    final f=Fixture();await f.init(failFirstBody:true);
    try{expect(await f.read(),f.data);}finally{await f.close();}
    expect(f.calls[0],2);
    final failed=f.rows.firstWhere((r)=>r['event']=='passive_end'&&r['kind']=='ATTEMPT'&&r['reason']=='FAILED');
    final stages=<int,int>{for(var i=0;i<(failed['stageCount'] as int);i++)failed['s${i}Code'] as int:failed['s${i}Us'] as int};
    expect(stages[PassiveStageProbe.phases.indexOf('BACKOFF')],greaterThan(0));
    expect(stages[PassiveStageProbe.phases.indexOf('ATTEMPT_ERROR')],isNotNull);
    final end=f.rows.lastWhere((r)=>r['event']=='passive_occupancy');
    expect(end['bodyActive'],0);
    expect(end['bodyActiveSlotUs'],lessThan(end['httpActiveSlotUs'] as int));
  });
  test('actual proxy: passive on/off preserves full body and unaligned range',()async{
    for(final on in [false,true]){
      final f=Fixture();await f.init(observed:on);
      try{
        expect(await f.read(),f.data);
        expect(await f.read('bytes=123-123456'),f.data.sublist(123,123457));
      }finally{await f.close();}
      if(on){
        expect(f.rows.any((r)=>r['event']=='passive_end'&&r['kind']=='TASK'),true);
        expect(f.rows.any((r)=>r['event']=='passive_end'&&r['kind']=='ATTEMPT'),true);
        expect(f.rows.any((r)=>r['event']=='passive_end'&&r['kind']=='READ'),true);
        expect(f.rows.any((r)=>r['event']=='passive_end'&&r['kind']=='FLUSH'),true);
        for(final r in f.rows.where((r)=>r['event']=='passive_account'))expect(r['created'],r['ended']+r['inFlight']);
      }else{expect(f.rows,isEmpty);}
    }
  });
  test('actual proxy: two requests share upstream tasks, cache hit is independent read',()async{
    final f=Fixture();await f.init();
    try{
      final result=await Future.wait([f.read(),f.read()]);for(final r in result)expect(r,f.data);
      expect(f.calls.values.every((n)=>n==1),true);
      final before=f.calls.values.fold<int>(0,(a,b)=>a+b);
      expect(await f.read('bytes=0-1000'),f.data.sublist(0,1001));
      expect(f.calls.values.fold<int>(0,(a,b)=>a+b),before);
    }finally{await f.close();}
    final waits=f.rows.where((r)=>r['event']=='passive_birth'&&r['kind']=='WAIT');
    expect(waits.any((r)=>(r['task'] as int)>0),true);
    expect(f.rows.lastWhere((r)=>r['event']=='passive_account'&&r['kind']=='READ')['created'],greaterThan(0));
    expect(f.rows.lastWhere((r)=>r['event']=='passive_account'&&r['kind']=='CLIENT')['created'],3);
  });
  test('actual proxy: invalid upstream range remains a failed playback response',()async{
    final f=Fixture();await f.init(invalid:true);
    try{
      try{expect(await f.read(),isEmpty);}catch(e){expect(e,isA<Exception>());}
    }finally{await f.close();}
    expect(f.rows.any((r)=>r['event']=='passive_end'&&r['kind']=='TASK'&&r['reason']=='FAILED'),true);
    expect(f.rows.any((r)=>r['event']=='passive_end'&&r['kind']=='ATTEMPT'&&r['reason']=='FAILED'),true);
  });
  test('actual proxy: observer sink failure does not alter body or cache path',()async{
    final f=Fixture();await f.init(observed:false);
    f.proxy.current!.passive=PassiveStageProbe(session:f.proxy.current!.id,emit:(_,__)=>throw StateError('offline'));
    try{expect(await f.read(),f.data);expect(f.proxy.current!.passive!.live,false);}finally{await f.close();}
  });
}
