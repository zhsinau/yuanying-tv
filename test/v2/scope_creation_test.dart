import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/scope_creation.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/archive_attempt_diagnostics.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'final_resolver_test.dart' as f;
import 'archive_batch_recovery_test.dart' show show;
import 'archive_attempts_test.dart' as attempts;

class ScopeApi extends QuarkShareResolver {
  String mode='normal';
  int creates=0,afterReads=0;
  bool created=false,readFail=false;
  final calls=<String>[];
  String? name;
  @override Future<String?> workspaceAccount() async=>'fixture';
  Map<String,dynamic> row(String id,{String? parent='root',String? label})=>{
    'fid':id,'dir':true,'file_name':label??id,if(parent!=null)'pdir_fid':parent};
  @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation t,
      {Map<String,dynamic>? body,Map<String,String> params=const {}}) async {
    t.check();calls.add(path);
    if(path=='file') {
      creates++;created=true;name='${body!['dir_path']}'.split('/').last;
      if(mode=='cancel_after_response')t.cancel();
      return {'data':{if(mode!='missing_fid')'fid':mode=='old'?'old':'fresh',
        if(mode=='response_parent_conflict')'pdir_fid':'wrong'}};
    }
    if(path!='file/sort')throw StateError('WRITE_NOT_ALLOWED:$path');
    if(readFail && created)throw StateError('network');
    if(params['pdir_fid']=='0')return {'data':{'list':[row('root',parent:'0',label:'YUANYING')]}};
    final page=int.parse(params['_page']!);
    if(created && page==1)afterReads++;
    if(mode=='missing_list')return {'data':{}};
    if(mode=='short_total')return {'data':{'list':[row('old')]},'metadata':{'_total':51}};
    if(mode=='wrong_page')return {'data':{'list':[]},'metadata':{'_page':99}};
    if(mode=='max_pages')return {'data':{'list':[for(var i=0;i<50;i++)row('old$page-$i')]}};
    if(mode=='page2')return {'data':{'list':page==1?
      [for(var i=0;i<50;i++)row('old$i')]:created?[row('fresh',label:name)]:[]},'metadata':{'_page':page,'_size':50}};
    var rows=<Map<String,dynamic>>[if(mode=='old')row('old')];
    if(created && mode!='invisible' && !(mode=='later_visible' && afterReads==1)) {
      rows.add(row(mode=='old'?'old':'fresh',parent:mode=='missing_parent'?null:mode=='wrong_parent'?'wrong':'root',
        label:mode=='renamed'?'$name (1)':name));
      if(mode=='duplicate')rows.add(Map.from(rows.last));
    }
    return {'data':{'list':rows},if(mode=='observed_zero_total')'metadata':
      {'_page':page,'_size':50,'_count':rows.length,'_total':0}};
  }
}
class SilentReads extends ScopeApi {
  SilentReads(this.silent);
  int silent;
  @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation t,
      {Map<String,dynamic>? body,Map<String,String> params=const {}}) async {
    if(path=='file/sort' && created && silent-->0)throw const PlaybackFailure('TIMEOUT');
    return super.archiveApi(path,t,body:body,params:params);
  }
}
class ReceiptFail extends f.Memory {
  bool failReceipt=true,failRead=false;
  @override Future<Map<String,dynamic>?> readCritical(String key) async {
    if(failRead)throw StateError('read corrupt');return super.readCritical(key);
  }
  @override Future<void> write(String key,Map<String,dynamic> value) async {
    if(failReceipt && key.endsWith(':receipt:scope'))throw StateError('receipt disk failure');
    return super.write(key,value);
  }
}
class ScopeReceiptFail extends f.Memory {
  @override Future<void> write(String key,Map<String,dynamic> value) async {
    if(key.endsWith(':receipt:scope'))throw StateError('scope receipt disk failure');
    return super.write(key,value);
  }
}
class UnstableApi extends ScopeApi {
  int beforeReads=0;
  @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation t,
      {Map<String,dynamic>? body,Map<String,String> params=const {}}) async {
    if(path=='file/sort' && params['pdir_fid']=='root' && !created) {
      beforeReads++;return {'data':{'list':beforeReads==1?[]:[row('old')]}};
    }
    return super.archiveApi(path,t,body:body,params:params);
  }
}
Map<String,dynamic> journal()=>{'attemptId':'attempt13','account':'fixture','shareId':'share',
 'archiveFid':'archive13','parentFid':'sourceParent','movieKey':'tv:13','attemptJournalKey':'attempt13'};
