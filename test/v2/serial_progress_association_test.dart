import 'package:flauncher/playback/local_range_proxy.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/serial_progress_association.dart';
import 'package:flauncher/playback/serial_mp3_eligibility.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/widgets/for_you_page.dart';
import 'ui_restoration_test.dart' show OfflineFeeds,MemoryFeeds;
import 'recall_session_test.dart' show TestQuark,TestBytes,MemoryStorage;

const subject=ContentItem(id:'douban:424242',title:'PC association fixture',isTv:true,overview:'',date:'2026',providerIds:{'douban':'424242','tmdb':'989898'});
EpisodeSourceBinding source(String id,{bool explicit=false,bool mixed=false,int count=12,bool active=true,int season=1,List<String>? names}) {
 final share=ShareCandidate(shareId:id,name:subject.title,source:'fixture');
 final list=names ?? [for(var n=1;n<=count;n++)'${explicit?'S${season.toString().padLeft(2,'0')}E':''}${n.toString().padLeft(2,'0')}.${mixed && n>=5 && n<=8?'mp3':explicit?'mp4':'mkv'}'];
 return EpisodeSourceBinding(contentKey:subject.key,kind:'tv',share:share,directoryFid:id,directoryPath:'/fixture',confirmed:true,userConfirmed:true,active:active,
   snapshot:[for(var i=0;i<list.length;i++)EpisodeSnapshotFile(ShareFile(share:share,id:'$id-$i',parentId:id,name:list[i],path:'/fixture/${list[i]}',size:3000000000,duration:2700,modified:DateTime(2026,10,1)))]);
}
Set<String> admission(EpisodeSourceBinding b)=>{for(final r in b.snapshot.where((r)=>r.file.name.endsWith('.mp3')))directoryMp3CandidateKey(r.file)};
EpisodeUnit? unitFor(EpisodeSourceBinding b,ShareFile f,{Set<String> admitted=const {}})=>EpisodeProjection.fromBinding(b,directoryMp3Candidates:admitted).units.where((u)=>u.resources.any((r)=>r.file.identity.id==f.identity.id)).firstOrNull;
SerialProgressContext base(EpisodeSourceBinding b,int n,{String profile='dad',ContentItem item=subject})=>SerialProgressContext.forFile(profile:profile,content:item,file:b.snapshot[n-1].file,binding:b,unit:unitFor(b,b.snapshot[n-1].file,admitted:admission(b)));
SerialProgressAssociation resolver(MovieWatchStateStore w,EpisodeSourceBinding b,{EpisodeSourceBinding? anchor,Set<String>? admitted,Set<String> manual=const {}})=>SerialProgressAssociation(profile:'dad',content:subject,binding:b,watch:w,
 knownBindings:[if(anchor!=null)anchor,b],directoryMp3Candidates:admitted ?? admission(b),manuallyAssignedFiles:manual);
Map<String,Object?> prefsSnapshot(SharedPreferences p)=>{for(final k in p.getKeys())k:p.get(k)};

class LocalQuark extends TestQuark {
 final EpisodeSourceBinding binding;int directoryCalls=0;Completer<void>? gate;
 LocalQuark(this.binding);
 @override Future<String?> workspaceAccount()async=>'PC account';
 @override Future<SerialDirectoryListing> listSerialDirectory(ShareCandidate s,String parent,String path,Cancellation t,{int maxPages=4})async {
  directoryCalls++;if(gate!=null)await gate!.future;t.check();return SerialDirectoryListing(binding.snapshot.map((r)=>r.file).toList());
 }
}
class MapEvidence extends MemoryStorage {
 final rows=<String,Map<String,dynamic>>{};
 @override Future<Map<String,dynamic>?> read(String key)async=>rows[key];
 @override Future<Map<String,dynamic>?> readCritical(String key)async=>rows[key];
 @override Future<void> write(String key,Map<String,dynamic> value)async{rows[key]=value;}
}
class LocalPlayback extends PlaybackController {
 final LocalQuark fake;final ready=TestBytes();final memory=MapEvidence();SerialProgressContext? captured;
 LocalPlayback(super.preferences,super.watch,EpisodeSourceBinding b):fake=LocalQuark(b);
 @override LocalQuark get quark=>fake;
 @override TestBytes get mediaReadiness=>ready;
 @override MemoryStorage get discoveryStorage=>memory;
 @override Future<void> play(ShareFile f,{ContentItem? movie,String? profileId,ResolvedMedia? preparedMedia,SerialProgressContext? serialProgress})async {
  captured=serialProgress;await watch.recordSerial(serialProgress!,positionMs:199000,durationMs:2700000,resourceId:f.identity.id);
 }
}

