import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'package:flauncher/playback/playback_diagnostic_export.dart';
import '../support/wait.dart';

const sessionA='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const sessionB='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
void main() {
  late Directory root;
  setUp(() async { root=await Directory.systemTemp.createTemp('export-fixture-'); });
  tearDown(() async { await deleteWhenReleased(root); });
  Future<void> legacy(List<Map<String,dynamic>> rows,{int segment=0}) async {
    await File('${root.path}/playback-$segment.jsonl').writeAsString(
      '${rows.map(jsonEncode).join('\n')}\n');
  }
  Map<String,dynamic> event(String name,int time,{String session=sessionA,
      Map<String,dynamic> extra=const {}})=>{'event':name,'time':time,'session':session,...extra};
  Future<DiagnosticExportSnapshot> scan()=>PlaybackDiagnosticExport.readSnapshot(Future.value(root));
  test('ordinary builds default disabled and create no directory or socket',()async {
    expect(PlaybackDiagnosticExport.compiledEnabled,false);
    var ready=false;
    final service=PlaybackDiagnosticExport(Future.value(Directory('${root.path}/absent')),
      onReady:(_,__)=>ready=true);
    await service.start(); await service.close();
    expect(ready,false); expect(await Directory('${root.path}/absent').exists(),false);
  });
  test('old8194 JSONL is exported without creating a media session',()async {
    await legacy([event('player_launch',1),event('range_begin',2,extra:{'request':1,'start':0,'end':99})]);
    final s=await scan();expect(s.log,contains('range_begin'));
    expect(s.index['sessions'][0]['session'],sessionA);
    expect(s.index['sessions'][0]['actualExitCause'],'UNKNOWN');
  });
  test('normal player return is an observation not proof of BACK cause',()async {
    await legacy([event('player_launch',1),event('player_return',2,extra:{'reason':'RECEIPT_RETURN'}),event('session_close',3)]);
    final e=(await scan()).index['sessions'][0];
    expect(e['exitObservation'],'PLAYER_RETURN_OBSERVED');expect(e['actualExitCause'],'UNKNOWN');
  });
  test('proxy failure and unknown player return do not claim player root cause',()async {
    await legacy([event('range_end',1,extra:{'reason':'REQUIRED_BLOCK_FAILED'}),
      event('player_return',2,extra:{'reason':'RETURN_CAUSE_UNKNOWN'})]);
    final e=(await scan()).index['sessions'][0];expect(e['requestFailuresObserved'],1);
    expect(e['actualExitCause'],'UNKNOWN');
  });
  test('owner close without player receipt has separate semantics',()async {
    await legacy([event('session_close',1)]);
    expect((await scan()).index['sessions'][0]['exitObservation'],'OWNER_CLOSE_ONLY');
  });
  test('forced process termination leaves persisted evidence with unknown cause',()async {
    await legacy([event('player_launch',1),event('cache_sample',2)]);
    final e=(await scan()).index['sessions'][0];expect(e['exitObservation'],'NO_TERMINAL_RECORD');
    expect(e['actualExitCause'],'UNKNOWN');
  });
  test('writer normal close then restarted reader retains logs',()async {
    final writer=PlaybackDiagnostic(Future.value(root));
    writer.record('player_launch',{'session':sessionA});await writer.close();
    expect((await scan()).log,contains(sessionA));expect((await scan()).log,contains(sessionA));
  });
  test('session switch preserves both sessions and segment ranges',()async {
    await legacy([event('player_launch',1),event('session_close',2)],segment:1);
    await legacy([event('player_launch',3,session:sessionB)]);
    final e=(await scan()).index['sessions'];expect(e.length,2);
    expect(e[0]['session'],sessionB);expect(e[1]['segments'],[1]);
  });
  test('recent index limited to32 without losing available log records',()async {
    await legacy(List.generate(40,(i)=>event('player_launch',i,
      session:i.toRadixString(16).padLeft(48,'0'))));
    final s=await scan();expect(s.index['sessions'].length,32);expect(s.index['sessionsTruncated'],true);
    expect(const LineSplitter().convert(s.log).length,40);
  });
  test('credentials URLs identities arbitrary strings never exported',()async {
    await legacy([event('player_return',1,extra:{'Cookie':'secret','token':'secret',
      'uri':'https://host/?signature=secret','filename':'secret.mkv','media':'sensitive',
      'reason':'SECRET_TOKEN','kind':'raw_sensitive_exception'})]);
    final s=await scan();expect(s.log, isNot(contains('secret')));
    expect(s.log,isNot(contains('SECRET')));expect(s.log,isNot(contains('sensitive')));
  });
  test('partial append and malformed rows reported, never invent terminal',()async {
    await File('${root.path}/playback-0.jsonl').writeAsString(
      '${jsonEncode(event('player_launch',1))}\ninvalid\n{"event":"player_return"');
    final s=await scan();expect(s.index['incomplete'],true);expect(s.index['skippedRecords'],2);
    expect(s.index['sessions'][0]['returnObserved'],false);
  });
  test('missing old directory produces empty readonly index and no create',()async {
    final absent=Directory('${root.path}/missing');
    final s=await PlaybackDiagnosticExport.readSnapshot(Future.value(absent));
    expect(s.index['sessions'],isEmpty);expect(await absent.exists(),false);
  });
  test('only four fixed segments read; neighboring private data ignored',()async {
    await legacy([event('player_launch',1)]);
    await File('${root.path}/cookie.json').writeAsString('DO_NOT_EXPORT');
    await File('${root.path}/playback-4.jsonl').writeAsString('DO_NOT_EXPORT');
    expect((await scan()).log,isNot(contains('DO_NOT_EXPORT')));
  });
  test('reading never mutates old8194 files',()async {
    await legacy([event('cache_sample',1)]);
    final f=File('${root.path}/playback-0.jsonl');final before=await f.readAsBytes();
    await scan();await scan();expect(await f.readAsBytes(),before);
  });
  test('loopback authentication methods and paths are constrained',()async {
    await legacy([event('player_launch',1)]);
    final ready=Completer<(int,String)>();
    final server=PlaybackDiagnosticExport(Future.value(root),enabled:true,
      onReady:(p,c)=>ready.complete((p,c)));
    await server.start();final (port,key)=await ready.future;
    final client=HttpClient();
    Future<(int,String)> request(String path,{String method='GET',String? credential})async {
      final r=await client.openUrl(method,Uri.parse('http://127.0.0.1:$port$path'));
      if(credential!=null)r.headers.set('Authorization','Bearer $credential');
      final response=await r.close();return(response.statusCode,await utf8.decoder.bind(response).join());
    }
    try {
      expect((await request('/diagnostic/log')).$1,403);
      expect((await request('/diagnostic/log',credential:'wrong')).$1,403);
      expect((await request('/diagnostic/log',credential:key)).$2,contains(sessionA));
      expect((await request('/diagnostic/index',credential:key)).$1,200);
      expect((await request('/diagnostic/log',method:'POST',credential:key)).$1,405);
      expect((await request('/diagnostic/log?file=cookie',credential:key)).$1,404);
      expect((await request('/diagnostic/save',credential:key)).$1,404);
    } finally {client.close(force:true);await server.close();}
  });
  test('expiry shuts service automatically without touching logs',()async {
    final ready=Completer<int>();
    final server=PlaybackDiagnosticExport(Future.value(root),enabled:true,
      lifetime:const Duration(milliseconds:30),onReady:(p,_)=>ready.complete(p));
    await server.start();final port=await ready.future;
    await Future<void>.delayed(const Duration(milliseconds:100));
    final client=HttpClient();
    try {await expectLater(client.getUrl(Uri.parse('http://127.0.0.1:$port/diagnostic/log')),throwsA(isA<SocketException>()));}
    finally {client.close(force:true);await server.close();}
  });
  test('app restart gets new capability and reads same historical files',()async {
    await legacy([event('player_launch',1)]);final keys=<String>[];
    for(var i=0;i<2;i++) {
      final service=PlaybackDiagnosticExport(Future.value(root),enabled:true,onReady:(_,k)=>keys.add(k));
      await service.start();expect((await scan()).log,contains(sessionA));await service.close();
    }
    expect(keys.length,2);expect(keys[0],isNot(keys[1]));
  });
  test('directory discovery failure is contained',()async {
    final directory=Completer<Directory>();
    final service=PlaybackDiagnosticExport(directory.future,enabled:true);
    final start=service.start();directory.completeError(FileSystemException('synthetic'));
    await start;await service.close();
  });
  test('all four oversized files are bounded to8MiB and marked incomplete',()async {
    for(var i=0;i<4;i++) {
      await File('${root.path}/playback-$i.jsonl').writeAsString('x'*(2*1024*1024+20));
    }
    final s=await scan();expect(s.index['inputBytes'],8*1024*1024);
    expect(s.index['incomplete'],true);expect(s.log,isEmpty);
  });
  test('close during startup cannot leave server or expose key',()async {
    final directory=Completer<Directory>();var ready=false;
    final service=PlaybackDiagnosticExport(directory.future,enabled:true,onReady:(_,__)=>ready=true);
    final starting=service.start();await service.close();directory.complete(root);
    await starting;expect(ready,false);
  });
  test('old8194 cancellation and window reasons retained exactly',()async {
    await legacy([event('range_end',1,extra:{'reason':'SESSION_CANCELLED'}),
      event('prefetch_released',2,extra:{'reason':'WINDOW_FINISHED'}),
      event('block_not_completed',3,extra:{'reason':'SPECULATIVE_FAILED'})]);
    final s=await scan();expect(s.log,contains('SESSION_CANCELLED'));
    expect(s.log,contains('WINDOW_FINISHED'));expect(s.log,contains('SPECULATIVE_FAILED'));
  });
  test('concurrent export is bounded toone active scan',()async {
    await legacy(List.generate(5000,(i)=>event('cache_sample',i)));
    final ready=Completer<(int,String)>();
    final service=PlaybackDiagnosticExport(Future.value(root),enabled:true,
      onReady:(p,k)=>ready.complete((p,k)));
    await service.start();final (port,key)=await ready.future;
    final client=HttpClient();
    Future<int> request()async {
      final q=await client.getUrl(Uri.parse('http://127.0.0.1:$port/diagnostic/log'));
      q.headers.set('Authorization','Bearer $key');final r=await q.close();
      await r.drain<void>();return r.statusCode;
    }
    try {final statuses=await Future.wait([request(),request()]);
      expect(statuses..sort(),[200,503]);}
    finally {client.close(force:true);await service.close();}
  });
  test('over32768 valid records retain latest failure and exit, discard oldest',()async {
    final latest=List.generate(9000,(i)=>event('cache_hit',24000+i));
    latest.addAll([event('range_end',33000,extra:{'reason':'REQUIRED_BLOCK_FAILED'}),
      event('player_return',33001,extra:{'reason':'RETURN_CAUSE_UNKNOWN'}),
      event('session_close',33002)]);
    await legacy(List.generate(12000,(i)=>event('cache_hit',i)),segment:2);
    await legacy(List.generate(12000,(i)=>event('cache_hit',12000+i)),segment:1);
    await legacy(latest);
    final s=await scan();final lines=const LineSplitter().convert(s.log).map(jsonDecode).toList();
    expect(lines.length,32768);expect(lines.first['time'],235);expect(lines.last['time'],33002);
    expect(s.index['scannedRecords'],33003);expect(s.index['validRecords'],33003);
    expect(s.index['exportTruncatedRecords'],235);expect(s.index['exportTruncated'],true);
    expect(s.index['incomplete'],false);expect(s.index['damagedRecords'],0);
    expect(s.index['retainedFirstMs'],235);expect(s.index['retainedLastMs'],33002);
    expect(s.index['sessions'][0]['returnObserved'],true);
    expect(s.index['sessions'][0]['ownerCloseObserved'],true);
    expect(s.index['sessions'][0]['requestFailuresObserved'],1);
  });
  test('damaged invalid and partial records do not consume retention slots',()async {
    await legacy(List.generate(11000,(i)=>event('cache_hit',i)),segment:3);
    await legacy(List.generate(11000,(i)=>event('cache_hit',11000+i)),segment:2);
    await legacy(List.generate(10769,(i)=>event('cache_hit',22000+i)),segment:1);
    await File('${root.path}/playback-0.jsonl').writeAsString(
      'bad-json\n{"event":"unknown","time":1}\n${jsonEncode(event('session_close',40000))}\npartial');
    final s=await scan();expect(s.index['validRecords'],32770);
    expect(s.index['exportTruncatedRecords'],2);expect(s.index['skippedRecords'],3);
    expect(s.index['damagedRecords'],2);expect(s.index['incomplete'],true);
    expect(s.index['sessions'][0]['ownerCloseObserved'],true);
  });
  test('retained append tail is output in stable time order',()async {
    await legacy([event('cache_hit',5),event('cache_hit',3,extra:{'block':1}),
      event('cache_hit',3,extra:{'block':2}),event('cache_hit',4)]);
    final s=await scan();final rows=const LineSplitter().convert(s.log).map(jsonDecode).toList();
    expect(rows.map((r)=>r['time']),[3,3,4,5]);
    expect(rows.take(2).map((r)=>r['block']),[1,2]);
  });
  test('missing segment presence does not pretend known historical deletion',()async {
    await legacy([event('player_launch',1)]);
    final s=await scan();expect(s.index['missingSegments'],[3,2,1]);
    expect(s.index['historicalRotationOrLoss'],'UNKNOWN');
    expect(s.index['exportTruncated'],false);expect(s.index['retainedRecords'],1);
  });
}
