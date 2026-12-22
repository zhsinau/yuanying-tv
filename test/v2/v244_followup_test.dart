import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'v244_episodic_test.dart' as f;
import 'search_chain_test.dart' as chain;

void main(){
 setUp(()=>SharedPreferences.setMockInitialValues({}));
 test('manual full collection publishes first immediately and waits for late source; legacy ends early',() async {
  final slow=chain.DelayedProvider('late',const Duration(milliseconds:120));
  final search=SearchProviderChain([chain.FakeProvider('first',[chain.resource('first')]),slow],
    stagger:const Duration(milliseconds:60),settleAfterFirst:const Duration(milliseconds:10));
  final visible=<String>[];
  final result=search.collect(const SearchQuery('show'),exhaustive:true,enough:1,onAccepted:(r)=>visible.add(r.candidate.shareId),accept:(_,__)async=>true);
  await Future<void>.delayed(const Duration(milliseconds:40));
  expect(visible,['first']);
  expect((await result).length,2);expect(visible,['first','late']);expect(slow.calls,1);
  final legacySlow=chain.DelayedProvider('late',const Duration(milliseconds:120));
  final legacy=SearchProviderChain([chain.FakeProvider('first',[chain.resource('first')]),legacySlow],stagger:const Duration(milliseconds:60));
  expect(await legacy.collect(const SearchQuery('show'),enough:1,accept:(_,__)async=>true),hasLength(1));
  expect(legacySlow.calls,0);
 });
 test('manual total cap48 and explicit leave cancellation ignores late result',()async{
  final s=SearchProviderChain([chain.FakeProvider('many',[for(var i=0;i<100;i++)chain.resource('r$i')]),chain.FakeProvider('other',[for(var i=0;i<100;i++)chain.resource('q$i')])],stagger:Duration.zero);
  expect(await s.collect(const SearchQuery('x'),exhaustive:true,accept:(_,__)async=>true),hasLength(48));
  final t=Cancellation();var append=0;
  final slow=chain.DelayedProvider('late',const Duration(seconds:1));
  final work=SearchProviderChain([slow]).collect(const SearchQuery('x'),exhaustive:true,cancellation:t,onAccepted:(_)=>append++,accept:(_,__)async=>true);
  final check=expectLater(work,throwsA(isA<PlaybackFailure>()));await Future<void>.delayed(Duration.zero);t.cancel();await check;
  expect(append,0);expect(slow.active?.cancelled,true);
 });
 test('manual failure is not zero-resource; healthy source still contributes',()async{
  final s=SearchProviderChain([chain.FakeProvider('failed',null),chain.FakeProvider('good',[chain.resource('good')])],stagger:Duration.zero);
  expect(await s.collect(const SearchQuery('x'),exhaustive:true,accept:(_,__)async=>true),hasLength(1));
  await expectLater(SearchProviderChain([chain.FakeProvider('bad',null)]).collect(const SearchQuery('x'),exhaustive:true,accept:(_,__)async=>true),throwsA(isA<PlaybackFailure>()));
 });
 test('extraction batch persists exact ownership origins and same-name different file/task identity',()async{
  const a=ShareCandidate(shareId:'source',name:'show');
  ResourceProvenance origin(String task)=>ResourceProvenance(movieKey:f.show.key,movieYear:'2026',shareId:'source',sourceTitle:'show',movieParent:'/show',originalArchiveFid:task,savedArchiveFid:'saved$task',saveTaskId:'save$task',unarchiveTaskId:task,scopeFid:'scope$task',generatedFid:'dir$task');
  ShareFile video(String id)=>ShareFile(share:a,id:id,parentId:'dir$id',name:'S01E13.mp4',size:1000000000,accountOwned:true,provenance:origin(id));
  final zip=f.file('a.zip');
  final saved=extractionBinding(f.show,[SerialExtractionResult(zip,[video('a'),video('b')])],'account')!;
  expect(saved.snapshot,hasLength(2));expect(saved.confirmed,false);
  final store=EpisodeBindingStore(await SharedPreferences.getInstance());await store.save(f.show.key,[saved]);
  final loaded=store.load(f.show.key).single;
  expect(loaded.identity,saved.identity);expect(loaded.sourceArchives.single.id,zip.id);
  expect(loaded.snapshot.every((r)=>r.file.accountOwned),true);
  expect(loaded.snapshot.last.file.provenance!.unarchiveTaskId,'b');
  expect(loaded.snapshot.map((r)=>r.file.identity.id).toSet(),hasLength(2));
  store.confirm([loaded],loaded,user:true);
  loaded.refresh(const SerialDirectoryListing([]));
  expect(loaded.userConfirmed,true);expect(loaded.snapshot.every((r)=>!r.available),true);
  expect(loaded.sourceArchives,hasLength(1));
 });
 test('progressive candidates persist without replacing active binding; cancelled callbacks ignored',()async{
  final store=EpisodeBindingStore(await SharedPreferences.getInstance());
  final active=f.binding(confirmed:true,active:true,files:[f.file('S01E13.mp4')]);await store.save(f.show.key,[active]);
  late void Function(EpisodeSourceBinding) append;final done=Completer<List<EpisodeSourceBinding>>();
  final c=SerialContentController(f.show,store,read:(_,__,___,____)async=>const SerialDirectoryListing([]),search:(_,__)async=>[],progressiveSearch:(_,__,cb){append=cb;return done.future;});
  final work=c.discover();await Future<void>.delayed(Duration.zero);
  final newBinding=EpisodeSourceBinding(contentKey:f.show.key,kind:'tv',share:const ShareCandidate(shareId:'second',name:'show'),directoryFid:'0',directoryPath:'');
  append(newBinding);expect(c.bindings,hasLength(2));expect(c.current!.active,true);
  c.showSources();append(EpisodeSourceBinding(contentKey:f.show.key,kind:'tv',share:const ShareCandidate(shareId:'late',name:'show'),directoryFid:'0',directoryPath:''));
  done.complete([]);await work;expect(c.bindings,hasLength(2));c.dispose();
 });
 testWidgets('bottom actions same row default library focus survives selector refresh', (tester) async {
  final store=EpisodeBindingStore(await SharedPreferences.getInstance());
  await store.save(f.show.key,[f.binding(confirmed:true,active:true,files:[f.file('S01E13.mp4')])]);
  final c=SerialContentController(f.show,store,search:(_,__)async=>[],read:(_,__,___,____)async=>SerialDirectoryListing([f.file('S01E13.mp4')]));
  final focus=FocusNode();var library=0,back=0;
  await tester.pumpWidget(MaterialApp(home:Scaffold(body:SizedBox(height:250,child:SerialContentPage(content:f.show,embedded:true,controller:c,playFile:(_)async{},onLibrarySearch:()=>library++,libraryFocus:focus,onBack:()=>back++)))));
  await tester.pumpAndSettle();expect(focus.hasFocus,true);
  final a=tester.getCenter(find.text('片库查找')),b=tester.getCenter(find.text('寻找 / 选择资源')),d=tester.getCenter(find.text('返回'));
  expect(a.dy,b.dy);expect(b.dy,d.dy);expect(a.dx,lessThan(b.dx));expect(b.dx,lessThan(d.dx));
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);await tester.pump();
  final primary=FocusManager.instance.primaryFocus;await c.refresh();await tester.pumpAndSettle();expect(FocusManager.instance.primaryFocus,primary);
  await tester.tap(find.text('片库查找'));expect(library,1);await tester.tap(find.text('返回'));expect(back,1);
  await tester.pumpWidget(const SizedBox());c.dispose();focus.dispose();
 });
 testWidgets('ZIP action widths left edges spacing match and BACK leaves file unchanged',(tester)async{
  final c=SerialContentController(f.show,EpisodeBindingStore(await SharedPreferences.getInstance()),search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]));
  final zip=f.file('a.zip');c.current=f.binding(files:[zip]);c.raw=true;
  await tester.pumpWidget(MaterialApp(home:SerialContentPage(content:f.show,controller:c,startController:false,playFile:(_)async{})));
  await tester.pumpAndSettle();final tile=tester.widget<TvTile>(find.byKey(ValueKey('raw:${zip.identity.id}')));
  tile.focusNode!.requestFocus();await tester.pump();await tester.sendKeyDownEvent(LogicalKeyboardKey.select);await tester.pump(const Duration(milliseconds:600));await tester.sendKeyUpEvent(LogicalKeyboardKey.select);await tester.pumpAndSettle();
  final buttons=find.descendant(of:find.byType(Dialog),matching:find.byType(TvTile));expect(buttons,findsNWidgets(6));
  final rects=[for(var i=0;i<6;i++)tester.getRect(buttons.at(i))];
  for(final r in rects){expect(r.left,rects.first.left);expect(r.width,rects.first.width);}
  expect(rects[1].top-rects[0].bottom,rects[2].top-rects[1].bottom);
  await tester.binding.handlePopRoute();await tester.pumpAndSettle();expect(c.current!.snapshot.single.file.id,zip.id);
  await tester.pumpWidget(const SizedBox());c.dispose();
 });
}
