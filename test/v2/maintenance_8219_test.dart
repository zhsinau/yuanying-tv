import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/manual_resource_preference.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/widgets/movie_playback_actions.dart';
import 'package:flauncher/widgets/web_search_page.dart';
import 'package:flauncher/widgets/manual_archive_resources.dart';
import 'package:flauncher/playback/resource.dart';
import 'maintenance_p6_ui_test.dart' as f;

ContentItem item(String key,Map<String,String> ids)=>ContentItem(id:key,title:f.movie.title,isTv:false,overview:'',date:'2026',providerIds:ids);
Future<void> mount(WidgetTester t,f.PreferencePlayback s,Personalization p,ContentItem movie)async{
 await t.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider<PlaybackController>.value(value:s),ChangeNotifierProvider.value(value:s.watch),ChangeNotifierProvider.value(value:p)],
 child:MaterialApp(home:Scaffold(body:MoviePlaybackActions(movie:movie,detailPresentation:true)))));
 await t.pump();await t.pump(const Duration(milliseconds:100));
}
void main(){
 test('trusted aliases restore old exact key without migration; profile/account/conflicts isolate',()async{
  SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'});final p=await SharedPreferences.getInstance(),s=ManualResourcePreference(p);
  final old=item('douban:77',{'douban':'77'}),enriched=item('tmdb:1',{'tmdb':'1','douban':'77'});
  await s.save('account','dad',old.key,f.video('A'));
  final before={for(final k in p.getKeys())k:p.get(k)};
  expect(s.readForMovie('account','dad',enriched)!.id,'A');
  expect({for(final k in p.getKeys())k:p.get(k)},before);
  expect(s.readForMovie('other','dad',enriched),isNull);expect(s.readForMovie('account','mom',enriched),isNull);
  expect(s.readForMovie('account','dad',item('unrelated',{'tmdb':'9'})),isNull);
  await s.save('account','dad','tmdb:1',f.video('B'),movie:item('tmdb:1',{'tmdb':'1','douban':'88'}));
  expect(s.readForMovie('account','dad',enriched)!.id,'A');
 });
 test('successful new choice wins across aliases; metadata unknown legacy ambiguity declines',()async{
  SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'});final p=await SharedPreferences.getInstance(),s=ManualResourcePreference(p);
  final movie=item('tmdb:1',{'tmdb':'1','douban':'77'});
  await s.save('account','dad','douban:77',f.video('A'),movie:movie);
  await s.save('account','dad','tmdb:1',f.video('B'),movie:movie);
  expect(s.readForMovie('account','dad',item('douban:77',{'douban':'77'}))!.id,'B');
  for(final k in p.getKeys().toList()){
   final r=jsonDecode(p.getString(k)!);r.remove('selectedAt');await p.setString(k,jsonEncode(r));
  }
  expect(s.readForMovie('account','dad',movie),isNull);
 });
 test('trusted watch metadata can recover an opaque legacy key, title alone cannot',()async{
  SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'});final p=await SharedPreferences.getInstance(),s=ManualResourcePreference(p);
  final current=item('tmdb:1',{'tmdb':'1','douban':'77'}),old=item('opaque-key',{'douban':'77'});
  await s.save('account','dad',old.key,f.video('A'));
  expect(s.readForMovie('account','dad',current),isNull);
  expect(s.readForMovie('account','dad',current,historical:old)!.id,'A');
  expect(s.readForMovie('account','dad',current,historical:item(old.key,{'douban':'88'})),isNull);
 });
 testWidgets('alias entry restores A; completed movie skips preference verification and keeps history',(t)async{
  await t.runAsync(ContextQualifier.load);
  for(final done in [false,true]){
   SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'});final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),people=Personalization(p);
   final movie=item('tmdb:1',{'tmdb':'1','douban':'77'});
   await ManualResourcePreference(p).save('account',people.activeId,'douban:77',f.video('A'));
   if(done)await w.record(profileId:people.activeId,item:movie,positionMs:6650000,durationMs:7000000,resourceId:'old');
   final history=p.getString('movie-watch-v2'),service=f.PreferencePlayback(p,w);
   await mount(t,service,people,movie);
   expect(service.fake.listings,done?0:1);
   expect(p.getString('movie-watch-v2'),history);
   await t.tap(find.text('立即播放'));await t.pump();await t.pump(const Duration(milliseconds:20));
   expect(service.played,done?'B':'A');
   if(done){expect(w.getForMovie(people.activeId,movie)!.watched,true);expect(w.getForMovie(people.activeId,movie)!.completedAt,isNotNull);}
   expect(ManualResourcePreference(p).read('account',people.activeId,'douban:77')!.id,'A');
   await t.pumpWidget(const SizedBox());service.dispose();people.dispose();w.dispose();
  }
 });
 testWidgets('late validation cannot revive a completed movie preference',(t)async{
  await t.runAsync(ContextQualifier.load);
  SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'});final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),people=Personalization(p),service=f.PreferencePlayback(p,MovieWatchStateStore(p));
  // Use the service's authoritative watch store throughout.
  final watch=service.watch;
  await ManualResourcePreference(p).save('account',people.activeId,f.movie.key,f.video('A'));
  final pending=Completer<List<ShareFile>>();service.fake.pending=pending;
  await mount(t,service,people,f.movie);
  await watch.mark(people.activeId,f.movie,true);
  pending.complete([f.video('A')]);await t.pump();await t.pump(const Duration(milliseconds:20));
  await t.tap(find.text('立即播放'));await t.pump();expect(service.played,'B');
  await t.pumpWidget(const SizedBox());service.dispose();people.dispose();watch.dispose();w.dispose();
 });
 testWidgets('completed movie can manually choose B without clearing completion history',(t)async{
  await t.runAsync(ContextQualifier.load);
  SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'});final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),people=Personalization(p);
  await w.record(profileId:people.activeId,item:f.movie,positionMs:6650000,durationMs:7000000,resourceId:'old');
  final completed=w.getForMovie(people.activeId,f.movie)!.completedAt;
  await ManualResourcePreference(p).save('account',people.activeId,f.movie.key,f.video('A'));
  final s=f.PreferencePlayback(p,w);await mount(t,s,people,f.movie);
  await t.tap(find.text('更多资源'));await t.pump();await t.tap(find.textContaining('✓ ').first);await t.pump();
  await t.tap(find.text('立即播放'));await t.pump();await t.pump(const Duration(milliseconds:20));
  expect(s.played,'B');expect(w.isWatched(people.activeId,f.movie),true);
  expect(w.getForMovie(people.activeId,f.movie)!.completedAt,completed);
  expect(ManualResourcePreference(p).read('account',people.activeId,f.movie.key)!.id,'B');
  await t.pumpWidget(const SizedBox());s.dispose();people.dispose();w.dispose();
 });
 testWidgets('archive long-press offers transfer menu; cancel has no cloud or playback side effect',(t)async{
  for(final extension in ['zip','rar','7z']) {
  var lists=0;final archive=ShareFile(share:f.share,id:'zip',parentId:'root',name:'${f.movie.title}.$extension',size:1000000000,path:'/${f.movie.title}.$extension');
  final key=GlobalKey<WebSearchPageState>();
  await t.pumpWidget(MaterialApp(home:Scaffold(body:WebSearchPage(key:key,initialShare:f.share,archiveTarget:f.movie,
   focusHeader:(){},focusDock:(){},showSettings:(){},listDirectory:(_,__,___)async{lists++;return [archive];}))));
  await t.pumpAndSettle();expect(lists,1);
  key.currentState!.focusContent();await t.pump();
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(seconds:1));
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  expect(find.text('压缩包操作'),findsOneWidget);expect(find.text('转存并解压'),findsOneWidget);
  expect(find.text('疑似资源 · 需云解压'),findsNothing);
  await t.tap(find.text('返回'));await t.pumpAndSettle();expect(lists,1);
  expect(find.text('压缩包操作'),findsNothing);await t.pumpWidget(const SizedBox());
  }
 });
 testWidgets('menu requires explicit confirm; opening it alone does not grant consent',(t)async{
  bool? result;
  await t.pumpWidget(MaterialApp(home:Builder(builder:(c)=>TextButton(onPressed:()async{result=await showArchiveActionMenu(c);},child:const Text('menu')))));
  await t.tap(find.text('menu'));await t.pumpAndSettle();expect(result,isNull);
  await t.tap(find.text('转存并解压'));await t.pumpAndSettle();expect(result,true);
 });
 testWidgets('movie archive menu reuses original consent with real work context, no work before consent',(t)async{
  for(final extension in ['zip','rar','7z']) {
  await t.runAsync(ContextQualifier.load);
  SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'});final p=await SharedPreferences.getInstance(),w=MovieWatchStateStore(p),s=f.PreferencePlayback(p,w);
  final archive=ShareFile(share:f.share,id:'zip',parentId:'root',name:'${f.movie.title}.2026.$extension',size:1000000000,path:'/${f.movie.title}.2026.$extension');
  await t.pumpWidget(ChangeNotifierProvider<PlaybackController>.value(value:s,child:MaterialApp(home:Scaffold(body:WebSearchPage(
    initialShare:f.share,archiveTarget:f.movie,focusHeader:(){},focusDock:(){},showSettings:(){},listDirectory:(_,__,___)async=>[archive])))));
  await t.pumpAndSettle();await t.longPress(find.textContaining(archive.name));await t.pumpAndSettle();
  await t.tap(find.text('转存并解压'));await t.pumpAndSettle();
  expect(find.text('疑似资源 · 需云解压'),findsOneWidget);expect(find.text('在线解压'),findsOneWidget);
  expect(s.played,isNull);expect(s.fake.listings,0);
  await t.tap(find.text('返回').last);await t.pumpAndSettle();
  await t.pumpWidget(const SizedBox());s.dispose();w.dispose();
  }
 });
}