void main(){
 setUp(()=>SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'}));
 test('real same-work mixed case: S1E6/7 reused, first local correction preserved, no writes or projection changes',()async{
  final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),a=source('A',explicit:true,active:false),b=source('B',mixed:true);
  for(final n in [6,7])await w.recordSerial(base(a,n),positionMs:2600000,durationMs:2700000,resourceId:a.snapshot[n-1].file.identity.id);
  await w.recordSerial(base(b,6),positionMs:1092,durationMs:2700000,resourceId:b.snapshot[5].file.identity.id);
  await w.markSerial(base(b,1),true);
  final before=prefsSnapshot(p),bindingBefore=jsonEncode(b.toJson()),r=resolver(w,b,anchor:a);
  for(final n in [6,7]) {
   final result=r.resolve(base(b,n),b.snapshot[n-1].file);
   expect(result.key,base(a,n).key);expect(result.logical,true);expect(w.isSerialWatched(result),true);
  }
  expect(r.resolve(base(b,1),b.snapshot.first.file).key,base(b,1).key);
  expect(prefsSnapshot(p),before);expect(jsonEncode(b.toJson()),bindingBefore);
  expect(base(b,7).logical,false); // Default key generation was not changed.
  expect(resolver(w,b,anchor:a,admitted:{}).resolve(base(b,7),b.snapshot[6].file).key,base(b,7).key);
  expect(w.getSerial(base(b,6))!.positionMs,1092);w.dispose();
 });
 test('40 episode coverage and eligible MP3s share identity policy; no 12 episode cap or file promotion',()async{
  final w=MovieWatchStateStore(await SharedPreferences.getInstance()),a=source('A',explicit:true,count:40,active:false),b=source('B',count:40,mixed:true);
  final r=resolver(w,b,anchor:a);
  for(final n in [4,6,7,15,30,40])expect(r.resolve(base(b,n),b.snapshot[n-1].file).key,base(a,n).key);
  final only=source('only',names:[for(var n=1;n<=12;n++)'${n.toString().padLeft(2,'0')}.mp3']);
  expect(resolver(w,only,anchor:a).resolve(base(only,7),only.snapshot[6].file).key,base(a,7).key);
  final unknown=resolver(w,only,anchor:a,admitted:{});
  expect(unknown.resolve(base(only,7),only.snapshot[6].file).logical,false);
  expect(only.snapshot[6].file.isVideo,false);w.dispose();
 });
 test('local useful progress, local watched, manual identity and canonical cancellation stay authoritative',()async{
  final w=MovieWatchStateStore(await SharedPreferences.getInstance()),a=source('A',explicit:true,active:false),b=source('B');
  final r=resolver(w,b,anchor:a);
  await w.recordSerial(base(b,6),positionMs:199000,durationMs:2700000,resourceId:'local');
  expect(r.resolve(base(b,6),b.snapshot[5].file).key,base(b,6).key);
  await w.markSerial(base(b,7),false);
  expect(r.resolve(base(b,7),b.snapshot[6].file).key,base(b,7).key);
  final c=r.resolve(base(b,8),b.snapshot[7].file);expect(c.key,base(a,8).key);
  final revision=w.serialRevision(c);await w.markSerial(c,false);
  await w.applySerialReceipt(c,completed:true,resourceId:'late',expectedRevision:revision);
  expect(w.isSerialWatched(c),false);expect(w.serialRevision(c),1);
  expect(r.resolve(base(b,8),b.snapshot[7].file).key,c.key);
  final manual=resolver(w,b,anchor:a,manual:{b.snapshot[8].file.identity.id});
  expect(manual.resolve(base(b,9),b.snapshot[8].file).logical,false);
  expect(r.resolve(base(a,6),a.snapshot[5].file).key,base(a,6).key);w.dispose();
 });
 test('partial, short, duplicate, variants, special, combined, season conflict, unknown work all fall back',()async{
  final w=MovieWatchStateStore(await SharedPreferences.getInstance()),a=source('A',explicit:true,active:false);
  final cases=[source('partial')..complete=false,source('short',count:2),
   source('duplicate',names:['01.mkv','02.mkv','03.mkv','03.mp4']),
   source('variant',names:['01.mkv','02.mkv','03.mkv','04会员版.mkv']),
   source('special',names:['01.mkv','02.mkv','03.mkv','SP01.mkv']),
   source('combined',names:['01.mkv','02.mkv','03.mkv','S01E04E05.mkv']),
   source('season',names:['01.mkv','02.mkv','03.mkv','S02E04.mkv']),
   source('unclear',names:['01.mkv','02.mkv','03.mkv','04-other.mkv']),
   source('zip',names:['01.mp3','02.mp3','03.zip'])];
  for(final b in cases)expect(resolver(w,b,anchor:a).resolve(base(b,1),b.snapshot.first.file).key,base(b,1).key,reason:b.directoryFid);
  final b=source('B');expect(resolver(w,b).resolve(base(b,6),b.snapshot[5].file).logical,false);
  final opaque=ContentItem(id:'same-title',title:subject.title,isTv:true,overview:'',date:'2026');
  final untrusted=SerialProgressAssociation(profile:'dad',content:opaque,binding:b,watch:w,knownBindings:[a,b]);
  expect(untrusted.resolve(base(b,6,item:opaque),b.snapshot[5].file).logical,false);
  await w.applySerialReceipt(base(source('S2',explicit:true,season:2),6),completed:true,resourceId:'S2');
  expect(resolver(w,b,anchor:a).resolve(base(b,6),b.snapshot[5].file).logical,false);w.dispose();
 });
 test('snapshots, metadata, profile, source and row mismatch cannot reuse stale association',()async{
  final w=MovieWatchStateStore(await SharedPreferences.getInstance()),a=source('A',explicit:true,active:false),b=source('B');
  final r=resolver(w,b,anchor:a),captured=r.resolve(base(b,7),b.snapshot[6].file);
  expect(captured.key,base(a,7).key);
  expect(r.resolve(base(b,6),b.snapshot[6].file).logical,false);
  expect(r.resolve(base(b,7,profile:'mom'),b.snapshot[6].file).logical,false);
  b.snapshot=[...b.snapshot]; // Same immutable rows still describe the same data.
  expect(r.resolve(base(b,7),b.snapshot[6].file).key,captured.key);
  final replacement=source('B');b.snapshot=[...replacement.snapshot];
  expect(r.resolve(base(b,7),b.snapshot[6].file).logical,false);
  final fresh=resolver(w,b,anchor:a);expect(fresh.resolve(base(b,7),b.snapshot[6].file).key,captured.key);
  b.snapshot=[...b.snapshot,EpisodeSnapshotFile(ShareFile(share:b.share,id:'extra',parentId:b.directoryFid,name:'13.mkv',path:'/fixture/13.mkv',size:3))];
  expect(fresh.resolve(base(b,7),b.snapshot[6].file).logical,false);
  expect(resolver(w,b,anchor:a).resolve(base(b,7),b.snapshot[6].file).key,captured.key);
  b.active=false;expect(resolver(w,b,anchor:a).resolve(base(b,7),b.snapshot[6].file).logical,false);
  expect(captured.key,base(a,7).key);w.dispose();
 });
 test('restart stable A B A, completion-only next target and old records byte-preserved during decisions',()async{
  final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),a=source('A',explicit:true,active:false),b=source('B',mixed:true);
  await w.applySerialReceipt(base(a,7),completed:true,resourceId:a.snapshot[6].file.identity.id);
  final before=prefsSnapshot(p),r=resolver(w,b,anchor:a);
  final available=[for(var n=1;n<=12;n++)r.resolve(base(b,n),b.snapshot[n-1].file)];
  final c=w.serialContinuation('dad',subject,available:available)!;
  expect(c.targetKey,base(a,8).key);expect(w.isSerialWatched(available[6]),true);
  final restarted=MovieWatchStateStore(p),second=resolver(restarted,b,anchor:a);
  for(final n in [1,6,7,8])expect(second.resolve(base(b,n),b.snapshot[n-1].file).key,available[n-1].key);
  expect(prefsSnapshot(p),before);
  final extracted=source('owned');extracted.complete=false;
  expect(resolver(w,extracted,anchor:a).resolve(base(extracted,6),extracted.snapshot[5].file).logical,false);
  restarted.dispose();w.dispose();
 });
 testWidgets('real page checked mark, next episode, actual launch and manual cancellation share context',(t)async{
  t.view.physicalSize=const Size(1920,1080);t.view.devicePixelRatio=1;addTearDown(t.view.resetPhysicalSize);addTearDown(t.view.resetDevicePixelRatio);
  final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),a=source('A',explicit:true,active:false),b=source('B');
  await w.applySerialReceipt(base(a,7),completed:true,resourceId:'old');
  final store=EpisodeBindingStore(p,profile:'dad');await store.save(subject.key,[a,b]);
  var reads=0,searches=0;
  final model=SerialContentController(subject,store,search:(_,__)async{searches++;return [];},read:(_,__,___,____)async{reads++;throw StateError('No IO');});
  final service=LocalPlayback(p,w,b);
  await t.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:w),ChangeNotifierProvider<PlaybackController>.value(value:service)],child:MaterialApp(home:Scaffold(body:SerialContentPage(content:subject,controller:model,embedded:true,detailPresentation:true,startController:false)))));
  await t.pumpAndSettle();expect(find.text('07 ✓'),findsOneWidget);expect(find.text('第8集'),findsOneWidget);
  expect(reads,0);expect(searches,0);expect(service.fake.directoryCalls,0);
  await t.tap(find.text('第8集'));await t.pumpAndSettle();
  expect(service.captured!.key,base(a,8).key);expect(w.getSerial(service.captured!)!.positionMs,199000);
  expect(service.fake.directoryCalls,1); // Existing playback preparation, not association.
  await t.longPress(find.text('07 ✓'));await t.pumpAndSettle();
  expect(find.text('取消已看'),findsOneWidget);await t.tap(find.text('取消已看'));await t.pumpAndSettle();
  expect(w.isSerialWatched(base(a,7)),false);expect(w.serialRevision(base(a,7)),1);
  expect(find.text('07 ✓'),findsNothing);expect(w.getSerial(base(b,7)),isNull);
  await t.pumpWidget(const SizedBox());model.dispose();service.dispose();w.dispose();
 });
 testWidgets('prepared launch retains captured associated key across rapid binding change',(t)async{
  t.view.physicalSize=const Size(1920,1080);t.view.devicePixelRatio=1;addTearDown(t.view.resetPhysicalSize);addTearDown(t.view.resetDevicePixelRatio);
  final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),a=source('A',explicit:true,active:false),b=source('B');
  await w.applySerialReceipt(base(a,7),completed:true,resourceId:'old');
  final store=EpisodeBindingStore(p,profile:'dad');await store.save(subject.key,[a,b]);
  final model=SerialContentController(subject,store,search:(_,__)async=>[],read:(_,__,___,____)async=>throw StateError('No IO'));
  final service=LocalPlayback(p,w,b);service.fake.gate=Completer<void>();
  await t.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:w),ChangeNotifierProvider<PlaybackController>.value(value:service)],child:MaterialApp(home:Scaffold(body:SerialContentPage(content:subject,controller:model,embedded:true,detailPresentation:true,startController:false)))));
  await t.pumpAndSettle();await t.tap(find.text('第8集'));await t.pump();
  final c=source('C',names:['01.mkv','02.mkv','03.mkv','03.mp4']);
  model.current!.active=false;model.bindings.add(c);model.current=c;model.notifyListeners();await t.pump();
  service.fake.gate!.complete();await t.pumpAndSettle();
  expect(service.captured!.key,base(a,8).key);expect(service.captured!.bindingIdentity,b.identity);
  expect(w.getSerial(base(c,3)),isNull);expect(model.current!.identity,c.identity);
  await t.pumpWidget(const SizedBox());model.dispose();service.dispose();w.dispose();
 });
 test('actual playback controller uses associated resume and rejects late completion after correction',()async{
  final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),a=source('A',explicit:true,active:false),b=source('B',mixed:true);
  await w.recordSerial(base(a,6),positionMs:199000,durationMs:2700000,resourceId:'old');
  final c=resolver(w,b,anchor:a).resolve(base(b,6),b.snapshot[5].file);
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final dir=await Directory.systemTemp.createTemp('ltv-association-receipt-');
  messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),(call)async=>dir.path);
  int? requested;
  messenger.setMockMethodCallHandler(PlaybackController.platform,(call)async{
   if(call.method=='playVideo'){
    requested=call.arguments['position'];await w.markSerial(c,false);
    return {'uri':call.arguments['uri'],'completed':true};
   }return true;
  });
  final service=PlaybackController(p,w);late ResolvedMedia media;
  media=ResolvedMedia(file:b.snapshot[5].file,upstream:Uri.parse('http://127.0.0.1:1/unused'),headers:{},refresh:(_)async=>media);
  try {
   await service.play(media.file,preparedMedia:media,serialProgress:c);
   expect(requested,169000);expect(w.isSerialWatched(c),false);expect(w.serialRevision(c),1);
   expect(w.getSerial(base(b,6)),isNull);expect(w.getSerial(c)!.positionMs,0);
  } finally {service.dispose();await Future<void>.delayed(const Duration(milliseconds:50));w.dispose();messenger.setMockMethodCallHandler(PlaybackController.platform,null);messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),null);}
 });
 test('non-EOS receipt in the last minutes completes and keeps its position',()async{
  final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),a=source('A',explicit:true,active:false),b=source('B',mixed:true);
  await w.recordSerial(base(a,6),positionMs:199000,durationMs:2700000,resourceId:'old');
  final c=resolver(w,b,anchor:a).resolve(base(b,6),b.snapshot[5].file);
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final dir=await Directory.systemTemp.createTemp('ltv-association-receipt-');
  messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),(call)async=>dir.path);
  int? requested;
  messenger.setMockMethodCallHandler(PlaybackController.platform,(call)async{
   if(call.method=='playVideo'){
    requested=call.arguments['position'];
    return {'uri':call.arguments['uri'],'position':2690000,'duration':2700000,'completed':false};
   }return true;
  });
  final service=PlaybackController(p,w);late ResolvedMedia media;
  media=ResolvedMedia(file:b.snapshot[5].file,upstream:Uri.parse('http://127.0.0.1:1/unused'),headers:{},refresh:(_)async=>media);
  try {
   await service.play(media.file,preparedMedia:media,serialProgress:c);
   expect(requested,169000);expect(w.isSerialWatched(c),true);
   expect(w.getSerial(base(b,6)),isNull);expect(w.getSerial(c)!.positionMs,2690000);
  } finally {service.dispose();await Future<void>.delayed(const Duration(milliseconds:50));w.dispose();messenger.setMockMethodCallHandler(PlaybackController.platform,null);messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),null);}
 });
 test('trusted EOS marks only the captured profile and survives restart',()async{
  final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),a=source('A',explicit:true,active:false),b=source('B',mixed:true);
  await w.recordSerial(base(a,6),positionMs:199000,durationMs:2700000,resourceId:'old');
  final c=resolver(w,b,anchor:a).resolve(base(b,6),b.snapshot[5].file);
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final dir=await Directory.systemTemp.createTemp('ltv-association-receipt-');
  messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),(call)async=>dir.path);
  int? requested;
  messenger.setMockMethodCallHandler(PlaybackController.platform,(call)async{
   if(call.method=='playVideo'){
    requested=call.arguments['position'];
    return {'uri':call.arguments['uri'],'position':2690000,'duration':2700000,'completed':true};
   }return true;
  });
  final service=PlaybackController(p,w);late ResolvedMedia media;
  media=ResolvedMedia(file:b.snapshot[5].file,upstream:Uri.parse('http://127.0.0.1:1/unused'),headers:{},refresh:(_)async=>media);
  try {
   await service.play(media.file,preparedMedia:media,serialProgress:c);
   expect(requested,169000);expect(w.isSerialWatched(c),true);expect(w.serialRevision(c),0);
   expect(w.getSerial(base(b,6)),isNull);expect(w.getSerial(c)!.positionMs,2690000);
   final restored=MovieWatchStateStore(p);
   expect(restored.isSerialWatched(c),isTrue);
   expect(restored.isSerialWatched(base(b,6,profile:'daughter')),isFalse);
   restored.dispose();
  } finally {service.dispose();await Future<void>.delayed(const Duration(milliseconds:50));w.dispose();messenger.setMockMethodCallHandler(PlaybackController.platform,null);messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),null);}
 });
 testWidgets('existing scoped MP3 admission feeds real page marks without extra directory requests',(t)async{
  t.view.physicalSize=const Size(1920,1080);t.view.devicePixelRatio=1;addTearDown(t.view.resetPhysicalSize);addTearDown(t.view.resetDevicePixelRatio);
  final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),a=source('A',explicit:true,active:false),b=source('B',mixed:true);
  for(final n in [6,7])await w.applySerialReceipt(base(a,n),completed:true,resourceId:'old');
  final store=EpisodeBindingStore(p,profile:'dad');await store.save(subject.key,[a,b]);
  final model=SerialContentController(subject,store,search:(_,__)async=>throw StateError('No search'),read:(_,__,___,____)async=>throw StateError('No directory read'));
  final service=LocalPlayback(p,w,b),seed=b.snapshot[4].file;
  service.memory.rows[manualVideoKey(seed)]={'name':seed.name,'size':seed.size,'parent':seed.parentId,'modified':null,'container':'MP4'};
  final scope=manualFolderPermissionKey(seed,'dad',subject.key,'PC account')!;
  service.memory.rows[scope]={'verifiedPlayback':true,'seedFile':seed.identity.id};
  final before=jsonEncode(service.memory.rows),prefsBefore=prefsSnapshot(p);
  await t.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:w),ChangeNotifierProvider<PlaybackController>.value(value:service)],child:MaterialApp(home:Scaffold(body:SerialContentPage(content:subject,controller:model,embedded:true,detailPresentation:true,startController:false)))));
  await t.pumpAndSettle();model.notifyListeners();await t.pumpAndSettle();expect(find.text('06 ✓'),findsOneWidget);expect(find.text('07 ✓'),findsOneWidget);expect(find.text('第8集'),findsOneWidget);
  expect(service.fake.directoryCalls,0);expect(jsonEncode(service.memory.rows),before);expect(prefsSnapshot(p),prefsBefore);
  expect(service.memory.rows.containsKey(manualVideoKey(b.snapshot[5].file)),false);
  await t.pumpWidget(const SizedBox());model.dispose();service.dispose();w.dispose();
 });
 testWidgets('home uses same local association for ordinary numbered next episode',(t)async{
  final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),a=source('A',explicit:true,active:false),b=source('B');
  await w.applySerialReceipt(base(a,7),completed:true,resourceId:'old');await EpisodeBindingStore(p,profile:'dad').save(subject.key,[a,b]);
  final service=LocalPlayback(p,w,b),people=Personalization(p),metadata=DiscoveryService();
  final hub=DiscoveryHub(p,douban:ContentFeed(OfflineFeeds(),storage:MemoryFeeds()),bilibili:ContentFeed(OfflineFeeds(),storage:MemoryFeeds()));
  await t.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:w),ChangeNotifierProvider.value(value:people),ChangeNotifierProvider.value(value:metadata),ChangeNotifierProvider.value(value:hub),ChangeNotifierProvider<PlaybackController>.value(value:service)],child:MaterialApp(home:Scaffold(body:ForYouPage(focusHeader:(){},focusDock:(){},showSettings:(){})))));
  await t.pumpAndSettle();await t.tap(find.text('继续播放 (1)'));await t.pumpAndSettle();
  expect(find.text('第8集 · 待播放'),findsWidgets);expect(service.fake.directoryCalls,0);expect(w.getSerial(base(b,8)),isNull);
  await t.pumpWidget(const SizedBox());service.dispose();w.dispose();people.dispose();metadata.dispose();hub.dispose();
 });

}
