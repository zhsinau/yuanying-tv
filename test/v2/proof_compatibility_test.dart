import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'proof_writer_pipeline_test.dart' show ProofPlayback;
import 'package:flauncher/playback/quark_resolver.dart';
import 'v244_episodic_test.dart' show show;

Future<(Directory,List<ShareFile>)> historicalFixture()async {
  final base=Directory('../proof_compat_8215/fixtures').absolute;
  final root=Directory(jsonDecode(await File('${base.path}/historical-store-location.json').readAsString())['path']);
  expect(root.resolveSymbolicLinksSync().startsWith('${base.resolveSymbolicLinksSync()}${Platform.pathSeparator}historical-store-'),true);
  final raw=jsonDecode(await File('${root.path}/snapshot-fixture.json').readAsString()) as List;
  return (root,[for(final r in raw)deserializeSerialFile(r,ShareCandidate.fromJson(Map<String,dynamic>.from(r['share'])))]);
}
ShareFile changed(ShareFile f,{String? id,String? name,String? parent,String? share,int? size,DateTime? modified,bool? owned})=>
  ShareFile(share:share==null?f.share:ShareCandidate(shareId:share,name:'changed'),id:id??f.id,
    parentId:parent??f.parentId,name:name??f.name,size:size??f.size,modified:modified??f.modified,
    accountOwned:owned??f.accountOwned,path:f.path,duration:f.duration);
Future<Set<String>> known(ProofPlayback service,Iterable<ShareFile> files)async=>
  {for(final f in files)if(await manualVideoKnown(service,f))f.identity.id};
