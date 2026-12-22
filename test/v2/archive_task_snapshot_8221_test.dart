import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/archive_task_snapshot.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/widgets/archive_task_report_dialog.dart';
import 'package:flauncher/widgets/manual_archive_resources.dart';
import 'maintenance_p6_ui_test.dart' as offline;

const current='archive-rescue:v1:share-one:file-one',other='archive-rescue:v1:share-two:file-two';
class Fixture {
 final Directory root;
 Fixture(this.root);
 static Future<Fixture> create()async=>Fixture(Directory.systemTemp.createTempSync('ltv-archive-snapshot-'));
 File file(String key,{bool legacy=false})=>File('${root.path}/resource-discovery-v2/${legacy?base64Url.encode(utf8.encode(key)).replaceAll('=',''):ArchiveTaskSnapshot.digest(key)}.json');
 Future<void> put(String key,Map<String,dynamic> row,{bool legacy=false})async{
  final f=file(key,legacy:legacy);f.parent.createSync(recursive:true);f.writeAsStringSync(jsonEncode(row));
 }
 Future<Map<String,String>> hashes()async=>{for(final f in root.listSync(recursive:true).whereType<File>())f.path:sha256.convert(f.readAsBytesSync()).toString()};
 Future<Map<String,Object?>> capture({Future<void> Function()? between})=>ArchiveTaskSnapshot(()async=>root,betweenObservations:between).capture(requestedKey:current,requestedWork:'tmdb:movie:1');
}
class NoCloudQuark extends offline.PreferenceQuark {
 int forbiddenCalls=0;
 @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation cancel,{Map<String,dynamic>? body,Map<String,String> params=const {}})async {forbiddenCalls++;throw StateError('CLOUD_NOT_ALLOWED');}
 @override Future<Map<String,dynamic>> archiveSubmission(String path,Cancellation cancel,Map<String,dynamic> body)async {forbiddenCalls++;throw StateError('CLOUD_NOT_ALLOWED');}
 @override Future<String?> workspaceAccount()async {forbiddenCalls++;throw StateError('CLOUD_NOT_ALLOWED');}
}
class ReadOnlyPlayback extends offline.PreferencePlayback {
 final ResourceDiscoveryStorage local;
 final NoCloudQuark forbidden=NoCloudQuark();
 @override NoCloudQuark get quark=>forbidden;
 ReadOnlyPlayback(super.preferences,super.watch,this.local);
 @override ResourceDiscoveryStorage get discoveryStorage=>local;
}

