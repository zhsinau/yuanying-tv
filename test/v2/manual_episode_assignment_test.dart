import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/widgets/manual_episode_assignment_page.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'v244_episodic_test.dart' show show,share,file,binding;
import '../support/wait.dart';

class Memory extends ResourceDiscoveryStorage {
  final data=<String,Map<String,dynamic>>{};
  bool fail=false,broken=false;
  @override Future<Map<String,dynamic>?> readCritical(String k)async{if(broken)throw const FormatException();return data[k];}
  @override Future<void> write(String k,Map<String,dynamic> v)async{if(fail)throw StateError('disk');data[k]=v;}
}
ManualEpisodeAssignment assignment(int n,{String? id,int? season,String? content,ShareFile? source})=>
 ManualEpisodeAssignment(contentKey:content ?? show.key,kind:'tv',season:season,episode:n,file:source ?? file('S01E$n.mp4',id:id));
Future<SerialContentController> controller(Memory memory) async {
 final prefs=await SharedPreferences.getInstance();
 return SerialContentController(show,EpisodeBindingStore(prefs),manualStore:ManualEpisodeStore(memory),
  read:(_,__,___,____)async=>const SerialDirectoryListing([]),search:(_,__)async=>[]);
}
void main(){
 setUp(()=>SharedPreferences.setMockInitialValues({}));
 test('no assignments preserves exact projection and folder state',(){
  final b=binding(confirmed:true,active:true,files:[file('S01E01.mp4')]);
  final original=EpisodeProjection.fromBinding(b);
  expect(identical(applyManualEpisodes(b,original,[]),original),true);expect(b.confirmed,true);
 });
 test('single missing episode added and other episodes unchanged',(){
  final b=binding(confirmed:true,active:true,files:[file('S01E08.mp4'),file('S01E10.mp4')]);
  final p=applyManualEpisodes(b,EpisodeProjection.fromBinding(b),[assignment(9,season:1)]);
  expect(p.units.map((u)=>u.locator.episodes.single),[8,9,10]);expect(b.snapshot.length,2);
 });
 test('replace same slot only and preserve original automatic resource',(){
  final b=binding(files:[file('S01E08.mp4'),file('S01E09.mp4')]);
  final p=applyManualEpisodes(b,EpisodeProjection.fromBinding(b),[assignment(9,season:1,id:'alternate')]);
  expect(p.units.last.resources.single.file.id,'alternate');expect(b.snapshot.last.file.id,'S01E09.mp4');
 });
 test('bare directory remains visible when one override is added',(){
  final b=binding(files:[for(var i=1;i<=18;i++)file('$i.mkv',path:'/Show/$i.mkv')]);
  final p=applyManualEpisodes(b,EpisodeProjection.fromBinding(b),[assignment(9)]);
  expect(p.units.length,18);expect(p.units.where((u)=>u.localKey=='manual:unseasoned:9').length,1);
 });
 test('multi episode file loses overridden locator only',(){
  final b=binding(files:[file('S01E01E02.mp4')]);
  final p=applyManualEpisodes(b,EpisodeProjection.fromBinding(b),[assignment(2,season:1)]);
  expect(p.units.first.locator.episodes,[1]);expect(p.units.first.resources.single.file.name,'S01E01E02.mp4');
 });
 test('different seasons are separate slots',()async{
  final c=await controller(Memory());await c.assignEpisodes([assignment(1,season:1),assignment(1,season:2)]);
  expect(c.manualAssignments.length,2);c.dispose();
 });
 test('cross share and parent references survive restart',()async{
  final mem=Memory(),c=await controller(Memory());c.dispose();
  final store=ManualEpisodeStore(mem);
  final f=ShareFile(share:const ShareCandidate(shareId:'other',name:'other',source:'fixture'),id:'different',parentId:'parent-other',name:'09.mkv',size:123);
  await store.save(show.key,'tv',{'unseasoned:9':assignment(9,source:f)});
  final restored=await ManualEpisodeStore(mem).load(show.key,'tv');
  expect(restored.values.single.file.share.shareId,'other');expect(restored.values.single.file.parentId,'parent-other');
 });
 test('batch four assignments atomically persisted and restored',()async{
  final mem=Memory(),c=await controller(mem);await c.assignEpisodes([for(var n=15;n<=18;n++)assignment(n)]);
  final next=await controller(mem);await next.loadManual();expect(next.manualAssignments.length,4);c.dispose();next.dispose();
 });
 test('batch duplicate target rejected before write',()async{
  final mem=Memory(),c=await controller(mem);
  await expectLater(c.assignEpisodes([assignment(9,id:'a'),assignment(9,id:'b')]),throwsStateError);
  expect(mem.data,isEmpty);expect(c.manualAssignments,isEmpty);c.dispose();
 });
 test('failed atomic persistence preserves memory and stored snapshot',()async{
  final mem=Memory(),c=await controller(mem);await c.assignEpisodes([assignment(9,id:'old')]);mem.fail=true;
  await expectLater(c.assignEpisodes([assignment(9,id:'new'),assignment(10)]),throwsStateError);
  expect(c.manualAssignments.values.single.file.id,'old');expect((await ManualEpisodeStore(mem).load(show.key,'tv')).length,1);c.dispose();
 });
 test('cancel restores unmodified automatic mapping',()async{
  final mem=Memory(),c=await controller(mem);final b=binding(confirmed:true,active:true,files:[file('S01E09.mp4')]);c.bindings.add(b);
  await c.assignEpisodes([assignment(9,season:1,id:'new')]);expect(c.projection(b).units.single.resources.single.file.id,'new');
  await c.cancelAssignment('1:9');expect(c.projection(b).units.single.resources.single.file.id,'S01E09.mp4');c.dispose();
 });
 test('absent legacy snapshot keeps old behavior and creates no map',()async{
  final mem=Memory(),c=await controller(mem);await c.loadManual();expect(c.manualReady,true);expect(mem.data,isEmpty);c.dispose();
 });
 test('content kind and profile cannot cross associate',()async{
  final mem=Memory(),s=ManualEpisodeStore(mem);await s.save(show.key,'tv',{'unseasoned:9':assignment(9)});
  expect(await s.load('other','tv'),isEmpty);expect(await s.load(show.key,'variety'),isEmpty);
  expect(await ManualEpisodeStore(mem,profile:'other').load(show.key,'tv'),isEmpty);
 });
 test('wrong work directories and unsupported nonvideo rejected',(){
  expect(()=>assignment(1,content:'other').validate(show.key,'tv'),throwsFormatException);
  expect(()=>assignment(1,source:file('Folder',directory:true)).validate(show.key,'tv'),throwsFormatException);
  expect(()=>assignment(1,source:file('01.zip')).validate(show.key,'tv'),throwsFormatException);
 });
 test('owned file must retain account identity',(){
  final f=ShareFile(share:share,id:'owned',parentId:'job',name:'09.mkv',size:1,accountOwned:true);
  expect(()=>assignment(9,source:f).validate(show.key,'tv'),throwsFormatException);
 });
 test('corrupt critical store fails closed instead of reverting mapping',()async{
  final mem=Memory()..broken=true,c=await controller(mem);await c.loadManual();expect(c.manualReady,false);
  await expectLater(c.assignEpisodes([assignment(9)]),throwsStateError);expect(mem.data,isEmpty);c.dispose();
 });
 test('suggestion does not treat year resolution or arbitrary number as episode',(){
  expect(suggestedEpisode(file('09.mkv')),9);expect(suggestedEpisode(file('S06E07.mkv')),7);
  expect(suggestedEpisode(file('Movie.2026.2160p.mkv')),null);expect(suggestedEpisode(file('Unknown.mkv')),null);
 });
 test('real atomic disk storage survives new store instance',()async{
  final dir=await Directory.systemTemp.createTemp('manual-episodes-test-');
  try{final storage=ResourceDiscoveryStorage(directory:()async=>dir);await ManualEpisodeStore(storage).save(show.key,'tv',{'unseasoned:9':assignment(9)});
    expect((await ManualEpisodeStore(ResourceDiscoveryStorage(directory:()async=>dir)).load(show.key,'tv')).values.single.episode,9);
  }finally{await deleteWhenReleased(dir);}
 });
 testWidgets('remote keypad editing and BACK preserve form without saving',(t)async{
  final mem=Memory(),c=await controller(mem);await c.loadManual();
  await t.pumpWidget(MaterialApp(home:Builder(builder:(ctx)=>TextButton(onPressed:()=>Navigator.push(ctx,MaterialPageRoute(builder:(_)=>ManualEpisodeAssignmentPage(model:c,files:[EpisodeSnapshotFile(file('unknown.mkv'))],accountScope:'',single:true))),child:const Text('open')))));
  await t.tap(find.text('open'));await t.pumpAndSettle();await t.tap(find.byKey(const ValueKey('number:0')));await t.pumpAndSettle();
  await t.sendKeyEvent(LogicalKeyboardKey.enter);await t.pump();await t.tap(find.byKey(const ValueKey('number-pad:11')));await t.pumpAndSettle();
  expect(find.text('第1集'),findsOneWidget);
  await t.binding.handlePopRoute();await t.pumpAndSettle();expect(mem.data,isEmpty);c.dispose();
 });
 test('successive replacement and restart retain only current file',()async{
  final mem=Memory(),c=await controller(mem);await c.assignEpisodes([assignment(9,id:'a')]);await c.assignEpisodes([assignment(9,id:'b')]);
  final next=await controller(mem);await next.loadManual();expect(next.manualAssignments.values.single.file.id,'b');c.dispose();next.dispose();
 });
 test('cancel persists across restart without deleting folder confirmation',()async{
  final mem=Memory(),c=await controller(mem);final b=binding(confirmed:true,active:true,files:[file('S01E09.mp4')]);
  c.bindings.add(b);await c.store.save(show.key,c.bindings);await c.assignEpisodes([assignment(9)]);await c.cancelAssignment('unseasoned:9');
  final next=await controller(mem);await next.loadManual();expect(next.manualAssignments,isEmpty);expect(next.current!.confirmed,true);c.dispose();next.dispose();
 });
 test('manual map never overlays an unconfirmed browsing directory',()async{
  final c=await controller(Memory());await c.assignEpisodes([assignment(9,season:1,id:'manual')]);
  final b=binding(files:[file('S01E09.mp4')]);expect(c.projection(b).units.single.resources.single.file.id,'S01E09.mp4');c.dispose();
 });
 test('manual only source has selector without persisted fake directory',()async{
  final c=await controller(Memory());await c.assignEpisodes([assignment(9)]);expect(c.bindings,isEmpty);
  expect(c.projection(c.presentationBinding!).units.single.resources.single.file.id,'S01E9.mp4');c.dispose();
 });
 test('verified disguised video preserves rescue intent without making it video',(){
  final f=file('09.mp3');final a=ManualEpisodeAssignment(contentKey:show.key,kind:'tv',episode:9,file:f,extensionRescue:true);
  a.validate(show.key,'tv');expect(a.file.isVideo,false);expect(ManualEpisodeAssignment.fromJson(a.toJson()).extensionRescue,true);
 });
 testWidgets('single save updates selector while all automatic neighbors remain',(t)async{
  final mem=Memory(),c=await controller(mem);final b=binding(confirmed:true,active:true,files:[file('S01E08.mp4'),file('S01E10.mp4')]);c.bindings.add(b);c.current=b;await c.loadManual();
  await t.pumpWidget(MaterialApp(home:Builder(builder:(ctx)=>TextButton(onPressed:()=>Navigator.push(ctx,MaterialPageRoute(builder:(_)=>ManualEpisodeAssignmentPage(model:c,files:[EpisodeSnapshotFile(file('09.mkv',path:'/other/09.mkv'))],accountScope:'',single:true,season:1))),child:const Text('open')))));
  await t.tap(find.text('open'));await t.pumpAndSettle();await t.tap(find.byKey(const ValueKey('save')));await t.pumpAndSettle();
  expect(c.projection(b).units.map((u)=>u.locator.episodes.single),[8,9,10]);expect(b.snapshot.length,2);c.dispose();
 });
 testWidgets('batch TV form preserves selection and rejects duplicate numbers',(t)async{
  final mem=Memory(),c=await controller(mem);await c.loadManual();
  await t.pumpWidget(MaterialApp(home:ManualEpisodeAssignmentPage(model:c,files:[EpisodeSnapshotFile(file('09.mkv',id:'a')),EpisodeSnapshotFile(file('09.mkv',id:'b'))],accountScope:'')));
  await t.tap(find.byKey(const ValueKey('select:0')));await t.tap(find.byKey(const ValueKey('select:1')));await t.tap(find.byKey(const ValueKey('save')));await t.pumpAndSettle();
  expect(find.text('目标集数重复，请修正后保存'),findsOneWidget);expect(mem.data,isEmpty);c.dispose();
 });
 testWidgets('manual file failure shows reselection message and never plays automatic fallback',(t)async{
  final c=await controller(Memory());final b=binding(confirmed:true,active:true,files:[file('S01E09.mp4')]);c.bindings.add(b);c.current=b;
  await c.assignEpisodes([assignment(9,season:1,id:'missing')]);final calls=<String>[];
  await t.pumpWidget(MaterialApp(home:SerialContentPage(content:show,controller:c,startController:false,embedded:true,playFile:(f)async{calls.add(f.id);throw const PlaybackFailure('RESOURCE_GONE');})));
  await t.pumpAndSettle();await t.tap(find.text('09'));await t.pumpAndSettle();
  expect(calls,['missing']);expect(find.textContaining('人工指定文件暂不可用'),findsOneWidget);
  await t.pumpWidget(const SizedBox());c.dispose();
 });
}
