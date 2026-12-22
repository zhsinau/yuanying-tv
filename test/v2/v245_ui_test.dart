import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/candidate_directory_display.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'package:flauncher/widgets/launcher_search_keyboard.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/widgets/episode_display_label.dart';
import 'v244_episodic_test.dart' as f;

EpisodeSourceBinding directory(String id,List<ShareFile> files,{String share='serial',bool complete=true})=>EpisodeSourceBinding(contentKey:f.show.key,kind:'tv',share:ShareCandidate(shareId:share,name:'测试剧集'),directoryFid:id,directoryPath:'same name',snapshot:[for(final file in files)EpisodeSnapshotFile(file)],complete:complete);
ShareFile child(String id)=>f.file('same name',id:id,directory:true);
void main(){
 setUp(()=>SharedPreferences.setMockInitialValues({}));
 test('TV display labels ignore season and extension while preserving unknown titles',(){
  final examples=<String,String>{'01.mkv':'01','001.mp4':'01','47.mp4':'47','Friends.S06E07.1080p.mkv':'07','Friends S6EP7.mp4':'07','Friends - Season 6 - Episode 12.mkv':'12','第08集.mp4':'08','Episode 07.mkv':'07','E13.mp4':'13','01.mp3':'01','未识别的文件.mkv':'未识别的文件'};
  examples.forEach((filename,label)=>expect(tvEpisodeDisplayLabel(filename),label,reason:filename));
  expect(tvEpisodeDisplayLabel('unknown.mkv',episodes:[7]),'07');
  expect(tvEpisodeDisplayLabel('unknown.mkv',episodes:[1,2]),'01–02');
 });
 test('TV labels do not invent episodes from years resolution or codec numbers',(){
  for(final stem in ['2026','1080p','2160p','HEVC.H265','Movie.2026.1080p','Season 6','F1','K-19','AV1']){
    expect(tvEpisodeDisplayLabel('$stem.mkv'),stem,reason:stem);
  }
 });

 test('display collapses proven root child leaf navigation and preserves bindings',(){
  final a=directory('0',[child('a')]),b=directory('a',[child('b')]),c=directory('b',[f.file('S01E01.mp4')]);
  final original=[a,b,c];expect(compactDirectoryCandidates(original),[c]);expect(original,hasLength(3));
 });
 test('same title different share or fid and resource-bearing parents remain',(){
  final a=directory('0',[child('a'),f.file('S01E02.mp4')]),b=directory('a',[f.file('S01E01.mp4')]),other=directory('a',[f.file('S01E01.mp4')],share:'other'),different=directory('b',[f.file('S01E01.mp4')]);
  expect(compactDirectoryCandidates([a,b,other,different]),hasLength(4));
 });
 test('incomplete missing child extracted and confirmed entry never guessed away',(){
  final a=directory('0',[child('a')],complete:false),b=directory('a',[f.file('S01E01.mp4')]);
  expect(compactDirectoryCandidates([a,b]),hasLength(2));
  a.complete=true;a.confirmed=true;expect(compactDirectoryCandidates([a,b]),hasLength(2));
  expect(compactDirectoryCandidates([directory('0',[child('unknown')]),b]),hasLength(2));
 });
 testWidgets('47 compact episodes row column navigation and first BACK returns to remembered action',(tester)async{
  final library=FocusNode(),above=FocusNode();var exits=0;
  final binding=f.binding(files:[for(var i=1;i<=47;i++)f.file('S01E${i.toString().padLeft(2,'0')}.mp4')]);binding.confirmed=true;binding.active=true;
  final store=EpisodeBindingStore(await SharedPreferences.getInstance());await store.save(f.show.key,[binding]);
  final c=SerialContentController(f.show,store,search:(_,__)async=>[],read:(_,__,___,____)async=>SerialDirectoryListing(binding.snapshot.map((r)=>r.file).toList()));
  await tester.pumpWidget(MaterialApp(home:Scaffold(body:SerialContentPage(content:f.show,embedded:true,detailPresentation:true,controller:c,startController:false,playFile:(_)async{},libraryFocus:library,aboveFocus:above,onLibrarySearch:(){},onBack:()=>exits++,secondaryActions:SizedBox(height:30,child:TvTile(focusNode:above,onPressed:(){},child:const Text('不感兴趣')))))));
  await tester.pumpAndSettle();library.requestFocus();await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);await tester.pump();expect(above.hasFocus,true);
  library.requestFocus();await tester.pump();await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);await tester.pumpAndSettle();
  expect(FocusManager.instance.primaryFocus!.debugLabel,contains(binding.identity));
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);await tester.pump();
  final second=FocusManager.instance.primaryFocus;
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);await tester.pump();expect(FocusManager.instance.primaryFocus, isNot(second));
  await tester.binding.handlePopRoute();await tester.pumpAndSettle();library.requestFocus();await tester.pump();expect(exits,0);
  expect(find.text('第1集'),findsNothing);expect(find.text('47'),findsOneWidget);
  await tester.pumpWidget(const SizedBox());c.dispose();library.dispose();above.dispose();
 });
 testWidgets('bare numbers without season display numbers without changing identity and BACK restores action',(tester)async{
  final library=FocusNode();
  final b=f.binding(files:[for(var i=1;i<=47;i++)f.file('${i.toString().padLeft(2,'0')}.mkv',path:'/raw/${i.toString().padLeft(2,'0')}.mkv')]);b.confirmed=true;b.active=true;
  final store=EpisodeBindingStore(await SharedPreferences.getInstance());await store.save(f.show.key,[b]);
  final c=SerialContentController(f.show,store,search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]));
  await tester.pumpWidget(MaterialApp(home:Scaffold(body:SerialContentPage(content:f.show,embedded:true,detailPresentation:true,controller:c,startController:false,playFile:(_)async{},libraryFocus:library,onLibrarySearch:(){}))));
  await tester.pumpAndSettle();expect(find.text('01.mkv'),findsNothing);expect(find.text('01'),findsOneWidget);expect(b.snapshot.first.file.name,'01.mkv');expect(b.snapshot.first.file.path,'/raw/01.mkv');
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);await tester.pump();
  expect(FocusManager.instance.primaryFocus!.debugLabel,startsWith('Serial unit:'));
  final firstRow=FocusManager.instance.primaryFocus;await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);await tester.pump();expect(FocusManager.instance.primaryFocus!.debugLabel,startsWith('Serial unit:'));expect(FocusManager.instance.primaryFocus,isNot(firstRow));
  // The page opens on the play action (not 片库查找); BACK returns to it.
  await tester.binding.handlePopRoute();await tester.pumpAndSettle();expect(FocusManager.instance.primaryFocus!.debugLabel,'Serial detail-play');
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);await tester.pump();expect(FocusManager.instance.primaryFocus!.debugLabel,'Serial more');
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);await tester.pump();expect(library.hasFocus,true);
  await tester.pumpWidget(const SizedBox());c.dispose();library.dispose();
 });
 for(final kind in ['tv','variety']) {
  for(final raw in [false,true]){
   testWidgets('$kind management ${raw ? "raw list" : "grid"} returns UP to action row and header',(t)async{
    final b=f.binding(kind:kind,files:[for(var i=1;i<=30;i++)f.file(raw?'$i.zip':kind=='tv'?'S01E${i.toString().padLeft(2,'0')}.mp4':'202610${i.toString().padLeft(2,'0')}.mp4')]);
    final store=EpisodeBindingStore(await SharedPreferences.getInstance());
    final c=SerialContentController(f.show,store,search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]));c.current=b;c.raw=raw;
    await t.pumpWidget(MaterialApp(home:SerialContentPage(content:f.show,controller:c,startController:false,playFile:(_)async{})));await t.pumpAndSettle();
    TvTile action(String k)=>t.widget<TvTile>(find.byKey(ValueKey('serial-action:$k')));
    action('tab-live').focusNode!.requestFocus();await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);await t.pumpAndSettle();
    final management=FocusManager.instance.primaryFocus!;
    expect(management.debugLabel,startsWith('Serial '));expect(management, isNot(action('tab-live').focusNode));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);await t.pumpAndSettle();expect(FocusManager.instance.primaryFocus!.debugLabel,startsWith('Serial tab-'));
    action('raw').focusNode!.requestFocus();await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);await t.pump();expect(action('transfer-selected').focusNode!.hasFocus,true);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);await t.pump();expect(action('raw').focusNode!.hasFocus,true);
    FocusNode? from;
    bool inFiles()=>FocusManager.instance.primaryFocus!.debugLabel?.startsWith(raw?'Serial raw:':'Serial unit:')==true;
    for(var n=0;n<5&&!inFiles();n++){from=FocusManager.instance.primaryFocus;await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);await t.pumpAndSettle();}
    expect(inFiles(),true);final first=FocusManager.instance.primaryFocus;
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);await t.pumpAndSettle();expect(FocusManager.instance.primaryFocus,isNot(first));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);await t.pumpAndSettle();expect(FocusManager.instance.primaryFocus,first);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);await t.pump();expect(FocusManager.instance.primaryFocus,from);
    expect(t.takeException(),isNull);await t.pumpWidget(const SizedBox());c.dispose();
   });
  }
  testWidgets('$kind long raw list scrolls back upward with its focus',(t)async{
   final b=f.binding(kind:kind,files:[for(var i=1;i<=40;i++)f.file('$i.zip')]);
   final c=SerialContentController(f.show,EpisodeBindingStore(await SharedPreferences.getInstance()),search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]));c.current=b;c.raw=true;
   await t.pumpWidget(MaterialApp(home:SerialContentPage(content:f.show,controller:c,startController:false,playFile:(_)async{})));await t.pumpAndSettle();
   final firstFinder=find.byKey(ValueKey('raw:${b.snapshot.first.file.identity.id}'));
   final focus=t.widget<TvTile>(firstFinder).focusNode!;focus.requestFocus();await t.pumpAndSettle();
   for(var i=0;i<30;i++){await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);await t.pumpAndSettle();}
   final scroll=t.state<ScrollableState>(find.byType(Scrollable).last);expect(scroll.position.pixels,greaterThan(500));
   for(var i=0;i<30;i++){await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);await t.pumpAndSettle();}
   expect(focus.hasFocus,true);final rect=t.getRect(firstFinder);expect(rect.top,greaterThanOrEqualTo(0));expect(rect.bottom,lessThanOrEqualTo(600));expect(scroll.position.pixels,lessThan(100));
   await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);await t.pump();expect(FocusManager.instance.primaryFocus!.debugLabel,startsWith('Serial '));expect(focus.hasFocus,false);
   expect(t.takeException(),isNull);await t.pumpWidget(const SizedBox());c.dispose();
  });
 }
 testWidgets('full resource input reuses keyboard delete submit and staged BACK',(tester)async{
  String? result;
  await tester.pumpWidget(MaterialApp(home:Builder(builder:(context)=>TextButton(onPressed:()async{result=await Navigator.push<String>(context,MaterialPageRoute(builder:(_)=>const ResourceSearchInput(fullPage:true,suggestionEnabled:false)));},child:const Text('open')))));
  await tester.tap(find.text('open'));await tester.pumpAndSettle();expect(find.byType(Dialog),findsNothing);
  await tester.tap(find.byKey(const ValueKey('search-key-0')));await tester.pump();
  await tester.tap(find.byKey(const ValueKey('search-key-1')));await tester.pump();
  await tester.tap(find.byKey(const ValueKey('search-key-37')));await tester.pump();expect(find.text('a'),findsOneWidget);
  await tester.binding.handlePopRoute();await tester.pumpAndSettle();expect(find.byKey(const ValueKey('search-key-0')),findsNothing);expect(find.text('搜索'),findsOneWidget);
  await tester.tap(find.text('搜索'));await tester.pumpAndSettle();expect(result,'a');
 });
}