Future<void> drainIO(WidgetTester t)async {
 for(var n=0;n<35;n++){await t.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:10)));await t.pump();}
 await t.pumpAndSettle();
}
void main(){
 test('save and unarchive uncertainty, existing task mismatch and history guard preserve every source byte',()async{
  final f=await Fixture.create();
  for(final stage in ['save','unarchive']) {
   await f.put(ArchiveTaskSnapshot.activeKey,{'key':current,'stage':stage,'taskId':null});
   await f.put(current,{'movieKey':'tmdb:movie:1','${stage}Submitted':true,'${stage}IntentAt':'2026-10-17T12:00:00Z'});
   final before=await f.hashes(),r=await f.capture();
   expect((r['localConditions'] as Map)['${stage}SubmittedWithoutValidTaskId'],true);
   expect(r['logicalSourceCount'],2);expect(r['consistentAcrossReads'],true);expect(await f.hashes(),before);
  }
  await f.put(ArchiveTaskSnapshot.activeKey,{'key':other,'stage':'save','taskId':null});
  await f.put(other,{'saveSubmitted':true,'saveTask':null});
  await f.put('not-related',{'cookie':'SECRET_NOT_READ'});
  final before=await f.hashes(),r=await f.capture();
  expect(r['logicalSourceCount'],3);expect((r['active'] as Map)['sameAsRequested'],false);
  expect((r['localConditions'] as Map)['otherActiveWithoutValidTaskId'],true);expect(await f.hashes(),before);
  await f.put(ArchiveTaskSnapshot.activeKey,{'key':current,'stage':'save','taskId':'private-active-id'});
  await f.put(current,{'saveTask':'private-other-id'});
  final m=await f.capture();expect((m['active'] as Map)['matchesStageJournalTask'],false);
  expect(jsonEncode(m),isNot(contains('private-')));
 });
 test('missing null empty invalid and absent historical times are distinct, not inferred or persisted',()async{
  final f=await Fixture.create();await f.put(current,{'saveSubmitted':null,'saveTask':'','saveState':27,'saveError':'https://secret.invalid/?token=LEAK','unarchiveSubmitted':'true','unarchiveTask':44});
  final before=await f.hashes(),r=await f.capture(),j=r['currentJournal'] as Map,s=j['save'] as Map,u=j['unarchive'] as Map;
  expect((s['submitted'] as Map)['status'],'NULL');expect((s['task'] as Map)['status'],'EMPTY');
  expect((s['state'] as Map)['status'],'INVALID_TYPE');expect((s['error'] as Map)['status'],'UNRECOGNIZED_VALUE');
  expect((s['intentAt'] as Map)['status'],'NOT_RECORDED');expect((u['submitted'] as Map)['status'],'INVALID_TYPE');
  expect(jsonEncode(r),isNot(contains('LEAK')));expect(await f.hashes(),before);
 });
 test('no directory creation, root errors, corrupt primary, oversized and non-file source report separately',()async{
  final f=await Fixture.create(),missing=Directory('${f.root.path}/missing-root');
  final r=await ArchiveTaskSnapshot(()async=>missing).capture(requestedKey:current,requestedWork:'work');
  expect((r['currentJournal'] as Map)['readStatus'],'MISSING');expect(await missing.exists(),false);
  final unavailable=await ArchiveTaskSnapshot(()async=>throw const FileSystemException('secret-token')).capture(requestedKey:current,requestedWork:'work');
  expect(unavailable['readStatus'],'ROOT_UNAVAILABLE');expect(jsonEncode(unavailable),isNot(contains('secret-token')));
  await f.file(current).parent.create(recursive:true);await f.file(current).writeAsString('{broken');await f.put(current,{'saveTask':'legacy'},legacy:true);
  expect(((await f.capture())['currentJournal'] as Map)['readStatus'],'CORRUPT');
  await f.file(current).writeAsBytes(List.filled(ArchiveTaskSnapshot.maxSourceBytes+1,32));
  expect(((await f.capture())['currentJournal'] as Map)['readStatus'],'OVERSIZE');
  await f.file(current).delete();await Directory(f.file(current).path).create();
  expect(((await f.capture())['currentJournal'] as Map)['readStatus'],'UNREADABLE');
 });
 test('legacy missing-primary compatibility and concurrent atomic replacement are bounded',()async{
  final f=await Fixture.create();await f.put(current,{'saveSubmitted':true},legacy:true);
  expect(((await f.capture())['currentJournal'] as Map)['readStatus'],'OK');
  await f.put(ArchiveTaskSnapshot.activeKey,{'key':current,'stage':'save','taskId':null});
  var rounds=0;
  final r=await f.capture(between:()async{rounds++;await f.put(ArchiveTaskSnapshot.activeKey,{'key':other,'stage':'unarchive','taskId':null});});
  expect(rounds,1);expect(r['consistency'],'CHANGED_DURING_READ');expect(r.containsKey('otherActiveJournal'),false);
  expect((r['localConditions'] as Map).values,everyElement(isNull));
 });
 test('invalid active namespace is never followed; credentials and raw task IDs cannot escape whitelist',()async{
  final f=await Fixture.create();await f.put(ArchiveTaskSnapshot.activeKey,{'key':'../../credential-secret','stage':'SECRET_STAGE','taskId':'RAW_TASK_SECRET','cookie':'COOKIE_SECRET'});
  await f.put(current,{'movieKey':'PRIVATE_WORK','saveTask':'RAW_OTHER_TASK_SECRET','saveSubmitted':true,'saveState':'UNKNOWN','saveError':'RECEIPT_PARSE','token':'TOKEN_SECRET','downloadUrl':'URL_SECRET','unarchiveError':'COOKIE_SECRET'});
  final r=await f.capture(),encoded=jsonEncode(r);expect(r['logicalSourceCount'],2);
  for(final secret in ['credential-secret','RAW_TASK_SECRET','COOKIE_SECRET','RAW_OTHER_TASK_SECRET','PRIVATE_WORK','TOKEN_SECRET','URL_SECRET','SECRET_STAGE'])expect(encoded,isNot(contains(secret)));
  expect((r['currentJournal'] as Map)['matchesRequestedWork'],false);
 });
 testWidgets('report capture and save are explicit, output stays separate and task sources unchanged',(t)async{
  t.view.physicalSize=const Size(1920,1080);t.view.devicePixelRatio=1;addTearDown(t.view.resetPhysicalSize);addTearDown(t.view.resetDevicePixelRatio);
  final f=await Fixture.create(),output=Directory.systemTemp.createTempSync('ltv-sanitized-output-');
  await f.put(current,{'saveSubmitted':true});final before=await f.hashes();
  await t.pumpWidget(MaterialApp(home:Scaffold(body:Builder(builder:(c)=>TextButton(onPressed:()=>showDialog<void>(context:c,builder:(_)=>ArchiveTaskReportDialog(reader:ArchiveTaskSnapshot(()async=>f.root),requestedKey:current,requestedWork:'work',outputDirectory:()async=>output)),child:const Text('open'))))));
  expect(output.listSync().isEmpty,true);await t.tap(find.text('open'));await drainIO(t);
  expect(output.listSync().isEmpty,true);await t.tap(find.text('保存脱敏报告'));await drainIO(t);
  final files=output.listSync(recursive:true).whereType<File>().toList();expect(files,hasLength(1));
  final bytes=files.single.readAsBytesSync(),digest=sha256.convert(bytes).toString();expect(find.textContaining(digest),findsOneWidget);
  expect(jsonDecode(utf8.decode(bytes))['schema'],1);expect(await f.hashes(),before);
  await t.binding.handlePopRoute();await t.pumpAndSettle();expect(find.text('open'),findsOneWidget);await t.pumpWidget(const SizedBox());
 });
 testWidgets('confirmation diagnostics never invoke archive tasks and compile switch controls visibility',(t)async{
  t.view.physicalSize=const Size(1920,1080);t.view.devicePixelRatio=1;addTearDown(t.view.resetPhysicalSize);addTearDown(t.view.resetDevicePixelRatio);
  await t.runAsync(ContextQualifier.load);SharedPreferences.setMockInitialValues({});final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),f=await Fixture.create();var reads=0;
  final service=ReadOnlyPlayback(p,w,ResourceDiscoveryStorage(directory:()async{reads++;return f.root;}));
  final archive=ShareFile(share:offline.share,id:'archive',parentId:'folder',name:'${offline.movie.title}.2026.7z',size:999999,path:'/${offline.movie.title}/movie.7z');
  await t.pumpWidget(ChangeNotifierProvider<PlaybackController>.value(value:service,child:MaterialApp(home:Builder(builder:(c)=>TextButton(onPressed:()=>showManualArchive(c,service,offline.movie,archive),child:const Text('archive'))))));
  await t.tap(find.text('archive'));await t.pumpAndSettle();expect(reads,0);
  expect(find.text('读取本地任务状态（临时）'),archiveTaskDiagnostics?findsOneWidget:findsNothing);
  if(archiveTaskDiagnostics){await t.tap(find.text('读取本地任务状态（临时）'));await drainIO(t);expect(reads,1);expect(find.text('本地任务状态 · 临时只读诊断'),findsOneWidget);await t.binding.handlePopRoute();await t.pumpAndSettle();}
  expect(service.forbidden.forbiddenCalls,0);expect(service.fake.listings,0);expect(service.played,isNull);expect(f.root.listSync().isEmpty,true);
  await t.tap(find.text('返回'));await t.pumpAndSettle();await t.pumpWidget(const SizedBox());service.dispose();w.dispose();
 });
 test('journal atomic replacement and empty task ID expose original branch semantics without mutation',()async{
  final f=await Fixture.create();await f.put(current,{'saveSubmitted':true,'saveTask':''});
  var r=await f.capture();expect((r['localConditions'] as Map)['saveSubmittedWithoutValidTaskId'],true);
  expect((r['localConditions'] as Map)['saveSubmittedWithoutStringTask'],false);
  r=await f.capture(between:()async{
   final tmp=File('${f.file(current).path}.fixture');tmp.writeAsStringSync(jsonEncode({'saveSubmitted':true,'saveTask':'new-private-task'}));tmp.renameSync(f.file(current).path);
  });
  expect(r['consistentAcrossReads'],false);expect((r['localConditions'] as Map).values,everyElement(isNull));
 });
 testWidgets('saving failure is sanitized and never falls back into source storage',(t)async{
  t.view.physicalSize=const Size(1920,1080);t.view.devicePixelRatio=1;addTearDown(t.view.resetPhysicalSize);addTearDown(t.view.resetDevicePixelRatio);
  final f=await Fixture.create();await f.put(current,{'saveSubmitted':true});final before=await f.hashes();
  await t.pumpWidget(MaterialApp(home:Scaffold(body:ArchiveTaskReportDialog(reader:ArchiveTaskSnapshot(()async=>f.root),requestedKey:current,requestedWork:'work',outputDirectory:()async=>throw const FileSystemException('COOKIE_OR_TOKEN_SECRET')))));
  await drainIO(t);await t.tap(find.text('保存脱敏报告'));await drainIO(t);
  expect(find.textContaining('报告保存失败'),findsOneWidget);expect(find.textContaining('COOKIE_OR_TOKEN_SECRET'),findsNothing);expect(await f.hashes(),before);
  await t.pumpWidget(const SizedBox());
 });

}
