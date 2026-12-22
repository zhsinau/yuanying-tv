import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'package:flauncher/widgets/archive_task_report_dialog.dart';
import 'package:flauncher/playback/archive_task_snapshot.dart';
import 'archive_batch_recovery_test.dart' as batch;
import 'archive_task_snapshot_8221_test.dart' as diag;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/archive_manual_unblock.dart';
import 'package:flauncher/playback/archive_rescue.dart';
import 'package:flauncher/playback/serial_archive_attempts.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'final_resolver_test.dart' as f;
const current='archive-rescue:v1:new-share:new-file',old='archive-rescue:v1:old-share:old-file';
final owner=List.filled(64,'a').join();
String get registry=>'quark-workspace:v243:$owner';
class Scene {
 final Directory root=Directory.systemTemp.createTempSync('ltv-local-unblock-');
 bool eligible=true;
 String? accountId=owner;
 Scene(){put(ArchiveManualUnblock.activeKey,{'key':old,'stage':'save','taskId':null});put(old,{'movieKey':'old-work','scopeFid':'scope','saveSubmitted':true});put(registry,{'rootFid':'root','jobs':{'scope':{'fid':'scope','rootFid':'root','movieKey':'old-work','journalKey':old,'createdByLauncher':true,'state':'PENDING_SERVER_TASK'}}});}
 File file(String key)=>File('${root.path}/resource-discovery-v2/${sha256.convert(utf8.encode(key))}.json');
 void put(String key,Map data){final f=file(key);f.parent.createSync(recursive:true);f.writeAsStringSync(jsonEncode(data));}
 Map<String,dynamic> read(String key)=>jsonDecode(file(key).readAsStringSync());
 Map<String,String> hashes()=>{for(final f in Directory('${root.path}/resource-discovery-v2').listSync().whereType<File>())f.path:sha256.convert(f.readAsBytesSync()).toString()};
 ArchiveManualUnblock helper({Future<void> Function(String)? hook})=>ArchiveManualUnblock(directory:()async=>root,account:()async=>accountId,eligible:()=>eligible,checkpoint:hook);
}
class SlowApi extends f.ArchiveApi {
 final entered=Completer<void>(),reply=Completer<void>();
 @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation token,{Map<String,dynamic>? body,Map<String,String> params=const {}})async{
  if(path=='share/sharepage/save'){entered.complete();await reply.future;return {'data':{'task_id':'late-task'}};}
  if(path=='task')throw const PlaybackFailure('TIMEOUT');
  return super.archiveApi(path,token,body:body,params:params);
 }
}
class SlowAccount extends f.ArchiveApi {
 final entered=Completer<void>(),resume=Completer<void>();
 @override Future<String?> workspaceAccount()async {if(!entered.isCompleted)entered.complete();await resume.future;return 'fixture-account';}
}
class SlowStore extends f.Memory {
 final entered=Completer<void>(),resume=Completer<void>();
 @override Future<void> write(String key,Map<String,dynamic> value)async {
  if(key==ArchiveManualUnblock.activeKey && !entered.isCompleted){entered.complete();await resume.future;}
  await super.write(key,value);
 }
}
class EmptySources extends FrozenMovieSources {
 @override Future<List<ShareCandidate>> search(MovieSourceSpec spec,ContentItem movie,Cancellation token,String owner)async=>[];
}
class RealSessionService extends PlaybackController {
 final memory=f.Memory();final api=f.ArchiveApi();
 RealSessionService(SharedPreferences p):super(p,MovieWatchStateStore(p),movieSources:EmptySources());
 @override f.Memory get discoveryStorage=>memory;
 @override f.ArchiveApi get quark=>api;
}
void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 setUp((){SharedPreferences.setMockInitialValues({});});
 test('release changes only active; backup has exact source bytes and hashes, no cloud capability',()async{
  final s=Scene(),h=s.helper(),before=s.hashes(),p=await h.preview(current);
  expect(s.hashes(),before);expect(await h.release(p),contains('未提交新任务'));
  expect(s.read(ArchiveManualUnblock.activeKey),isEmpty);
  final after=s.hashes();for(final e in before.entries.where((e)=>!e.key.endsWith('${sha256.convert(utf8.encode(ArchiveManualUnblock.activeKey))}.json')))expect(after[e.key],e.value);
  final backup=jsonDecode(Directory('${s.root.path}/archive-manual-unblock-backups-v1').listSync().whereType<File>().single.readAsStringSync());
  for(final value in (backup['sources'] as Map).values){final bytes=base64Decode(value['base64']);expect(sha256.convert(bytes).toString(),value['sha256']);}
  expect((backup['sources'] as Map).length,3);
 });
 test('unarchive unknown and empty string receipt release; empty map compatible with legacy predicates',()async{
  final s=Scene();s.put(ArchiveManualUnblock.activeKey,{'key':old,'stage':'unarchive','taskId':''});s.put(old,{'scopeFid':'scope','movieKey':'old-work','saveTask':'completed-save','unarchiveSubmitted':true});
  final h=s.helper();await h.release(await h.preview(current));expect(s.read(ArchiveManualUnblock.activeKey)['key'],isNull);
 });
 test('missing, corrupt, credentials, invalid identity, account and ownership refuse without changing sources',()async{
  for(final mode in ['missing','corrupt','secret','owner','root','submitted','receipt','activeReceipt','same','account','movie','deleted','attempt']){
   final s=Scene();var key=current;
   if(mode=='missing')s.file(old).deleteSync();
   if(mode=='corrupt')s.file(old).writeAsStringSync('{');
   if(mode=='secret')s.put(old,{...s.read(old),'token':'PRIVATE'});
   if(mode=='owner'){final r=s.read(registry);r['jobs']['scope']['createdByLauncher']=false;s.put(registry,r);}
   if(mode=='root'){final r=s.read(registry);r['rootFid']='scope';s.put(registry,r);}
   if(mode=='submitted')s.put(old,{...s.read(old),'saveSubmitted':false});
   if(mode=='receipt')s.put(old,{...s.read(old),'saveTask':'real-id'});
   if(mode=='activeReceipt')s.put(ArchiveManualUnblock.activeKey,{...s.read(ArchiveManualUnblock.activeKey),'taskId':'real-id'});
   if(mode=='same')key=old;
   if(mode=='account')s.accountId=null;
   if(mode=='movie')s.eligible=false;
   if(mode=='deleted'){final r=s.read(registry);r['jobs']['scope']['deleteTaskId']='id';s.put(registry,r);}
   if(mode=='attempt')s.put(old,{...s.read(old),'attemptId':'attempt'});
   final before=s.hashes();await expectLater(s.helper().preview(key),throwsA(anything),reason:mode);expect(s.hashes(),before);
  }
 });
 test('changed records, account and MovieSession after confirmation refuse',()async{
  for(final mode in ['journal','active','registry','account','movie']){
   final s=Scene(),h=s.helper(),p=await h.preview(current);
   if(mode=='account')s.accountId=List.filled(64,'b').join();
   else if(mode=='movie')s.eligible=false;
   else {final key=mode=='journal'?old:mode=='active'?ArchiveManualUnblock.activeKey:registry;s.put(key,{...s.read(key),'changed':true});}
   final before=s.hashes();await expectLater(h.release(p),throwsA(anything));expect(s.hashes(),before);
  }
 });
 test('backup failure and changes immediately before release never clear active',()async{
  for(final stage in ['beforeBackup','beforeRelease','writeActive']){
   final s=Scene();final h=s.helper(hook:(phase)async{if(phase==stage)throw const FileSystemException('PRIVATE');});
   final p=await h.preview(current),before=s.hashes();await expectLater(h.release(p),throwsA(anything));expect(s.hashes(),before);
  }
  final s=Scene();final h=s.helper(hook:(phase)async{if(phase=='beforeRelease')s.put(old,{...s.read(old),'newReceipt':true});});
  await expectLater(h.release(await h.preview(current)),throwsA(isA<ArchiveUnblockFailure>()));expect(s.read(ArchiveManualUnblock.activeKey)['key'],old);
 });
 test('postwrite uncertainty does not claim success or roll back; engine and serial locks released',()async{
  final s=Scene(),h=s.helper(hook:(phase)async{if(phase=='afterRelease')throw StateError('readback failure');});
  await expectLater(h.release(await h.preview(current)),throwsA(anything));expect(s.read(ArchiveManualUnblock.activeKey),isEmpty);
  await SerialArchiveAttempts.withLocalMaintenance(()async{});
 });
 test('manual preparation and batch gaps/onOutcome block maintenance and release correctly',()async{
  final s=Scene();expect(ArchiveRescue.beginManualPreparation(),isTrue);
  try{await expectLater(s.helper().preview(current),throwsA(isA<PlaybackFailure>()));}finally{ArchiveRescue.endManualPreparation();}
  SerialArchiveAttempts.beginBatch();
  try{await Future<void>.delayed(Duration.zero);await expectLater(s.helper().preview(current),throwsA(isA<PlaybackFailure>()));}finally{SerialArchiveAttempts.endBatch();}
  await s.helper().preview(current);
 });
 test('mutual exclusion rejects both new operation registrations, double entry; errors release both locks',()async{
  final entered=Completer<void>(),done=Completer<void>();
  final busy=SerialArchiveAttempts.withLocalMaintenance(()async{entered.complete();await done.future;});await entered.future;
  expect(ArchiveRescue.beginManualPreparation(),isFalse);
  expect(()=>SerialArchiveAttempts.beginBatch(),throwsA(isA<PlaybackFailure>()));
  await expectLater(Scene().helper().preview(current),throwsA(isA<PlaybackFailure>()));done.complete();await busy;
  await expectLater(SerialArchiveAttempts.withLocalMaintenance(()async{throw StateError('test');}),throwsStateError);
  await Scene().helper().preview(current);
 });
 test('real rescue holds execution lock through delayed cloud receipt and pending journal writes',()async{
  await ContextQualifier.load();final api=SlowApi(),store=f.Memory(),s=Scene();
  final run=ArchiveRescue(api,store).rescue(f.movie,f.archive,Cancellation());
  final check=expectLater(run,throwsA(isA<PlaybackFailure>()));await api.entered.future;
  await expectLater(s.helper().preview(current),throwsA(isA<PlaybackFailure>()));
  api.reply.complete();await check;
  expect(store.data[ArchiveManualUnblock.activeKey]?['taskId'],'late-task');
  await s.helper().preview(current);
 });
 test('actual two-item batch blocks maintenance in onOutcome and before second item',()async{
  await ContextQualifier.load();final api=f.ArchiveApi(),memory=f.Memory();await batch.run(api,memory);
  final service=batch.BatchService(await SharedPreferences.getInstance(),api,memory),scene=Scene();var calls=0;
  try {
   final rows=await extractSerialArchives(service,batch.show,[f.archive,f.archive],Cancellation(),recoveryOnly:true,onOutcome:(_)async{
    calls++;await expectLater(scene.helper().preview(current),throwsA(isA<PlaybackFailure>()));await Future<void>.delayed(Duration.zero);
   });
   expect(rows.length,2);expect(calls,2);await scene.helper().preview(current);
  } finally {service.dispose();}
 });
 testWidgets('user confirmation cancel, repeat events and explicit release do not submit tasks',(t)async{
  final scene=Scene(),before=scene.hashes();
  await t.pumpWidget(MaterialApp(home:ArchiveTaskReportDialog(reader:ArchiveTaskSnapshot(()async=>scene.root),requestedKey:current,requestedWork:'new-work',unblock:scene.helper())));
  await diag.drainIO(t);await t.tap(find.text('人工解除异常阻塞'));await diag.drainIO(t);
  expect(find.text('确认承担风险并解除'),findsOneWidget);
  await t.tap(find.text('取消'));await t.pumpAndSettle();expect(scene.hashes(),before);
  await t.tap(find.text('人工解除异常阻塞'));await diag.drainIO(t);
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.sendKeyRepeatEvent(LogicalKeyboardKey.enter);await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  // Autofocus is cancel: holding the opening press must not approve release.
  expect(scene.hashes(),before);
  if(find.text('确认承担风险并解除').evaluate().isEmpty){await t.tap(find.text('人工解除异常阻塞'));await diag.drainIO(t);}
  await t.tap(find.text('确认承担风险并解除'));await diag.drainIO(t);
  for(var i=0;i<6 && find.textContaining('正在核对本地恢复').evaluate().isNotEmpty;i++){await diag.drainIO(t);}
  expect(scene.read(ArchiveManualUnblock.activeKey),isEmpty,reason:t.widgetList<Text>(find.byType(Text)).map((w)=>w.data).join('|'));expect(find.textContaining('本地阻塞已解除'),findsOneWidget);
  await t.sendKeyEvent(LogicalKeyboardKey.escape);await t.pumpWidget(const SizedBox());
 });

 test('serial prepare lock covers account await before inner engine starts',()async{
  final api=SlowAccount(),s=Scene();
  final run=SerialArchiveAttempts(api,f.Memory()).rescue(batch.show,f.archive,Cancellation(),recoveryOnly:true);
  final end=expectLater(run,throwsA(anything));await api.entered.future;
  await expectLater(s.helper().preview(current),throwsA(isA<PlaybackFailure>()));
  api.resume.complete();await end;await s.helper().preview(current);
 });
 test('pending active write remains inside engine execution lock',()async{
  await ContextQualifier.load();final api=SlowApi(),store=SlowStore(),s=Scene();
  final run=ArchiveRescue(api,store).rescue(f.movie,f.archive,Cancellation());final end=expectLater(run,throwsA(anything));
  await store.entered.future;await expectLater(s.helper().preview(current),throwsA(isA<PlaybackFailure>()));
  store.resume.complete();await api.entered.future;api.reply.complete();await end;await s.helper().preview(current);
 });

 test('real controller MovieSession precondition blocks restore until session leaves',()async{
  final service=RealSessionService(await SharedPreferences.getInstance()),scene=Scene();
  final h=ArchiveManualUnblock(directory:()async=>scene.root,account:()async=>owner,eligible:()=>service.canManuallyUnblockArchive);
  expect(service.canManuallyUnblockArchive,isTrue);
  final session=service.openMovie(f.movie);
  expect(service.canManuallyUnblockArchive,isFalse);
  await expectLater(h.preview(current),throwsA(isA<ArchiveUnblockFailure>().having((e)=>e.code,'code','MOVIE_SESSION_PRESENT')));
  service.leaveMovie(session);expect(service.canManuallyUnblockArchive,isTrue);await h.preview(current);service.dispose();
 });
 test('backup readback corruption and actual active temp-write failure retain old active',()async{
  final s=Scene();final h=s.helper(hook:(phase)async{if(phase=='backupWritten'){Directory('${s.root.path}/archive-manual-unblock-backups-v1').listSync().whereType<File>().single.writeAsStringSync('broken');}});
  await expectLater(h.release(await h.preview(current)),throwsA(isA<ArchiveUnblockFailure>().having((e)=>e.code,'code','BACKUP_VERIFY_FAILED')));
  expect(s.read(ArchiveManualUnblock.activeKey)['key'],old);
  final other=Scene();final bad=other.helper(hook:(phase)async{if(phase=='writeActive')Directory(other.file('${ArchiveManualUnblock.activeKey}.tmp').path).createSync();});
  await expectLater(bad.release(await bad.preview(current)),throwsA(anything));expect(other.read(ArchiveManualUnblock.activeKey)['key'],old);
 });
 testWidgets('BACK and return cannot leave recovery during local mutation',(t)async{
  final scene=Scene(),entered=Completer<void>(),resume=Completer<void>();
  final h=scene.helper(hook:(phase)async{if(phase=='beforeBackup'){entered.complete();await resume.future;}});
  await t.pumpWidget(MaterialApp(home:Builder(builder:(ctx)=>TextButton(onPressed:()=>showArchiveTaskReport(ctx,directory:()async=>scene.root,requestedKey:current,requestedWork:'new',unblock:h),child:const Text('open')))));
  await t.tap(find.text('open'));await diag.drainIO(t);await t.tap(find.text('人工解除异常阻塞'));await diag.drainIO(t);await t.tap(find.text('确认承担风险并解除'));await diag.drainIO(t);
  expect(entered.isCompleted,isTrue);await t.binding.handlePopRoute();await t.pumpAndSettle();
  expect(find.text('本地任务状态 · 临时只读诊断'),findsOneWidget);
  await t.tap(find.text('返回'));await t.pumpAndSettle();expect(find.text('本地任务状态 · 临时只读诊断'),findsOneWidget);
  resume.complete();for(var i=0;i<6 && find.textContaining('正在核对本地恢复').evaluate().isNotEmpty;i++){await diag.drainIO(t);}
  expect(scene.read(ArchiveManualUnblock.activeKey),isEmpty);await t.tap(find.text('返回'));await t.pumpAndSettle();expect(find.text('open'),findsOneWidget);
 });

}
