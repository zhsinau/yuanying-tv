import 'dart:convert';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/scope_unknown_recovery.dart';
import 'package:flauncher/playback/serial_archive_attempts.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'final_resolver_test.dart' as f;
import 'archive_attempts_test.dart' as a;
import 'archive_batch_recovery_test.dart' show show;
import 'package:flauncher/playback/context_qualification.dart';

const key='serial-archive:v2:fixture:share:original';
const old='$key:attempt:old13';
const guard='serial-archive:guard:v2:fixture';
class RecoveryApi extends a.AttemptsApi {
  @override Future<String?> workspaceAccount() async=>'fixture';
}
Future<f.Memory> scene() async {
  final m=f.Memory();
  await m.write('${QuarkWorkspace.registryKey}:fixture',{'rootFid':'root','jobs':{}});
  await m.write(old,{'attemptId':'old13','attemptJournalKey':old,'account':'fixture',
    'movieKey':show.key,'shareId':'share','archiveFid':f.archive.id,'parentFid':f.archive.parentId,
    'scopeCreateIntent':true,'state':'PREPARED'});
  await m.write(key,{'schema':2,'account':'fixture','movieKey':show.key,'shareId':'share',
    'archiveFid':f.archive.id,'parentFid':f.archive.parentId,
    'attempts':[{'id':'old13','journal':old,'ownershipKey':old}]});
  await m.write(guard,{'pausedBy':key,'attemptId':'old13','state':'UNKNOWN','allowIndependent':false});
  return m;
}
class WriteFault extends f.Memory {
  String? fail;
  @override Future<void> write(String k,Map<String,dynamic> v) async {
    if(k==fail)throw StateError('disk failure');
    await super.write(k,v);
  }
}
class CreationFaultApi extends RecoveryApi {
  bool loseCreate=false, invisible=false;
  @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation t,
      {Map<String,dynamic>? body,Map<String,String> params=const {}}) async {
    final r=await super.archiveApi(path,t,body:body,params:params);
    if(path=='file' && loseCreate)throw const PlaybackFailure('TIMEOUT');
    if(path=='file/sort' && params['pdir_fid']=='root' && invisible && scopes.isNotEmpty)
      return {'data':{'list':[]}};
    return r;
  }
}
class ScopeDiskFailure extends f.Memory {
  bool fail=true;
  @override Future<void> write(String k,Map<String,dynamic> v) async {
    if(fail && k.endsWith(':receipt:scope'))throw StateError('disk');
    await super.write(k,v);
  }
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(()=>ContextQualifier.load());
  test('exact scope UNKNOWN qualifies read only',() async {
    final m=await scene(),api=RecoveryApi();final before=jsonEncode(m.data);
    await ScopeUnknownRecovery(api,m).inspect(show,f.archive);
    expect(jsonEncode(m.data),before);expect(api.calls,isEmpty);
  });
  for(final field in ['saveSubmitted','unarchiveSubmitted','saveTask','savedFid','unarchiveTask','generatedFid','saveState','unarchiveState','scopeFid']) {
    test('scope qualification excludes $field',()async {
      final m=await scene();m.data[old]![field]=field.endsWith('Submitted')?true:'evidence';
      await expectLater(ScopeUnknownRecovery(RecoveryApi(),m).inspect(show,f.archive),throwsA(isA<PlaybackFailure>()));
      expect(m.data[key]!['scopeRecovery'],null);
    });
  }
  for(final field in ['account','shareId','archiveFid','parentFid','movieKey']) {
    test('source mismatch $field stops',()async {
      final m=await scene();m.data[key]![field]='wrong';
      await expectLater(ScopeUnknownRecovery(RecoveryApi(),m).inspect(show,f.archive),throwsA(isA<PlaybackFailure>()));
    });
  }
  test('guard mismatch refuses',()async {
    final m=await scene();m.data[guard]!['attemptId']='other';
    await expectLater(ScopeUnknownRecovery(RecoveryApi(),m).inspect(show,f.archive),throwsA(isA<PlaybackFailure>()));
  });
  test('missing journal refuses',()async {
    final m=await scene();m.data.remove(old);
    await expectLater(ScopeUnknownRecovery(RecoveryApi(),m).inspect(show,f.archive),throwsA(isA<PlaybackFailure>()));
  });
  test('critical read corruption fails closed before reservation',()async {
    final m=a.FaultMemory()..failRead=true,api=RecoveryApi();
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true),throwsStateError);
    expect(api.calls,isEmpty);
  });
  test('scope recovery requires no other unquarantined running attempt',()async {
    final m=await scene();
    await m.write('prior',{'account':'fixture','attemptId':'prior','movieKey':show.key,
      'shareId':'share','archiveFid':f.archive.id,'parentFid':f.archive.parentId});
    (m.data[key]!['attempts'] as List).insert(0,{'id':'prior','journal':'prior'});
    await expectLater(ScopeUnknownRecovery(RecoveryApi(),m).inspect(show,f.archive),throwsA(isA<PlaybackFailure>()));
  });
  test('scope receipt requires exact recovery instead of replacement',()async {
    final m=await scene();await m.write('$old:receipt:scope',{'fid':'known'});
    await expectLater(ScopeUnknownRecovery(RecoveryApi(),m).inspect(show,f.archive),throwsA(isA<PlaybackFailure>()));
  });
  test('reservation preserves old evidence and retry budget across restart',()async {
    final m=await scene();m.data[key]!['retryUsed']=true;final snapshot=jsonEncode(m.data[old]);
    await ScopeUnknownRecovery(RecoveryApi(),m).prepare(show,f.archive,confirmed:true);
    final r=Map.from(m.data[key]!['scopeRecovery']);
    expect(m.data[key]!['retryUsed'],true);expect(jsonEncode(m.data[old]),snapshot);
    expect(r['oldGuard']['attemptId'],'old13');expect(m.data[guard]!['attemptId'],r['newAttemptId']);
    await ScopeUnknownRecovery(RecoveryApi(),m).prepare(show,f.archive,confirmed:true);
    expect((m.data[key]!['attempts'] as List).length,2);
    await expectLater(ScopeUnknownRecovery(RecoveryApi(),m).inspect(show,f.archive),throwsA(isA<PlaybackFailure>()));
  });
  for(final failure in ['ledger','journal','guard']) {
    test('crash $failure reservation can only resume same attempt',()async {
      final original=await scene(),m=WriteFault();m.data.addAll(original.data);
      if(failure=='ledger')m.fail=key;
      // Reserve first to discover deterministic projected identity.
      if(failure!='ledger') {
        m.fail=guard;
        await expectLater(ScopeUnknownRecovery(RecoveryApi(),m).prepare(show,f.archive,confirmed:true),throwsStateError);
        final r=m.data[key]!['scopeRecovery'];
        if(failure=='journal'){m.data.remove(r['newJournal']);m.fail=r['newJournal'];}
      }
      await expectLater(ScopeUnknownRecovery(RecoveryApi(),m).prepare(show,f.archive,confirmed:true),throwsStateError);
      expect(m.data[guard]!['attemptId'],'old13');
      final id=(m.data[key]!['scopeRecovery'] as Map?)?['newAttemptId'];m.fail=null;
      await ScopeUnknownRecovery(RecoveryApi(),m).prepare(show,f.archive,confirmed:true);
      if(id!=null)expect(m.data[key]!['scopeRecovery']['newAttemptId'],id);
      expect((m.data[key]!['attempts'] as List).length,2);
    });
  }
  test('explicit recovery runs 8190 receipt protocol and completes',()async {
    final m=await scene(),api=RecoveryApi();
    final files=await SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true);
    expect(files,isNotEmpty);expect(api.scopes.length,1);expect(api.saves,1);expect(api.extracts,1);
    final newest=(m.data[key]!['attempts'] as List).last;
    expect(m.data['${newest['journal']}:receipt:scope']!['state'],'RECEIPT_UNVERIFIED');
    expect(m.data[newest['journal']]!['scopeValidation'],'VERIFIED');
    await SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true);
    expect(api.scopes.length,1);expect(api.saves,1);
    expect(m.data[old]!['scopeFid'],null);expect(m.data[guard]!['pausedBy'],null);
  });
  test('new UNKNOWN blocks later ZIP and never gets save retry',()async {
    final m=await scene(),api=RecoveryApi()..loseResponse=true;
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true),throwsA(isA<PlaybackFailure>()));
    expect(m.data[guard]!['allowIndependent'],false);
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true),throwsA(isA<PlaybackFailure>()));
    expect(api.saves,1);expect(api.scopes.length,1);expect(m.data[key]!['retryUsed'],null);
    final other=ShareFile(share:f.share,id:'later',parentId:f.archive.parentId,name:'14.zip',size:9000000000,path:'/14.zip');
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,other,Cancellation(),recoveryOnly:false),throwsA(isA<PlaybackFailure>()));
    expect(api.scopes.length,1);
  });
  test('creation response lost remains UNKNOWN across restart, no third scope',()async {
    final m=await scene(),api=CreationFaultApi()..loseCreate=true;
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true),throwsA(isA<PlaybackFailure>()));
    api.loseCreate=false;
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true),throwsA(isA<PlaybackFailure>()));
    expect(api.scopes.length,1);expect(api.saves,0);expect(m.data[guard]!['state'],'UNKNOWN');
  });
  test('receipt persistence failure cannot recreate after restart',()async {
    final base=await scene(),m=ScopeDiskFailure(),api=RecoveryApi();m.data.addAll(base.data);
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true),throwsStateError);
    m.fail=false;
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true),throwsA(isA<PlaybackFailure>()));
    expect(api.scopes.length,1);expect(api.saves,0);
  });
  test('saved scope receipt but invisible: exact read recovery then save, no second create',()async {
    final m=await scene(),api=CreationFaultApi()..invisible=true;
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true),throwsA(isA<PlaybackFailure>()));
    expect(api.saves,0);api.invisible=false;
    expect(await SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false),isNotEmpty);
    expect(api.scopes.length,1);expect(api.saves,1);
  });
  test('simultaneous double click is blocked before second reservation',()async {
    final m=await scene(),api=RecoveryApi(),entered=Completer<void>(),resume=Completer<void>();
    final first=SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true,
      beforeNewWrite:()async{if(!entered.isCompleted)entered.complete();await resume.future;});
    await entered.future;
    await expectLater(SerialArchiveAttempts(api,m).rescue(show,f.archive,Cancellation(),recoveryOnly:false,scopeRecoveryConfirmed:true),throwsA(isA<PlaybackFailure>()));
    resume.complete();await first;
    expect((m.data[key]!['attempts'] as List).length,2);expect(api.scopes.length,1);
  });
}
