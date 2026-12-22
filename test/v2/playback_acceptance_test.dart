import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/playback_acceptance.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'package:flauncher/playback/resource.dart';
import '../support/wait.dart';

const block = PlaybackSession.chunkSize;
class Rig {
  final HttpServer upstream;
  final Directory scratch;
  late final LocalRangeProxy proxy;
  final client = HttpClient();
  PlaybackDiagnostic? log;
  late Uri video;
  int requests = 0;
  Rig(this.upstream,this.scratch);
  static Future<Rig> create({bool enabled=true,bool logging=false,
      Future<void> Function(HttpRequest,ByteRange)? handle}) async {
    final r=Rig(await HttpServer.bind(InternetAddress.loopbackIPv4,0),
        await Directory.systemTemp.createTemp('acceptance-fixture-'));
    if(logging)r.log=PlaybackDiagnostic(Future.value(Directory('${r.scratch.path}/log')));
    r.proxy=LocalRangeProxy(r.scratch,acceptanceEnabled:enabled,log:r.log);
    r.upstream.listen((q)async {
      r.requests++;
      final range=ByteRange.parse(q.headers.value('range'),block*16);
      if(handle!=null){await handle(q,range);return;}
      await respond(q,range);
    });
    late ResolvedMedia m;
    m=ResolvedMedia(file:ShareFile(share:const ShareCandidate(shareId:'offline',name:'synthetic'),
        id:'fixture',parentId:'0',name:'synthetic.mkv',size:block*16),
        upstream:Uri.parse('http://127.0.0.1:${r.upstream.port}/synthetic'),
        headers:{'Cookie':'DO_NOT_EXPORT','Authorization':'DO_NOT_EXPORT'},refresh:(_)async=>m);
    r.video=await r.proxy.open(m,workers:8,cacheBytes:256*1024*1024);
    return r;
  }
  static Future<void> respond(HttpRequest q,ByteRange range)async {
    q.response.statusCode=206;q.response.contentLength=range.length;
    q.response.headers.set('Content-Range','bytes ${range.start}-${range.end}/${block*16}');
    q.response.add(Uint8List(range.length)..fillRange(0,range.length,7));
    await q.response.close();
  }
  Uri endpoint(String operation)=>video.replace(path:'/acceptance/${proxy.current!.id}/$operation');
  Future<(int,String)> api(String op,{String method='GET',int? ms})async {
    final q=await client.openUrl(method,endpoint(op).replace(queryParameters:ms==null?null:{'ms':'$ms'}));
    final response=await q.close();
    return(response.statusCode,await utf8.decoder.bind(response).join());
  }
  Future<int> read(int start,int end)async {
    final q=await client.getUrl(video);q.headers.set('Range','bytes=$start-$end');
    final response=await q.close();expect(response.statusCode,206);
    expect(response.headers.value('Content-Range'),'bytes $start-$end/${block*16}');
    var bytes=0;await for(final part in response){expect(part.every((b)=>b==7),true);bytes+=part.length;}
    return bytes;
  }
  Future<void> close()async {
    await settle(); // Allow peer flush/cache-read handles to release on Windows.
    client.close(force:true);await disposeProxy(proxy);await upstream.close(force:true);
    await log?.close();
    await deleteWhenReleased(scratch);
  }
}
Future<void> settle()async=>Future<void>.delayed(const Duration(milliseconds:180));
void main(){
  test('ordinary builds expose neither probe nor injection endpoint',()async {
    final r=await Rig.create(enabled:false);
    try{expect(r.proxy.current!.acceptance,isNull);expect((await r.api('snapshot')).$1,404);
      expect(await r.read(0,block-1),block);expect(r.requests,greaterThan(0));
    }finally{await r.close();}
  });
  test('snapshot is read-only, credential-free and distinguishes capacity from stock',()async {
    final r=await Rig.create();
    try{final (code,body)=await r.api('snapshot');expect(code,200);
      final row=jsonDecode(body);expect(row['cacheBytes'],0);expect(row['cacheCapacityBytes'],256*1024*1024);
      expect(row['contiguousForwardBytes'],isNull);expect(row['cursor'],isNull);
      expect(body.contains('DO_NOT_EXPORT'),false);expect(body.contains('http:'),false);
      expect(r.requests,0);expect(r.proxy.current!.closed,false);
    }finally{await r.close();}
  });
  test('only complete validated blocks enter cache and telemetry records verified bytes',()async {
    final r=await Rig.create();
    try{await r.read(0,block-1);await until(()=>r.proxy.current!.acceptanceSnapshot()['cursor']==block);
      final s=r.proxy.current!.acceptanceSnapshot();
      expect(s['upstreamVerifiedBytes'],greaterThanOrEqualTo(block));
      expect(s['upstreamReceivedBytes'],greaterThanOrEqualTo(s['upstreamVerifiedBytes']));
      expect(s['cursor'],block);expect(s['cursorMeaning'],'PROXY_DELIVERY_NOT_DECODED_PLAYHEAD');
      expect(s['cacheBytes'],greaterThanOrEqualTo(block));expect(s['cacheIntervals'],isNotEmpty);
      expect(s['contiguousForwardBytes'],greaterThanOrEqualTo(0));
    }finally{await r.close();}
  });
  test('continuous stock stops at holes despite larger total occupied cache',()async {
    final gate=Completer<void>();
    final r=await Rig.create(handle:(q,range)async {
      if(range.start==block*2)await gate.future;
      await Rig.respond(q,range);
    });
    try{r.proxy.current!.prefetchFrom(0);
      r.proxy.current!.acceptance!.delivered(0,0,1,0);
      await until((){final now=r.proxy.current!.acceptanceSnapshot();
        return now['contiguousForwardBytes']==block*2 && (now['cacheBytes'] as int)>block*2;});
      final s=r.proxy.current!.acceptanceSnapshot();
      expect(s['contiguousForwardBytes'],block*2);
      expect(s['cacheBytes'],greaterThan(block*2));
      expect(s['pendingSpeculative'],greaterThan(0));
      gate.complete();
      await until(()=>r.proxy.current!.acceptanceSnapshot()['contiguousForwardBytes']==block*16);
    }finally{if(!gate.isCompleted)gate.complete();await r.close();}
  });
  test('Seek invalidates old cursor measurement without changing generation algorithm',()async {
    final r=await Rig.create();
    try{await r.read(0,block-1);await until(()=>r.proxy.current!.acceptanceSnapshot()['cursor']==block);r.proxy.current!.seek(block*8);
      expect(r.proxy.current!.acceptanceSnapshot()['contiguousForwardBytes'],isNull);
      await r.read(block*8,block*9-1);
      // Peer consumption can precede the proxy flush callback.
      await until(()=>r.proxy.current!.acceptanceSnapshot()['cursor']==block*9);
    }finally{await r.close();}
  });
  test('tail/index bytes are counted but cannot move forward delivery cursor',()async {
    final r=await Rig.create();
    try{await r.read(0,block-1);await until(()=>r.proxy.current!.acceptanceSnapshot()['cursor']==block);await r.read(block*15,block*16-1);
      await until(()=>r.proxy.current!.acceptanceSnapshot()['localDeliveredBytes']==block*2);
      final s=r.proxy.current!.acceptanceSnapshot();expect(s['cursor'],block);
      expect(s['localDeliveredBytes'],block*2);
    }finally{await r.close();}
  });
  for(final seconds in [3,5,10,30]){
    test('${seconds}s configured outage preserves cached local HTTP and cancels explicitly',()async {
      final r=await Rig.create();
      try{r.proxy.current!.prefetchFrom(0);
      await until(()=>r.proxy.current!.acceptanceSnapshot()['cacheBytes']==block*16);final before=r.requests;
        expect((await r.api('outage',method:'POST',ms:seconds*1000)).$1,200);
        expect(r.proxy.current!.acceptance!.blocked,true);
        expect(await r.read(0,block-1),block);expect(r.requests,before);
        expect((await r.api('snapshot')).$1,200);
        expect((await r.api('outage',method:'POST',ms:0)).$1,200);
        expect(r.proxy.current!.acceptance!.blocked,false);expect(r.proxy.current!.closed,false);
      }finally{await r.close();}
    });
  }
  test('automatic restoration allows uncached demand to recover using unchanged retries',()async {
    final r=await Rig.create();
    try{await r.api('outage',method:'POST',ms:300);
      expect(r.requests,0);final timer=Stopwatch()..start();
      expect(await r.read(0,block-1),block);expect(timer.elapsedMilliseconds,greaterThanOrEqualTo(300));
      expect(r.proxy.current!.acceptance!.blocked,false);
      expect(r.proxy.current!.diagnostics['transportRetries'],greaterThan(0));
      expect(r.proxy.current!.failureKind,isNull);
    }finally{await r.close();}
  });
  test('injection terminates active upstream without terminating local services',()async {
    final started=Completer<void>(),gate=Completer<void>();var first=true;
    final r=await Rig.create(handle:(q,range)async {
      if(first){first=false;started.complete();await gate.future;}
      try{await Rig.respond(q,range);}catch(_){}
    });
    try{final read=r.read(0,block-1);await started.future;
      await r.api('outage',method:'POST',ms:300);
      expect((await r.api('snapshot')).$1,200);gate.complete();
      expect(await read,block);expect(r.proxy.current!.closed,false);
    }finally{if(!gate.isCompleted)gate.complete();await r.close();}
  });
  test('invalid durations and methods cannot arm injection',()async {
    final r=await Rig.create();
    try{for(final ms in [-1,60001])expect((await r.api('outage',method:'POST',ms:ms)).$1,400);
      expect((await r.api('outage',ms:500)).$1,405);
      expect(r.proxy.current!.acceptance!.blocked,false);expect(r.requests,0);
    }finally{await r.close();}
  });
  test('probe shutdown cancels automatic timer and clears socket callbacks',()async {
    final events=<String>[];final p=PlaybackAcceptance((e,_)=>events.add(e));
    var aborts=0;p.upstreamAborts.add(()=>aborts++);p.outage(100);expect(aborts,1);
    p.dispose();await settle();expect(p.blocked,false);expect(p.upstreamAborts,isEmpty);
    expect(events,['injection_start']);expect(()=>p.outage(1),throwsArgumentError);
  });
  test('throughput uses completed monotonic buckets and excludes partial second',()async {
    final p=PlaybackAcceptance((_,__){});
    try{p.receive(1000);expect(p.snapshot()['upstreamWindowMs'],0);
      await Future<void>.delayed(const Duration(milliseconds:1050));
      expect(p.snapshot()['upstreamWindowBytes'],1000);
      expect(p.snapshot()['upstreamWindowBps'],8000);
    }finally{p.dispose();}
  });
  test('event ring is bounded and never retains URL/header/error strings',()async {
    final p=PlaybackAcceptance((_,__){});
    try{for(var i=0;i<300;i++)p.trace('range_begin',{'request':i,'Cookie':'secret',
        'url':'https://signed.invalid/token','reason':'https://secret.invalid'});
      expect(p.events.length,128);expect(p.events.first['request'],172);
      expect(jsonEncode(p.events).contains('secret'),false);
      expect(jsonEncode(p.events).contains('https:'),false);
    }finally{p.dispose();}
  });
  test('redacted persistent export includes cache/request metrics but no credentials',()async {
    final r=await Rig.create(logging:true);
    try{await r.read(0,block-1);await Future<void>.delayed(const Duration(milliseconds:1100));
      await r.log!.flush();final (status,body)=await r.api('log');expect(status,200);
      expect(body.contains('cache_sample'),true);expect(body.contains('cacheBytes'),true);
      expect(body.contains('range_begin'),true);expect(body.contains('DO_NOT_EXPORT'),false);
      expect(body.contains('Cookie'),false);expect(body.length,lessThanOrEqualTo(8*1024*1024));
    }finally{await r.close();}
  });
  test('stale session and unrelated loopback service remain isolated from injection',()async {
    final r=await Rig.create();
    final unrelated=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
    unrelated.listen((q){q.response.write('unaffected');q.response.close();});
    try{await r.api('outage',method:'POST',ms:1000);
      final response=await(await r.client.getUrl(Uri.parse('http://127.0.0.1:${unrelated.port}/'))).close();
      expect(await utf8.decoder.bind(response).join(),'unaffected');
      final wrong=await(await r.client.getUrl(r.endpoint('snapshot').replace(path:'/acceptance/stale/snapshot'))).close();
      expect(wrong.statusCode,404);await wrong.drain<void>();
      expect(r.proxy.current!.closed,false);
    }finally{await unrelated.close(force:true);await r.close();}
  });
  for(final invalid in ['wrong-range','short-body']){
    test('diagnostic mode never caches or accepts $invalid',()async {
      final r=await Rig.create(handle:(q,range)async {
        if(invalid=='short-body'){
          final socket=await q.response.detachSocket(writeHeaders:false);
          socket.write('HTTP/1.1 206 Partial Content\r\nContent-Length: ${range.length}\r\nContent-Range: bytes ${range.start}-${range.end}/${block*16}\r\n\r\n');
          socket.add(Uint8List(32));await socket.flush();socket.destroy();return;
        }
        q.response.statusCode=206;q.response.contentLength=range.length;
        q.response.headers.set('Content-Range','bytes 1-${range.end+1}/${block*16}');
        q.response.add(Uint8List(range.length));await q.response.close();
      });
      try{try{await r.read(0,block-1);}catch(_){}
        final s=r.proxy.current!.acceptanceSnapshot();
        expect(s['upstreamVerifiedBytes'],0);expect(s['cacheBytes'],0);
        expect(s['localDeliveredBytes'],0);expect(r.proxy.current!.failureKind,isNotNull);
      }finally{await r.close();}
    });
  }
  test('full 30-second auto-restoration leaves cached HTTP alive throughout',()async {
    final r=await Rig.create();
    try{r.proxy.current!.prefetchFrom(0);
      await until(()=>r.proxy.current!.acceptanceSnapshot()['cacheBytes']==block*16);final count=r.requests;
      await r.api('outage',method:'POST',ms:30000);final clock=Stopwatch()..start();
      while(clock.elapsedMilliseconds<30000){
        expect(await r.read(0,block-1),block);expect((await r.api('snapshot')).$1,200);
        expect(r.requests,count);
        await Future<void>.delayed(const Duration(seconds:5));
      }
      expect(r.proxy.current!.acceptance!.blocked,false);
      final (_,body)=await r.api('events');
      expect(body.contains('AUTO_RESTORE'),true);expect(r.proxy.current!.closed,false);
    }finally{await r.close();}
  },timeout:const Timeout(Duration(seconds:45)));
}