Future<void> setup(f.Memory m) async {await m.write('${QuarkWorkspace.registryKey}:fixture',{'rootFid':'root','jobs':{}});}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for(final mode in ['normal','later_visible','page2','missing_parent','renamed','observed_zero_total']) {
    test('scope receipt + verified registration $mode',() async {
      final a=ScopeApi()..mode=mode,m=f.Memory();await setup(m);final j=journal();
      expect(await ScopeCreation(a,m).create('attempt13',j,Cancellation()),'fresh');
      expect(a.creates,1);
      final receipt=m.data[ScopeCreation.receiptKey('attempt13')]!;
      expect(receipt['state'],'RECEIPT_UNVERIFIED');expect(receipt['fid'],'fresh');
      expect(j['scopeValidation'],'VERIFIED');
      final proof=m.data[ScopeCreation.verificationKey('attempt13')]!;
      expect(proof['parentEvidence'],mode=='missing_parent'?'QUERY_MEMBERSHIP_ONLY':'SERVER_EXPLICIT');
      expect(await ScopeCreation(a,m).create('attempt13',j,Cancellation()),'fresh');expect(a.creates,1);
    });
  }
  test('one unanswered folder read is asked again, two give up',() async {
    var a=SilentReads(1),m=f.Memory();await setup(m);
    expect(await ScopeCreation(a,m).create('attempt13',journal(),Cancellation()),'fresh');
    expect(a.creates,1);
    a=SilentReads(2);m=f.Memory();await setup(m);
    await expectLater(ScopeCreation(a,m).create('attempt13',journal(),Cancellation()),throwsA(isA<PlaybackFailure>()));
    expect(a.creates,1);
  });
  for(final entry in {
    'invisible':'ARCHIVE_SCOPE_UNCERTAIN','duplicate':'ARCHIVE_SCOPE_DUPLICATE_FID',
    'wrong_parent':'ARCHIVE_SCOPE_PARENT_CONFLICT','response_parent_conflict':'ARCHIVE_SCOPE_PARENT_CONFLICT',
    'missing_fid':'ARCHIVE_SCOPE_CONFLICT','old':'ARCHIVE_SCOPE_CONFLICT',
    'missing_list':'ARCHIVE_SCOPE_LIST_INVALID','short_total':'ARCHIVE_SCOPE_LIST_INCOMPLETE',
    'wrong_page':'ARCHIVE_SCOPE_LIST_INCOMPLETE','max_pages':'ARCHIVE_SCOPE_LIST_INCOMPLETE'}.entries) {
    test('scope fails closed ${entry.key}',() async {
      final a=ScopeApi()..mode=entry.key,m=f.Memory();await setup(m);final j=journal();
      await expectLater(ScopeCreation(a,m).create('attempt13',j,Cancellation()),throwsA(
        isA<PlaybackFailure>().having((e)=>e.kind,'kind',entry.value)));
      expect((m.data['${QuarkWorkspace.registryKey}:fixture']!['jobs'] as Map),isEmpty);
      expect(j['scopeFid'],isNull);
      if(a.creates>0)expect(m.data[ScopeCreation.receiptKey('attempt13')]!['state'],'RECEIPT_UNVERIFIED');
      for(final r in (m.data['${QuarkWorkspace.registryKey}:fixture']!['jobs'] as Map).values)
        expect(QuarkWorkspace.collectable(Map.from(r),DateTime.now().add(const Duration(days:99))),false);
    });
  }
  test('API accepted but receipt persistence failed never implies absent directory',() async {
    final a=ScopeApi(),m=ReceiptFail();await setup(m);final j=journal();
    await expectLater(ScopeCreation(a,m).create('attempt13',j,Cancellation()),throwsStateError);
    expect(a.creates,1);expect(j['scopeCreateIntent'],true);expect(j['scopeFid'],isNull);
    m.failReceipt=false;
    final restarted=Map<String,dynamic>.from(m.data['attempt13']!);
    await expectLater(ScopeCreation(a,m).create('attempt13',restarted,Cancellation()),throwsA(
      isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_SCOPE_EVIDENCE_MISSING')));
    expect(a.creates,1);
  });
  test('receipt preserved through network error; restarted exact read recovers no create',() async {
    final a=ScopeApi()..readFail=true,m=f.Memory();await setup(m);final j=journal();
    await expectLater(ScopeCreation(a,m).create('attempt13',j,Cancellation()),throwsStateError);
    expect(m.data[ScopeCreation.receiptKey('attempt13')]!['fid'],'fresh');
    a.readFail=false;
    expect(await ScopeCreation(a,m).recover('attempt13',Map.from(m.data['attempt13']!),Cancellation()),'fresh');
    expect(a.creates,1);
  });
  test('response then cancellation preserves receipt before cancellation check',() async {
    final a=ScopeApi()..mode='cancel_after_response',m=f.Memory();await setup(m);
    await expectLater(ScopeCreation(a,m).create('attempt13',journal(),Cancellation()),throwsA(isA<PlaybackFailure>()));
    expect(m.data[ScopeCreation.receiptKey('attempt13')]!['fid'],'fresh');
    a.mode='normal';
    expect(await ScopeCreation(a,m).recover('attempt13',Map.from(m.data['attempt13']!),Cancellation()),'fresh');
    expect(a.creates,1);
  });
  test('critical storage failure cannot create',() async {
    final a=ScopeApi(),m=ReceiptFail()..failRead=true;
    await expectLater(ScopeCreation(a,m).create('attempt13',journal(),Cancellation()),throwsStateError);expect(a.creates,0);
  });
  test('verify is read only and no timestamps/jobs change',() async {
    final a=ScopeApi()..mode='invisible',m=f.Memory();await setup(m);final j=journal();
    await expectLater(ScopeCreation(a,m).create('attempt13',j,Cancellation()),throwsA(isA<PlaybackFailure>()));
    a.mode='normal';final snapshot=jsonEncode(m.data), n=a.creates;
    expect((await ScopeCreation(a,m).verify(j,m.data[ScopeCreation.receiptKey('attempt13')]!,Cancellation()))['state'],'VERIFIED');
    expect(jsonEncode(m.data),snapshot);expect(a.creates,n);
  });
  test('wrong attempt receipt cannot register',() async {
    final a=ScopeApi(),m=f.Memory();await setup(m);final j=journal();
    expect(await ScopeCreation(a,m).create('attempt13',j,Cancellation()),'fresh');
    final receipt=Map.from(m.data[ScopeCreation.receiptKey('attempt13')]!)..['attemptId']='another';
    await expectLater(ScopeCreation(a,m).verify(j,receipt,Cancellation()),throwsA(isA<PlaybackFailure>()));
  });
  test('historical lost-scope preserves ledger/guard and does not consume save retry',() async {
    final a=attempts.AttemptsApi(),m=f.Memory();
    final key=attempts.ledgerKey, physical='$key:attempt:old';
    await m.write(key,{'schema':2,'account':'fixture-account','shareId':'share','archiveFid':'original',
      'parentFid':f.archive.parentId,'movieKey':show.key,'attempts':[{'id':'old','journal':physical,'ownershipKey':physical}]});
    await m.write(physical,{'account':'fixture-account','attemptId':'old','shareId':'share','archiveFid':'original',
      'parentFid':f.archive.parentId,'movieKey':show.key,'attemptJournalKey':physical,'scopeCreateIntent':true});
    await m.write('serial-archive:guard:v2:fixture-account',{'pausedBy':key,'attemptId':'old','state':'UNKNOWN','allowIndependent':false});
    final snapshot=jsonEncode(m.data);
    await expectLater(attempts.run(a,m),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_SCOPE_EVIDENCE_MISSING')));
    expect(jsonEncode(m.data),snapshot);expect(a.saves,0);expect(a.scopes,isEmpty);
    expect(m.data[key]!['retryUsed'],isNull);
  });
  test('new attempt diagnostics never migrate/write/touch/clear guard',() async {
    final a=attempts.AttemptsApi(),m=f.Memory();await attempts.legacyUnknown(a,m);
    expect(await attempts.run(a,m),isNotEmpty);
    final snapshot=jsonEncode(m.data), saves=a.saves,extracts=a.extracts;
    await ArchiveAttemptDiagnostics(a,m).audit(show,[f.archive],Cancellation());
    expect(jsonEncode(m.data),snapshot);expect(a.saves,saves);expect(a.extracts,extracts);
  });
  test('scope receipt loss on an isolated retry stops independent ZIPs',() async {
    final a=attempts.AttemptsApi(),m=ScopeReceiptFail();await attempts.legacyUnknown(a,m);
    await expectLater(attempts.run(a,m),throwsStateError);
    final guard=m.data['serial-archive:guard:v2:fixture-account']!;
    expect(guard['state'],'UNKNOWN');expect(guard['allowIndependent'],false);
    final count=a.scopes.length;
    final next=ShareFile(share:f.archive.share,id:'other',parentId:f.archive.parentId,
      name:'next.zip',size:f.archive.size,path:f.archive.path);
    await expectLater(attempts.run(a,m,archive:next),throwsA(isA<PlaybackFailure>()
      .having((e)=>e.kind,'kind','ARCHIVE_BATCH_PAUSED')));
    expect(a.scopes.length,count);expect(a.saves,0);expect(a.extracts,0);
  });
  test('unstable before cannot prove freshness or submit creation',() async {
    final a=UnstableApi(),m=f.Memory();await setup(m);
    await expectLater(ScopeCreation(a,m).create('attempt13',journal(),Cancellation()),throwsA(
      isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_SCOPE_LIST_UNSTABLE')));
    expect(a.creates,0);
  });
  test('registry says existing unrelated fid even if before omits it: conflict',() async {
    final a=ScopeApi(),m=f.Memory();await setup(m);
    (m.data['${QuarkWorkspace.registryKey}:fixture']!['jobs'] as Map)['fresh']={
      'fid':'fresh','rootFid':'root','journalKey':'another','movieKey':'other','createdByLauncher':true};
    await expectLater(ScopeCreation(a,m).create('attempt13',journal(),Cancellation()),throwsA(
      isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_SCOPE_CONFLICT')));
    expect(a.creates,1);expect(m.data['attempt13']!['scopeFid'],isNull);
  });
}
