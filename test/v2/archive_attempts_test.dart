import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/serial_archive_attempts.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'final_resolver_test.dart' as f;
import 'archive_batch_recovery_test.dart' show show;
import '../support/wait.dart';

class AttemptsApi extends f.ArchiveApi {
  final scopes = <String, String>{};
  final tasks = <String, Map<String, dynamic>>{};
  final saved = <String, String>{}, generated = <String, String>{};
  int saves = 0, extracts = 0;
  bool previewFails = false;
  bool loseResponse = false, reuseFid = false, renamed = false, reject = false, badReceipt = false;
  @override Future<Map<String,dynamic>> archiveSubmission(String path,Cancellation t,Map<String,dynamic> body) =>
    reject ? Future.error(const PlaybackFailure('ARCHIVE_BUSINESS_REJECTED')) : archiveApi(path,t,body:body);
  @override Future<Map<String, dynamic>> archiveApi(String path, Cancellation t,
      {Map<String, dynamic>? body, Map<String, String> params = const {}}) async {
    t.check(); calls.add(path);
    if(path=='file/sort') {
      final parent=params['pdir_fid']!;
      final rows=await listOwned(ShareFile(share:f.share,id:parent,parentId:parent,
        name:'',size:0,path:'/',accountOwned:true),t);
      return {'data':{'list':[for(final row in rows){'fid':row.id,'pdir_fid':row.parentId,
        'dir':row.directory,'file_name':row.name}]}};
    }
    if(path == 'file') {
      if(body!['dir_path']=='/YUANYING') return {'data':{'fid':'root'}};
      final fid = reuseFid ? 'scope-old' : 'scope-${scopes.length}';
      scopes[fid] = '${body['dir_path'].toString().split('/').last}${renamed?' (1)':''}';
      return {'data':{'fid':fid}};
    }
    if(path == 'share/sharepage/save') {
      saves++; final scope=body!['to_pdir_fid'] as String, id='save-$saves';
      saved[scope]='saved-$saves';
      tasks[id]={'task_id':id,'status':2,'save_as':{'to_pdir_fid':scope,'save_as_top_fids':[saved[scope]]}};
      if(loseResponse) throw const PlaybackFailure('TIMEOUT');
      if(badReceipt) return {'data':{'task_id':null}};
      return {'data':{'task_id':id}};
    }
    if(path=='archive/unarchive') {
      extracts++; final scope=body!['to_pdir_fid'] as String,id='extract-$extracts';
      generated[scope]='generated-$extracts';
      tasks[id]={'task_id':id,'status':2,'unarchive_result':{'origin_fid':body['fid'],
        'list':[{'fid':generated[scope],'pdir_fid':scope,'dir':true,'file_name':'output'}]}};
      return {'data':{'task_id':id}};
    }
    if(path=='task') return {'data':tasks[params['task_id']]};
    if(path=='archive/preview_tree' && previewFails) throw const PlaybackFailure('NETWORK_FAILED');
    if(path=='archive/preview_tree') return {'data':{'finish':true,'total_file_count':1,
      'total_file_size':9000000000,'file_list':[{'file_name':'S01E09.mkv'}]}};
    throw StateError(path);
  }
  @override Future<List<ShareFile>> listOwned(ShareFile c,Cancellation t) async {
    t.check();
    ShareFile row(String id,String parent,String name,{bool dir=false}) => ShareFile(
      share:f.share,id:id,parentId:parent,name:name,size:dir?0:9000000000,
      directory:dir,accountOwned:true,path:'/$name',provenance:c.provenance,ancestorFids:c.ancestorFids);
    if(c.parentId=='0') return [row('root','0','YUANYING',dir:true)];
    if(c.parentId=='root') return [for(final e in scopes.entries) row(e.key,'root',e.value,dir:true)];
    if(scopes.containsKey(c.parentId)) return [
      if(saved[c.parentId]!=null) row(saved[c.parentId]!,c.parentId,'简称.zip'),
      if(generated[c.parentId]!=null) row(generated[c.parentId]!,c.parentId,'output',dir:true)];
    if(generated.containsValue(c.parentId)) return [row('video-${c.parentId}',c.parentId,'S01E09.mkv')];
    return [];
  }
}
class FaultMemory extends f.Memory {
  bool failRead=false, failJournal=false;
  @override Future<Map<String,dynamic>?> readCritical(String key) async {
    if(failRead) throw StateError('corrupt'); return super.readCritical(key);
  }
  @override Future<void> write(String key,Map<String,dynamic> value) async {
    if(failJournal && key.contains(':attempt:') && !key.contains(':receipt:') && value['saveTask']!=null) {
      failJournal=false; throw StateError('disk failure');
    }
    return super.write(key,value);
  }
}
class ReceiptTransport extends JsonTransport {
  Map<String,dynamic> response = {'status':200,'code':0,'data':{'task_id':'receipt'}};
  Object? error;
  @override Future<Map<String,dynamic>> request(Uri uri,{Map<String,dynamic>? body,
    Map<String,String> headers=const {},Cancellation? cancellation,void Function(List<String>)? cookies}) async {
    expect(uri.host,'drive-pc.quark.cn');
    if(error!=null) throw error!;
    return response;
  }
}
class CancelIntentMemory extends f.Memory {
  Cancellation? cancel;
  @override Future<void> write(String key,Map<String,dynamic> value) async {
    await super.write(key,value);
    if(value['saveState']=='SEND_INTENT') {cancel?.cancel();cancel=null;}
  }
}
String get ledgerKey => SerialArchiveAttempts.sourceKey('fixture-account',f.archive);
Future<void> legacyUnknown(AttemptsApi api,f.Memory m) async {
  api.scopes['scope-old']='job-old';
  await m.write('archive-rescue:v1:share:original',{'movieKey':show.key,'scopeFid':'scope-old','saveSubmitted':true});
  await m.write('archive-rescue:active',{'key':'archive-rescue:v1:share:original','stage':'save','taskId':null});
  await m.write('${QuarkWorkspace.registryKey}:fixture-account',{'rootFid':'root','jobs':{
    'scope-old':{'fid':'scope-old','rootFid':'root','name':'job-old','movieKey':show.key,
      'journalKey':'archive-rescue:v1:share:original','createdByLauncher':true,'state':'PENDING_SERVER_TASK'}}});
}
Future<List<ShareFile>> run(AttemptsApi a,f.Memory m,{bool readOnly=false,ShareFile? archive,Cancellation? token}) =>
  SerialArchiveAttempts(a,m).rescue(show,archive??f.archive,token??Cancellation(),recoveryOnly:readOnly);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async=>ContextQualifier.load());
  test('legacy UNKNOWN stays immutable; one isolated retry has distinct scope and persistent cap',() async {
    final a=AttemptsApi(),m=f.Memory();await legacyUnknown(a,m);
    final old=Map.of(m.data['archive-rescue:v1:share:original']!);
    expect(await run(a,m),isNotEmpty);expect(a.saves,1);
    expect(m.data['archive-rescue:v1:share:original'],old);
    expect(m.data['archive-rescue:active']!['taskId'],isNull);
    expect(m.data[ledgerKey]!['retryUsed'],true);
    expect((m.data[ledgerKey]!['attempts'] as List).length,2);
    expect(await run(a,m),isNotEmpty);expect(a.saves,1);
    expect((m.data['${QuarkWorkspace.registryKey}:fixture-account']!['jobs'] as Map)['scope-old']['state'],'QUARANTINED_UNKNOWN');
  });
  test('second UNKNOWN never creates third attempt after restart',() async {
    final a=AttemptsApi()..loseResponse=true,m=f.Memory();await legacyUnknown(a,m);
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>()));
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_RETRY_EXHAUSTED')));
    expect(a.saves,1);expect(a.extracts,0);
  });
  test('durable receipt repairs journal failure without another save',() async {
    final a=AttemptsApi(),m=FaultMemory()..failJournal=true;
    await expectLater(run(a,m),throwsA(isA<StateError>()));
    expect(a.saves,1);expect(await run(a,m),isNotEmpty);expect(a.saves,1);
  });
  test('critical read failure authorizes no cloud writes',() async {
    final a=AttemptsApi(),m=FaultMemory()..failRead=true;
    await expectLater(run(a,m),throwsA(isA<StateError>()));expect(a.calls,isEmpty);
  });
  test('new independent UNKNOWN persistently pauses later untouched ZIP',() async {
    final a=AttemptsApi()..loseResponse=true,m=f.Memory();
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>()));
    final other=ShareFile(share:f.share,id:'10',parentId:'parent',name:'10.zip',size:9000000000,path:'/测试电影/10.zip');
    await expectLater(run(a,m,archive:other),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_BATCH_PAUSED')));
    expect(a.saves,1);
  });
  test('owned historical UNKNOWN permits distinct ZIP without overwriting old evidence',() async {
    final a=AttemptsApi(),m=f.Memory();await legacyUnknown(a,m);
    final other=ShareFile(share:f.share,id:'10',parentId:'parent',name:'10.zip',size:9000000000,path:'/测试电影/10.zip');
    expect(await run(a,m,archive:other),isNotEmpty);expect(a.saves,1);
    expect(m.data[ledgerKey],isNull);expect(m.data['archive-rescue:active']!['key'],'archive-rescue:v1:share:original');
  });
  test('server existing-fid reuse is rejected, auto-renamed fresh folder accepted',() async {
    final a=AttemptsApi()..reuseFid=true,m=f.Memory();await legacyUnknown(a,m);
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>()));expect(a.saves,0);
    final b=AttemptsApi()..renamed=true,n=f.Memory();expect(await run(b,n),isNotEmpty);
    final jobs=n.data['${QuarkWorkspace.registryKey}:fixture-account']!['jobs'] as Map;
    expect(jobs.values.single['name'],endsWith('(1)'));
  });
  test('readonly migration and repeated recovery never creates jobs or tasks',() async {
    final a=AttemptsApi(),m=f.Memory();await legacyUnknown(a,m);
    for(var i=0;i<2;i++) {await expectLater(run(a,m,readOnly:true),throwsA(isA<PlaybackFailure>()));}
    expect(a.calls,isEmpty);expect((m.data[ledgerKey]!['attempts'] as List).length,1);
  });
  test('pre-cancelled operation creates neither intent nor cloud task',() async {
    final a=AttemptsApi(),m=f.Memory(),t=Cancellation()..cancel();
    await expectLater(run(a,m,token:t),throwsA(isA<PlaybackFailure>()));expect(a.saves,0);
  });
  test('an uncertain save is kept for 30 days, then goes like any other',() {
    for(final state in ['QUARANTINED_UNKNOWN','PENDING_SERVER_TASK']) {
      expect(QuarkWorkspace.collectable({'createdByLauncher':true,'state':state,'lastUsed':'2026-01-01'},DateTime(2026,1,30)),false);
      expect(QuarkWorkspace.collectable({'createdByLauncher':true,'state':state,'lastUsed':'2026-01-01'},DateTime(2026,2,1)),true);
    }
  });
  test('retry UNKNOWN allows another isolated ZIP but a new UNKNOWN stops later jobs',() async {
    final a=AttemptsApi()..loseResponse=true,m=f.Memory();await legacyUnknown(a,m);
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>()));
    ShareFile zip(String id)=>ShareFile(share:f.share,id:id,parentId:'parent',name:'$id.zip',size:9000000000,path:'/测试电影/$id.zip');
    await expectLater(run(a,m,archive:zip('10')),throwsA(isA<PlaybackFailure>()));
    await expectLater(run(a,m,archive:zip('11')),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_BATCH_PAUSED')));
    expect(a.saves,2);
  });
  test('account reservation survives crash before UNKNOWN error handler',() async {
    final a=AttemptsApi(),m=f.Memory();await legacyUnknown(a,m);
    await m.write('serial-archive:guard:v2:fixture-account',{'pausedBy':'other-source','state':'IN_FLIGHT'});
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_BATCH_PAUSED')));
    expect(a.saves,0);
  });
  test('late old success and new success remain in separate scopes without overwriting old record',() async {
    final a=AttemptsApi(),m=f.Memory();await legacyUnknown(a,m);
    expect(await run(a,m),isNotEmpty);
    a.saved['scope-old']='late-old-zip';a.generated['scope-old']='late-old-video';
    final rows=await run(a,m,readOnly:true);
    expect(rows.every((r)=>r.parentId!='late-old-video'),true);expect(a.saves,1);
    expect(m.data['archive-rescue:v1:share:original']!['savedFid'],isNull);
  });
  test('receipt belonging to a different attempt cannot repair or trigger writes',() async {
    final a=AttemptsApi(),m=FaultMemory()..failJournal=true;
    await expectLater(run(a,m),throwsA(isA<StateError>()));
    final attempt=(m.data[ledgerKey]!['attempts'] as List).last as Map;
    final key='${attempt['journal']}:receipt:save';
    m.data[key]!['attemptId']='wrong';
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_RECEIPT_CONFLICT')));
    expect(a.saves,1);
  });
  test('missing or malformed attempt ledger fails closed, not treated as a fresh ZIP',() async {
    final a=AttemptsApi(),m=f.Memory();await m.write(ledgerKey,{});
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>()));expect(a.calls,isEmpty);
  });
  test('actual corrupted storage is an error for critical reads, not a missing record',() async {
    final dir=await Directory.systemTemp.createTemp('ltv-critical-');
    try {
      final store=ResourceDiscoveryStorage(directory:()async=>dir);
      await store.write('task',{'submitted':true});
      final file=await dir.list(recursive:true).where((f)=>f is File).cast<File>().first;
      await file.writeAsString('{broken');
      expect(await store.read('task'),isNull);
      await expectLater(store.readCritical('task'),throwsA(isA<FormatException>()));
      expect(await store.readCritical('missing'),isNull);
    } finally {await deleteWhenReleased(dir);}
  });
  test('parsed explicit rejection stays distinct from uncertain submission',() async {
    final a=AttemptsApi()..reject=true,m=f.Memory();
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_BUSINESS_REJECTED')));
    final pointer=(m.data[ledgerKey]!['attempts'] as List).single as Map;
    final j=m.data[pointer['journal']]!;
    expect(j['saveState'],'REJECTED');expect(j['saveSubmitted'],false);
    expect(m.data['serial-archive:guard:v2:fixture-account']?['pausedBy'],isNull);
  });
  test('malformed receipt is UNKNOWN rather than rejection or success',() async {
    final a=AttemptsApi()..badReceipt=true,m=f.Memory();
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>()));
    final pointer=(m.data[ledgerKey]!['attempts'] as List).single as Map;
    final j=m.data[pointer['journal']]!;
    expect(j['saveState'],'UNKNOWN');expect(j['saveError'],'RECEIPT_PARSE');expect(a.extracts,0);
  });
  test('production receipt endpoint preserves success, explicit rejection, network and parse distinction',() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      QuarkShareResolver.platform,(call)async=>call.method=='readQuarkCookies'?['__pus=fixture']:null);
    try {
      final transport=ReceiptTransport(),q=QuarkShareResolver(transport:ReceiptTransport());
      expect((await q.archiveSubmission('share/sharepage/save',Cancellation(),{}))['data']['task_id'],'receipt');
      final api=QuarkShareResolver(transport:transport);
      transport.response={'status':400,'code':50000};
      await expectLater(api.archiveSubmission('archive/unarchive',Cancellation(),{}),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_BUSINESS_REJECTED')));
      transport.response={'status':400,'code':50000,'data':{'task_id':'contradictory'}};
      await expectLater(api.archiveSubmission('archive/unarchive',Cancellation(),{}),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_RESPONSE_CONFLICT')));
      transport.error=const PlaybackFailure('NETWORK_FAILED');
      await expectLater(api.archiveSubmission('archive/unarchive',Cancellation(),{}),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','NETWORK_FAILED')));
      transport.error=const FormatException('parse');
      await expectLater(api.archiveSubmission('archive/unarchive',Cancellation(),{}),throwsA(isA<FormatException>()));
    } finally {TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(QuarkShareResolver.platform,null);}
  });
  test('cancel after durable intent but before HTTP records not-sent and resumes same attempt',() async {
    final a=AttemptsApi(),t=Cancellation(),m=CancelIntentMemory()..cancel=t;
    await expectLater(run(a,m,token:t),throwsA(isA<PlaybackFailure>()));expect(a.saves,0);
    final pointer=(m.data[ledgerKey]!['attempts'] as List).single as Map;
    expect(m.data[pointer['journal']]!['saveState'],'CANCELLED_BEFORE_SEND');
    expect(await run(a,m),isNotEmpty);expect(a.saves,1);
    expect((m.data[ledgerKey]!['attempts'] as List).length,1);
  });
  test('an archive saved in a run that was cut short and deleted since is saved again',() async {
    final a=AttemptsApi()..previewFails=true,m=f.Memory();
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>()));
    expect(a.saves,1);expect(a.extracts,0);
    a.previewFails=false;
    // Still there: the run goes on with the archive it saved.
    final kept=AttemptsApi()..previewFails=true,k=f.Memory();
    await expectLater(run(kept,k),throwsA(isA<PlaybackFailure>()));
    kept.previewFails=false;
    expect(await run(kept,k),isNotEmpty);expect(kept.saves,1);
    // Deleted on the website: its record is given up, then it is saved afresh.
    a.saved.clear();
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_SAVED_GONE')));
    expect(a.saves,1);
    // Attempts are numbered by the clock, which may not have moved on yet here.
    await Future<void>.delayed(const Duration(milliseconds:50));
    expect(await run(a,m),isNotEmpty);expect(a.saves,2);expect(a.extracts,1);
  });
  test('concurrent repeated click cannot submit duplicate tasks',() async {
    final a=AttemptsApi(),m=f.Memory();
    final first=run(a,m);
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_BUSY')));
    expect(await first,isNotEmpty);expect(a.saves,1);expect(a.extracts,1);
  });
  test('missing ledger with an existing registered scope cannot authorize a new attempt',() async {
    final a=AttemptsApi(),m=f.Memory();expect(await run(a,m),isNotEmpty);
    m.data.remove(ledgerKey);
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_ATTEMPT_RECORD_MISSING')));
    expect(a.saves,1);
  });
  test('journal copied from another source cannot be rebound by a valid ledger pointer',() async {
    final a=AttemptsApi(),m=f.Memory();expect(await run(a,m),isNotEmpty);
    final pointer=(m.data[ledgerKey]!['attempts'] as List).single as Map;
    m.data[pointer['journal']]!['archiveFid']='another-zip';
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_RECEIPT_CONFLICT')));
    expect(a.saves,1);
  });
  test('lost ledger cannot reset a consumed legacy UNKNOWN retry allowance',() async {
    final a=AttemptsApi()..loseResponse=true,m=f.Memory();await legacyUnknown(a,m);
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>()));m.data.remove(ledgerKey);
    await expectLater(run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_ATTEMPT_RECORD_MISSING')));
    expect(a.saves,1);
  });
}