void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(()=>SharedPreferences.setMockInitialValues({}));
  test('8213 real writer disk records are read compatibly without rewriting or probing',()async{
    final (root,files)=await historicalFixture();final prefs=await SharedPreferences.getInstance();
    final disk=ResourceDiscoveryStorage(directory:()async=>root),watch=MovieWatchStateStore(prefs);
    final service=ProofPlayback(prefs,watch,QuarkShareResolver(),disk);
    final before=<String,String>{};
    for(final f in files.where((f)=>f.name.endsWith('.mp3'))) {
      final record=await disk.read(manualVideoKey(f));expect(record,isNotNull);expect(record!['modified'],isNull);
      expect(f.modified,isNotNull);before[f.id]=jsonEncode(record);
      expect(manualVideoProofMatches(record,f),false,reason:'Legacy identity needs its exact storage key');
      expect(await manualVideoKnown(service,f),true);
      expect(jsonEncode(await disk.read(manualVideoKey(f))),before[f.id]);
    }
    expect(service.starts,0);service.dispose();watch.dispose();
  });
  test('legacy proof refuses changed fid share parent name size, insufficient identity and nonvideo entries',()async{
    final (root,files)=await historicalFixture();final prefs=await SharedPreferences.getInstance();
    final disk=ResourceDiscoveryStorage(directory:()async=>root),watch=MovieWatchStateStore(prefs);
    final service=ProofPlayback(prefs,watch,QuarkShareResolver(),disk),f=files[4];
    final record=await disk.read(manualVideoKey(f));
    for(final other in [changed(f,id:'new-fid'),changed(f,share:'otherShare'),changed(f,parent:'new-parent'),
      changed(f,name:'renamed.mp3'),changed(f,size:f.size+1),changed(f,owned:true),changed(f,name:'05.zip')]) {
      expect(await manualVideoKnown(service,other),false);
      expect(manualVideoProofMatches(record,other,loadedKey:manualVideoKey(f)),false);
    }
    for(final key in ['size','name','parent','container']){
      final weak={...record!}..remove(key);
      expect(manualVideoProofMatches(weak,f,loadedKey:manualVideoKey(f)),false);
    }
    for(final bad in [ {...record!,'schema':99}, {...record,'container':'ZIP'},
      {...record,'modified':'bad date'}, {...record,'modified':DateTime(2000).toIso8601String()},
      {'verifiedPlayback':true,'seedFile':f.identity.id}]) {
      expect(manualVideoProofMatches(bad,f,loadedKey:manualVideoKey(f)),false);
    }
    final missingOptional={...record}..remove('modified');
    expect(manualVideoProofMatches(missingOptional,f,loadedKey:manualVideoKey(f)),true);
    service.dispose();watch.dispose();
  });
  test('persisted schema2 uses directory metadata, embeds identity and refuses known timestamp conflict',()async{
    final (root,files)=await historicalFixture();final f=files[4];
    final temp=await Directory('../proof_compat_8215/fixtures').createTemp('schema2-');
    final disk=ResourceDiscoveryStorage(directory:()async=>temp);
    final fresh=ShareFile(share:f.share,id:f.id,parentId:f.parentId,name:f.name,size:f.size);
    await writeManualVideoProof(disk,f,fresh,'MP4');
    final record=await ResourceDiscoveryStorage(directory:()async=>temp).read(manualVideoKey(f));
    expect(record!['modified'],f.modified!.toIso8601String());expect(record['identity'],f.identity.id);
    expect(manualVideoProofMatches(record,f),true);
    for(final other in [changed(f,id:'other'),changed(f,share:'another'),changed(f,size:f.size+1),
      changed(f,parent:'other'),changed(f,name:'other.mp3'),changed(f,modified:DateTime(2000))])
      expect(manualVideoProofMatches(record,other),false);
    expect(()=>manualProofFile(f,changed(f,modified:DateTime(2000))),throwsA(anything));
    final owned=changed(f,owned:true);
    await expectLater(writeManualVideoProof(disk,owned,owned,'MKV'),throwsA(anything));
    await writeManualVideoProof(disk,owned,owned,'MKV',accountScope:'account-A');
    final accountProof=await disk.read(manualVideoKey(owned));
    expect(manualVideoProofMatches(accountProof,owned,accountScope:'account-A'),true);
    expect(manualVideoProofMatches(accountProof,owned,accountScope:'account-B'),false);
    expect(manualVideoProofMatches(accountProof,owned),false);
    expect(root.existsSync(),true);
  });
  test('disk proofs drive mixed 8 then 10 projection, A B A, manual reload and old progress identity',()async{
    final (root,files)=await historicalFixture();final prefs=await SharedPreferences.getInstance();
    final disk=ResourceDiscoveryStorage(directory:()async=>root),watch=MovieWatchStateStore(prefs);
    final service=ProofPlayback(prefs,watch,QuarkShareResolver(),disk),store=EpisodeBindingStore(prefs,profile:'dad');
    final a=EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:files.first.share,directoryFid:files.first.parentId,
      directoryPath:'/PC test series',confirmed:true,active:true,snapshot:[for(final f in files.take(8))EpisodeSnapshotFile(f)]);
    final b=EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:files.first.share,directoryFid:'other',directoryPath:'/other',confirmed:true);
    await store.save(show.key,[a,b]);
    SerialContentController create()=>SerialContentController(show,store,manualStore:ManualEpisodeStore(disk,profile:'dad'),
      search:(_,__)async=>[],read:(_,fid,__,___)async=>SerialDirectoryListing(fid==a.directoryFid?files:[]));
    final c=create();await c.loadManual();
    final p1=SerialProgressContext.forFile(profile:'dad',content:show,file:files.first,binding:c.current);
    final p2=SerialProgressContext.forFile(profile:'dad',content:show,file:files[1],binding:c.current);
    final p3=SerialProgressContext.forFile(profile:'dad',content:show,file:files[2],binding:c.current);
    await watch.applySerialReceipt(p1,completed:true,resourceId:files.first.identity.id);
    await watch.recordSerial(p2,positionMs:199000,durationMs:1000000,resourceId:files[1].identity.id);
    await watch.markSerial(p3,false);final revision=watch.serialRevision(p3);
    var projection=c.projection(c.current!,verifiedVideos:await known(service,files));
    expect(projection.units,hasLength(8));
    await c.refresh(automatic:true);await c.activate(c.bindings.last);await c.activate(c.bindings.first);await c.confirmCurrent();
    await c.assignEpisodes([ManualEpisodeAssignment(contentKey:show.key,kind:'tv',episode:8,file:files[7],extensionRescue:true)]);
    c.dispose();final restarted=create();await restarted.loadManual();
    projection=restarted.projection(restarted.current!,verifiedVideos:await known(service,files));
    expect(projection.units.expand((u)=>u.resources).map((r)=>r.file.name),files.map((f)=>f.name));
    expect(projection.units.expand((u)=>u.resources).map((r)=>r.file.identity.id).toSet(),hasLength(10));
    expect(restarted.manualAssignments.values.single.file.identity.id,files[7].identity.id);
    expect(MovieWatchStateStore(prefs).isSerialWatched(p1),true);
    expect(watch.getSerial(p2)!.positionMs,199000);expect(watch.serialRevision(p3),revision);
    await watch.applySerialReceipt(p3,completed:true,resourceId:files[2].identity.id,expectedRevision:0);
    expect(watch.isSerialWatched(p3),false);expect(watch.getSerial(p2)!.positionMs,199000);
    expect(service.starts,0);restarted.dispose();service.dispose();watch.dispose();
  });
}
