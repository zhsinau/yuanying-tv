import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_candidate_ranking.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/widgets/navigation_row.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'v244_episodic_test.dart' show show,file,binding;

EpisodeSourceBinding candidate(String id,int count,{int bytes=1000000000,String extension='mp4',int season=1,bool complete=true}) {
  final b=binding(files:[for(var n=1;n<=count;n++)file('S${season.toString().padLeft(2,'0')}E${n.toString().padLeft(2,'0')}.$extension',id:'$id-$n',size:bytes)]);
  return EpisodeSourceBinding(contentKey:b.contentKey,kind:'tv',share:b.share,directoryFid:id,directoryPath:b.directoryPath,snapshot:b.snapshot,complete:complete);
}
Future<SerialContentController> model({List<EpisodeSourceBinding> initial=const [],required Future<List<EpisodeSourceBinding>> Function() search,Future<SerialDirectoryListing> Function(String)? read}) async {
  final store=EpisodeBindingStore(await SharedPreferences.getInstance(),profile:'dad');await store.save(show.key,initial);
  return SerialContentController(show,store,search:(_,__)=>search(),read:(_,fid,__,___)=>read?.call(fid) ?? Future.value(const SerialDirectoryListing([])));
}
void main(){
  setUp(()=>SharedPreferences.setMockInitialValues({}));
  for(final grouped in [false,true]) testWidgets('raw episode auto watched tick ${grouped?'with':'without'} manual grouping and correction persist',(tester) async {
    final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs);
    final b=binding(confirmed:true,active:true,files:[file('01.mp4',id:'1',path:'/Show/01.mp4'),file('02.mp4',id:'2',path:'/Show/02.mp4')]);
    final c=await model(initial:[b],search:()async=>[]);
    if(grouped){final one=ManualEpisodeAssignment(contentKey:show.key,kind:'tv',episode:1,file:b.snapshot.first.file);c.manualAssignments[one.key]=one;}
    final progress=SerialProgressContext.forFile(profile:'dad',content:show,file:b.snapshot[1].file,binding:c.current);
    expect(progress.logical,false);
    await tester.pumpWidget(ChangeNotifierProvider.value(value:watch,child:MaterialApp(home:Scaffold(body:SerialContentPage(content:show,controller:c,embedded:true,startController:false,playFile:(_)async{})))));
    await tester.pumpAndSettle();
    await watch.applySerialReceipt(progress,positionMs:749999,durationMs:1000000,resourceId:'2',expectedRevision:0);await tester.pumpAndSettle();expect(find.textContaining('✓'),findsNothing);
    await watch.applySerialReceipt(progress,positionMs:750000,durationMs:1000000,resourceId:'2',expectedRevision:0);await tester.pumpAndSettle();expect(find.textContaining('02 ✓'),findsOneWidget);
    expect(MovieWatchStateStore(prefs).isSerialWatched(progress),true);
    final replacement=SerialProgressContext.forFile(profile:'dad',content:show,file:file('02.mp4',id:'different',path:'/Show/02.mp4'),binding:b);
    expect(watch.isSerialWatched(replacement),false);
    await tester.longPress(find.textContaining('02 ✓'));await tester.pumpAndSettle();await tester.tap(find.text('取消已看'));await tester.pumpAndSettle();
    expect(watch.isSerialWatched(progress),false);
    await watch.applySerialReceipt(progress,completed:true,resourceId:'2',expectedRevision:0);await tester.pumpAndSettle();expect(watch.isSerialWatched(progress),false);
    await watch.applySerialReceipt(progress,completed:true,resourceId:'2',expectedRevision:watch.serialRevision(progress));await tester.pumpAndSettle();expect(find.textContaining('02 ✓'),findsOneWidget);
    await tester.pumpWidget(const SizedBox());c.dispose();watch.dispose();
  });
  test('tiered ranking: coverage beats a few huge files, comparable coverage uses median, no ZIP counts',(){
    final few=candidate('few',4,bytes:8000000000),full=candidate('full',8),zip=candidate('zip',40,extension:'zip');
    expect(orderSerialCandidates([zip,few,full]).map((r)=>r.binding.directoryFid),['full','few','zip']);
    final longer=candidate('longer',30,bytes:20000000),shorter=candidate('shorter',15,bytes:1500000000);
    expect(orderSerialCandidates([shorter,longer]).first.binding.directoryFid,'longer');
    final outlier=candidate('outlier',8,bytes:20000000);outlier.snapshot[0]=EpisodeSnapshotFile(file('S01E01.mp4',id:'giant',size:60000000000));
    expect(orderSerialCandidates([outlier,full]).first.binding.directoryFid,'full');
    expect(rankSerialCandidate(zip,const SerialCandidateEvidence()).coverage,0);
  });
  test('unproven mp3, extras, duplicates, gaps, multi-season and unknown quality stay conservative',(){
    final mp3=candidate('mp3',8,extension:'mp3');expect(rankSerialCandidate(mp3,const SerialCandidateEvidence()).form,0);
    final proof=SerialCandidateEvidence(provenVideos:{mp3.snapshot.first.file.identity.id});expect(rankSerialCandidate(mp3,proof).coverage,1);
    final season=candidate('multi',4);season.snapshot.addAll(candidate('otherseason',4,season:2).snapshot);
    season.snapshot.add(season.snapshot.first);season.snapshot.add(EpisodeSnapshotFile(file('trailer.mp4',id:'extra')));
    expect(rankSerialCandidate(season,const SerialCandidateEvidence()).coverage,4);
    final gap=candidate('gap',4);gap.snapshot.removeAt(1);
    expect(rankSerialCandidate(gap,const SerialCandidateEvidence()).coherence,1);
    final unknownA=candidate('a',4,bytes:0),unknownB=candidate('b',4,bytes:0);
    expect(orderSerialCandidates([unknownB,unknownA]).first.binding.directoryFid,'b');
    expect(rankSerialCandidate(candidate('partial',8,complete:false),const SerialCandidateEvidence()).recommendable,false);
  });
  test('recommendation belongs to unselected search batch; binding including unavailable prevents replacing; explicit release enables again',() async {
    final good=candidate('good',8),less=candidate('less',4);
    final c=await model(search:()async=>[less,good],read:(_)async=>SerialDirectoryListing(good.snapshot.map((r)=>r.file).toList()));
    await c.discover();expect(c.candidates.first.identity,good.identity);expect(c.recommendedIdentity,good.identity);expect(c.current,isNull);
    await c.view(good);expect(good.confirmed,false);await c.confirmCurrent();expect(c.hasSelection,true);expect(c.recommendedIdentity,isNull);
    good.snapshot=[for(final r in good.snapshot) EpisodeSnapshotFile(r.file,available:false)];c.showSources();await c.discover();expect(c.recommendedIdentity,isNull);expect(good.active,true);
    await c.releaseSelection();expect(c.hasSelection,false);expect(good.confirmed,true);await c.discover();expect(c.recommendedIdentity,less.identity);
    expect(c.current,isNull);c.dispose();
  });
  test('search completes once; active navigation freezes order and late cancelled response cannot add recommendation',() async {
    final pending=Completer<List<EpisodeSourceBinding>>(),a=candidate('a',4),b=candidate('b',8);
    final c=await model(initial:[a,b],search:()=>pending.future);final task=c.discover();c.freezeCandidateOrder();pending.complete([a,b]);await task;
    expect(c.candidates.first.identity,a.identity);expect(c.recommendedIdentity,b.identity);c.dispose();
    final cancelled=Completer<List<EpisodeSourceBinding>>(),other=await model(search:()=>cancelled.future);
    final job=other.discover();other.showSources();cancelled.complete([b]);await job;expect(other.bindings,isEmpty);expect(other.recommendedIdentity,isNull);other.dispose();
  });
  test('repeat first-selection search uses fresh coverage, released confirmed source gets preview without replacing its binding snapshot',() async {
    final stale=candidate('same',15),fresh=candidate('same',30);
    final c=await model(initial:[stale],search:()async=>[fresh]);
    await c.discover();expect(c.candidates.single.snapshot,hasLength(30));expect(c.recommendedIdentity,fresh.identity);c.dispose();
    final confirmed=candidate('historic',15)..confirmed=true..active=true;
    final updated=candidate('historic',30),other=await model(initial:[confirmed],search:()async=>[updated]);
    await other.releaseSelection();await other.discover();
    expect(other.bindings.single.snapshot,hasLength(15));expect(other.bindings.single.confirmed,true);expect(other.bindings.single.active,false);
    expect(other.candidateDisplay(other.candidates.single).snapshot,hasLength(30));expect(other.recommendedIdentity,updated.identity);
    other.dispose();
  });
  test('active directory BACK returns real parents then search; loading/late response cannot reopen folder',() async {
    final b=candidate('root',4)..confirmed=true..active=true;
    final pending=Completer<SerialDirectoryListing>();
    final c=await model(initial:[b],search:()async=>[],read:(fid)=>fid=='child'?pending.future:Future.value(const SerialDirectoryListing([])));
    c.showSources();await c.view(c.bindings.first);c.raw=true;
    final task=c.openDirectory(b.share,'child','/child',push:true);
    expect(c.back(),true);expect(c.current!.directoryFid,'root');expect(c.raw,true);
    expect(c.back(),true);expect(c.current,isNull);expect(c.back(),false);
    pending.complete(SerialDirectoryListing([file('late.mp4')]));await task;
    expect(c.current,isNull);expect(c.loading,false);expect(c.error,isNull);c.dispose();
  });
  test('rapid BACK unwinds three pending levels and out-of-order completions stay cancelled',() async {
    final root=candidate('root',4),pending=<String,Completer<SerialDirectoryListing>>{
      'child':Completer(),'grand':Completer(),'deep':Completer()};
    final c=await model(initial:[root],search:()async=>[],read:(fid)=>pending[fid]?.future ?? Future.value(const SerialDirectoryListing([])));
    await c.view(c.bindings.first);
    final child=c.openDirectory(root.share,'child','/child',push:true);
    final grand=c.openDirectory(root.share,'grand','/child/grand',push:true);
    final deep=c.openDirectory(root.share,'deep','/child/grand/deep',push:true);
    for(final parent in ['grand','child','root']) {expect(c.back(),true);expect(c.current!.directoryFid,parent);}
    expect(c.back(),true);expect(c.current,isNull);expect(c.back(),false);
    for(final fid in ['grand','deep','child']) pending[fid]!.complete(SerialDirectoryListing([file('late-$fid.mp4')]));
    await Future.wait([child,grand,deep]);expect(c.current,isNull);expect(c.loading,false);expect(c.error,isNull);c.dispose();
  });
  test('full proven mixed-extension coverage beats partial videos; unknown archive-only candidates are not recommended',(){
    final mixed=candidate('mixed',30,extension:'mp3'),partial=candidate('partial',15);
    final proof=SerialCandidateEvidence(provenVideos:mixed.snapshot.map((r)=>r.file.identity.id).toSet());
    expect(orderSerialCandidates([partial,mixed],evidence:proof).first.binding.directoryFid,'mixed');
    final zip=candidate('zip',30,extension:'zip');
    expect(orderSerialCandidates([zip]).single.recommendable,false);
    final partialList=candidate('uncertain',30,complete:false);expect(orderSerialCandidates([partialList]).single.recommendable,false);
  });
  test('local proof eligibility covers nonstandard video extensions without probing archives or artwork',(){
    for(final extension in ['mp3','f4v','bin']) {
      final b=candidate(extension,3,extension:extension);
      expect(b.snapshot.every((r)=>candidateNeedsLocalVideoProof(r.file)),true);
      expect(rankSerialCandidate(b,SerialCandidateEvidence(provenVideos:b.snapshot.map((r)=>r.file.identity.id).toSet())).coverage,3);
      expect(rankSerialCandidate(b,const SerialCandidateEvidence()).form,0);
    }
    for(final extension in ['zip','rar','7z','srt','jpg','mp4']) expect(candidateNeedsLocalVideoProof(file('01.$extension')),false);
  });
  test('same basenames in different seasonal folders do not collapse or sum seasons',(){
    final b=candidate('seasons',0),share=b.share;
    b.snapshot=[for(var season=1;season<=2;season++) for(var episode=1;episode<=3;episode++)
      EpisodeSnapshotFile(ShareFile(share:share,id:'$season-$episode',parentId:'season-$season',name:'0$episode.mp4',path:'/Show/Season $season/0$episode.mp4',size:1000000000))];
    final rank=rankSerialCandidate(b,const SerialCandidateEvidence());
    expect(rank.form,2);expect(rank.coverage,3);expect(rank.binding.snapshot,hasLength(6));
  });
  test('Chinese unseasoned 30 episodes beat 15 episodes with three versions each, without a 12 episode ceiling',(){
    EpisodeSourceBinding chinese(String id,int count,int versions) {
      final b=candidate(id,0);
      b.snapshot=[for(var n=1;n<=count;n++) for(var v=1;v<=versions;v++)
        EpisodeSnapshotFile(file('第$n集.version$v.mp4',id:'$id-$n-$v',path:'/中文剧/第$n集.version$v.mp4'))];
      return b;
    }
    final longer=chinese('longer',30,1),shorter=chinese('shorter',15,3);
    expect(rankSerialCandidate(longer,const SerialCandidateEvidence()).coverage,30);
    expect(rankSerialCandidate(shorter,const SerialCandidateEvidence()).coverage,15);
    expect(orderSerialCandidates([shorter,longer]).first.binding.directoryFid,'longer');
  });
  testWidgets('bound search has no recommendation and never replaces the current binding',(tester) async {
    final selected=candidate('selected',8)..confirmed=true..active=true;
    final c=await model(initial:[selected],search:()async=>[candidate('more',30)]);c.selectResourceTab('history');c.showSources();
    await tester.pumpWidget(MaterialApp(home:SerialContentPage(content:show,controller:c,startController:false,autoDiscover:true)));
    await tester.pumpAndSettle();c.selectResourceTab('history');await tester.pumpAndSettle();expect(find.text('推荐'),findsNothing);expect(c.bindings.where((b)=>b.active).single.directoryFid,'selected');
    expect(find.textContaining('当前片源'),findsOneWidget);await tester.pumpWidget(const SizedBox());c.dispose();
  });
  testWidgets('resource browser BACK restores source focus, overlay consumes first, top level alone exits',(tester) async {
    final root=candidate('root',0);root.snapshot=[EpisodeSnapshotFile(file('Child',id:'child',directory:true))];
    final c=await model(initial:[root],search:()async=>[],read:(fid)async=>fid=='root'?SerialDirectoryListing(root.snapshot.map((r)=>r.file).toList()):SerialDirectoryListing([file('Grandchild',id:'grand',directory:true)]));
    c.selectResourceTab('history');c.showSources();
    await tester.pumpWidget(MaterialApp(home:Builder(builder:(context)=>TextButton(onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>SerialContentPage(content:show,controller:c,startController:false))),child:const Text('详情页')))));
    await tester.tap(find.text('详情页'));await tester.pumpAndSettle();
    final source=find.byKey(ValueKey(root.identity));tester.widget<TvTile>(source).focusNode!.requestFocus();await tester.pump();await tester.sendKeyEvent(LogicalKeyboardKey.enter);await tester.pumpAndSettle();
    final child=find.byKey(ValueKey('raw:${root.snapshot.first.file.identity.id}'));tester.widget<TvTile>(child).focusNode!.requestFocus();await tester.pump();await tester.sendKeyEvent(LogicalKeyboardKey.enter);await tester.pumpAndSettle();
    final ctx=tester.element(find.byType(SerialContentPage));unawaited(showDialog(context:ctx,builder:(_)=>const AlertDialog(title:Text('覆盖层'))));await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();await tester.pumpAndSettle();expect(c.current!.directoryFid,'child');
    await tester.binding.handlePopRoute();await tester.pumpAndSettle();expect(c.current!.directoryFid,'root');expect(tester.widget<TvTile>(child).focusNode!.hasFocus,true);
    await tester.binding.handlePopRoute();await tester.pumpAndSettle();expect(c.current,isNull);expect(tester.widget<TvTile>(source).focusNode!.hasFocus,true);
    await tester.binding.handlePopRoute();await tester.pumpAndSettle();expect(find.byType(SerialContentPage),findsNothing);
    await tester.pumpWidget(const SizedBox());c.dispose();
  });
  testWidgets('unselected TV detail hides dead play button, opens existing full resource page without auto bind',(tester) async {
    var calls=0;final c=await model(search:()async{calls++;return [candidate('choice',8)];}),primary=FocusNode();
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:SerialContentPage(content:show,controller:c,primaryFocus:primary,embedded:true,detailPresentation:true,startController:false,playFile:(_)async{}))));
    await tester.pumpAndSettle();expect(find.text('立即播放'),findsNothing);expect(find.text('查找资源'),findsOneWidget);expect(calls,0);
    primary.requestFocus();await tester.pumpAndSettle();expect(primary.hasFocus,true);
    expect(tester.widget<TvTile>(find.ancestor(of:find.text('查找资源'),matching:find.byType(TvTile))).focusNode,primary);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);await tester.pumpAndSettle();expect(calls,1);expect(find.byType(Scaffold),findsOneWidget);expect(find.text('推荐'),findsOneWidget);expect(c.current,isNull);
    await tester.pumpWidget(const SizedBox());c.dispose();primary.dispose();
  });
}
