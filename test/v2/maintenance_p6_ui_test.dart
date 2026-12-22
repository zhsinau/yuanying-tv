import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/manual_resource_preference.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/widgets/movie_playback_actions.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'recall_session_test.dart' show TestQuark,TestSources,TestBytes,MemoryStorage;
const movie=ContentItem(id:'tmdb:1',isTv:false,title:'给阿嬷的情书',overview:'',date:'2026',providerIds:{'tmdb':'1'});
const share=ShareCandidate(shareId:'fixture',name:'给阿嬷的情书');
ShareFile video(String id)=>ShareFile(share:share,id:id,parentId:'folder',name:'给阿嬷的情书.2026.1080p.$id.mkv',size:10000000000,duration:7000);
const q=Qualification(100,100,'CONFIRMED','HQ-B',100,1080,20,[],[]);
class PreferenceQuark extends TestQuark {
 Completer<List<ShareFile>>? pending;bool unavailable=false;int listings=0;
 @override Future<String?> workspaceAccount() async=>'account';
 @override Future<List<ShareFile>> listResource(ShareFile file,Cancellation t)async {
  listings++;if(unavailable)throw const PlaybackFailure('TIMEOUT');
  return pending?.future ?? [video('A'),video('B')];
 }
}
class PreferencePlayback extends PlaybackController {
 final PreferenceQuark fake=PreferenceQuark();final TestBytes bytes=TestBytes();late MovieSession session;
 String? played;
 PreferencePlayback(super.preferences,super.watch) {
  session=MovieSession('preference',movie,fake,TestSources(),bytes,MemoryStorage())..loading=false;
  final f=video('B');session.defaultResource=VerifiedMovieResource(f,q,ResolvedMedia(file:f,upstream:Uri.https('example.invalid','/B'),headers:{},refresh:(_)=>throw StateError('unused')));
  session.resources.add(session.defaultResource!);
 }
 @override PreferenceQuark get quark=>fake;
 @override TestBytes get mediaReadiness=>bytes;
 @override MovieSession openMovie(ContentItem item)=>session;
 @override MovieSession openMovieIdle(ContentItem item)=>session;
 @override void leaveMovie(MovieSession s)=>s.dispose();
 @override Future<void> play(ShareFile f,{ContentItem? movie,String? profileId,ResolvedMedia? preparedMedia,dynamic serialProgress})async {
  played=f.id;
  await watch.record(profileId:profileId!,item:movie!,positionMs:399000,durationMs:7000000,resourceId:f.identity.id);
 }
}
Future<void> mount(WidgetTester tester,PreferencePlayback service,Personalization people)async {
 await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider<PlaybackController>.value(value:service),ChangeNotifierProvider.value(value:service.watch),ChangeNotifierProvider.value(value:people)],child:const MaterialApp(home:Scaffold(body:MoviePlaybackActions(movie:movie,detailPresentation:true)))));
 await tester.pump();await tester.pump(const Duration(milliseconds:100));
}
void main(){
 testWidgets('historical A restores asynchronously; unavailable A retains preference and defaults to B',(tester)async {
  await tester.runAsync(ContextQualifier.load);
  for(final unavailable in [false,true]) {
   SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),people=Personalization(prefs);
   await ManualResourcePreference(prefs).save('account',people.activeId,movie.key,video('A'));
   final service=PreferencePlayback(prefs,watch);service.fake.unavailable=unavailable;
   await mount(tester,service,people);
   await tester.tap(find.text('立即播放'));await tester.pump();await tester.pump(const Duration(milliseconds:10));
   expect(service.played,unavailable?'B':'A');expect(service.fake.listings,1);
   expect(ManualResourcePreference(prefs).read('account',people.activeId,movie.key)!.id,'A');
   await tester.pumpWidget(const SizedBox());service.dispose();people.dispose();watch.dispose();
  }
 });
 testWidgets('late A validation cannot override deliberate B and only successful manual play saves B',(tester)async {
  await tester.runAsync(ContextQualifier.load);
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),people=Personalization(prefs);
  await ManualResourcePreference(prefs).save('account',people.activeId,movie.key,video('A'));
  final service=PreferencePlayback(prefs,watch),late=Completer<List<ShareFile>>();service.fake.pending=late;
  await mount(tester,service,people);await tester.tap(find.text('更多资源'));await tester.pump();
  await tester.tap(find.textContaining('✓ ').first);await tester.pump();
  late.complete([video('A')]);await tester.pump();
  expect(ManualResourcePreference(prefs).read('account',people.activeId,movie.key)!.id,'A');expect(service.played,isNull);
  await tester.tap(find.text('立即播放'));await tester.pump();await tester.pump(const Duration(milliseconds:10));
  expect(service.played,'B');expect(ManualResourcePreference(prefs).read('account',people.activeId,movie.key)!.id,'B');
  await tester.pumpWidget(const SizedBox());service.dispose();people.dispose();watch.dispose();
 });
}

