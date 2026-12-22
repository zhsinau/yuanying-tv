import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/serial_candidate_ranking.dart';
import 'manual_episode_assignment_test.dart' show Memory;
import 'v244_episodic_test.dart' show show,share;

final directoryFixture=jsonDecode(File('test/fixtures/mixed_format_directory_20261014.json').readAsStringSync()) as Map;
ShareFile episode(int n) {
  final row=(directoryFixture['files'] as List)[n-1] as Map;
  return ShareFile(share:share,id:row['fidHash'],parentId:directoryFixture['directoryFidHash'],
    name:row['name'],path:'/整整日上/${row['name']}',size:row['size'],
    duration:(row['duration'] as num).toDouble(),directory:false);
}
EpisodeSourceBinding source(int count)=>EpisodeSourceBinding(contentKey:show.key,kind:'tv',
  share:share,directoryFid:'plain',directoryPath:'/测试剧集',confirmed:true,active:true,
  snapshot:[for(var n=1;n<=count;n++)EpisodeSnapshotFile(episode(n))],lastRefresh:DateTime(2026,10,13));
final proofs={for(var n=5;n<=8;n++)episode(n).identity.id};
Future<SerialContentController> controller(EpisodeSourceBinding b) async {
  final store=EpisodeBindingStore(await SharedPreferences.getInstance(),profile:'dad');
  await store.save(show.key,[b]);
  return SerialContentController(show,store,search:(_,__)async=>[],
    read:(_,__,___,____)async=>SerialDirectoryListing(b.snapshot.map((r)=>r.file).toList()));
}
void main(){
  setUp(()=>SharedPreferences.setMockInitialValues({}));
  test('seasonless ordinary folder includes native and individually proven videos together',()async{
    final c=await controller(source(8));
    final p=c.projection(c.current!,verifiedVideos:proofs);
    expect(p.units.expand((u)=>u.resources).map((r)=>r.file.name),
      [for(var n=1;n<=8;n++)episode(n).name]);
    c.dispose();
  });
  test('complete refresh adds 09 and 10, source A B A and restart preserve all identities and progress',()async{
    final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad');
    final a=source(8),b=EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:share,
      directoryFid:'other',directoryPath:'/其他片源',confirmed:true);
    await store.save(show.key,[a,b]);
    var count=8;
    final c=SerialContentController(show,store,search:(_,__)async=>[],read:(_,fid,__,___)async=>
      SerialDirectoryListing(fid=='plain'?[for(var n=1;n<=count;n++)episode(n)]:[]));
    final watch=MovieWatchStateStore(prefs);
    final contexts=[for(final row in c.current!.snapshot)SerialProgressContext.forFile(
      profile:'dad',content:show,file:row.file,binding:c.current)];
    for(var i=0;i<8;i++)await watch.applySerialReceipt(contexts[i],positionMs:i==7?199000:950000,
      durationMs:1000000,resourceId:episode(i+1).identity.id,expectedRevision:0);
    final before=contexts.map((p)=>watch.getSerial(p)?.toJson()).toList();
    count=10;await c.refresh(automatic:true);
    void check(SerialContentController model){
      final p=model.projection(model.current!,verifiedVideos:proofs);
      expect(p.units.expand((u)=>u.resources).map((r)=>r.file.identity.id),
        [for(var n=1;n<=10;n++)episode(n).identity.id]);
      for(var i=0;i<8;i++){
        final row=model.current!.snapshot.firstWhere((r)=>r.file.id==episode(i+1).id);
        final unit=p.units.firstWhere((u)=>u.resources.any((r)=>r.file.id==row.file.id));
        final context=SerialProgressContext.forFile(profile:'dad',content:show,file:row.file,binding:model.current,unit:unit);
        expect(context.key,contexts[i].key);expect(watch.getSerial(context)?.toJson(),before[i]);
      }
    }
    check(c);await c.activate(c.bindings.firstWhere((r)=>r.directoryFid=='other'));
    await c.activate(c.bindings.firstWhere((r)=>r.directoryFid=='plain'));await c.confirmCurrent();check(c);
    c.dispose();
    final restored=SerialContentController(show,EpisodeBindingStore(prefs,profile:'dad'),
      search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]));
    check(restored);expect(MovieWatchStateStore(prefs).isSerialWatched(contexts.first),true);
    restored.dispose();watch.dispose();
  });
  test('manual assignment survives persistent reload without duplicate native or proven rows',()async{
    final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad');
    final manual=ManualEpisodeStore(Memory(),profile:'dad');
    await store.save(show.key,[source(10)]);
    SerialContentController create()=>SerialContentController(show,store,manualStore:manual,
      search:(_,__)async=>[],read:(_,__,___,____)async=>SerialDirectoryListing([for(var n=1;n<=10;n++)episode(n)]));
    final c=create();await c.assignEpisodes([ManualEpisodeAssignment(contentKey:show.key,kind:'tv',episode:5,file:episode(5),extensionRescue:true)]);
    for(final model in [c,create()]){
      await model.loadManual();final p=model.projection(model.current!,verifiedVideos:proofs);
      final ids=p.units.expand((u)=>u.resources).map((r)=>r.file.identity.id).toList();
      expect(ids,hasLength(10));expect(ids.toSet(),hasLength(10));
      expect(p.units.singleWhere((u)=>u.locator.episodes.contains(5)).resources.single.file.id,episode(5).id);
      model.dispose();
    }
  });
  test('unverified mp3 and prohibited entries stay raw even with stray proof ids; ranking never mutates projection',()async{
    final c=await controller(source(10));final b=c.current!;
    for(final name in ['11.zip','12.txt','13.jpg'])b.snapshot.add(EpisodeSnapshotFile(ShareFile(
      share:share,id:name,parentId:'plain',name:name,path:'/测试剧集/$name',size:5,duration:0,directory:false)));
    var p=c.projection(b);
    expect(p.units.expand((u)=>u.resources).map((r)=>r.file.id),[for(final n in [1,2,3,4,9,10])episode(n).id]);
    expect(p.raw.where((r)=>r.file.name.endsWith('.mp3')),hasLength(4));
    p=c.projection(b,verifiedVideos:{...proofs,'quark:serial:11.zip','quark:serial:12.txt','quark:serial:13.jpg'});
    expect(p.units.expand((u)=>u.resources),hasLength(10));expect(p.raw,hasLength(3));
    final ids=p.units.expand((u)=>u.resources).map((r)=>r.file.identity.id).toList();
    orderSerialCandidates([b],evidence:SerialCandidateEvidence(provenVideos:proofs));
    expect(c.projection(b,verifiedVideos:proofs).units.expand((u)=>u.resources).map((r)=>r.file.identity.id),ids);
    c.dispose();
  });
  test('duplicate directory rows collapse by exact fid, never by name or extension',()async{
    final c=await controller(source(10));final b=c.current!;
    b.snapshot.addAll([EpisodeSnapshotFile(episode(1)),EpisodeSnapshotFile(episode(5))]);
    final p=c.projection(b,verifiedVideos:proofs);
    expect(p.units.expand((u)=>u.resources).map((r)=>r.file.identity.id).toSet(),hasLength(10));
    expect(p.units,hasLength(10));expect(p.raw,isEmpty);c.dispose();
  });
}



