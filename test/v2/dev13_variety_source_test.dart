import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/variety_catalogue.dart';
import 'package:flauncher/providers/variety_youtube.dart';
import 'package:flauncher/widgets/variety_catalogue.dart';
import 'smart_prepare_integration_test.dart' as f;
import 'final_resolver_test.dart' as m;

const work=ContentItem(id:'variety-fixture',title:'心动的信号第九季',date:'2026',overview:'',isTv:true,kind:'variety');
const video=VarietyVideo('BoD8E1LIgFM','心动的信号第九季 第1期','UC883KJNurPvauCdi_2DppXw',6000);
class Youtube extends VarietyYouTube {
 @override Future<List<VarietyVideo>> cached(ContentItem _)async=>[video];
 @override Future<List<VarietyVideo>> discover(ContentItem _,{bool force=false})async=>[video];
}
class Owner extends SmartPreparationService {
 int saves=0;
 Owner(super.service,super.target,super.store){
  final slot=video.episode.key;
  final c=SmartCandidate(source:'fixture',file:'fixture',slot:slot,label:'第1期.mkv',bytes:6000000000,state:EvidenceState.verified);
  choices[slot]=SmartChoice(c,[],false,'fixture');
 }
 @override Future<void> restore()async{}
 @override Future<void> discoverIfDue(Object owner,{bool requirePlan=false})async{}
 @override Future<void> prepare({String? slot})async{
  saves++;plan=SmartPreparationPlan(id:'fixture',account:'fixture-account',content:target.key,target:slot!);
  selectedMedia[slot]=f.Api.row('owned-fixture','scope','第1期.mkv');
 }
}
void main(){
 testWidgets('source dialog keeps a blocked Quark search and reflects its result', (tester) async {
  SharedPreferences.setMockInitialValues({});
  final prefs=await SharedPreferences.getInstance();
  final controller=f.Controller(prefs,MovieWatchStateStore(prefs),f.Api(),m.Memory());
  final owner=BlockedOwner(controller,work,EpisodeBindingStore(prefs));
  await tester.pumpWidget(MaterialApp(home:Scaffold(body:VarietyCatalogue(owner:owner,
    youtubeFactory:()=>Youtube(),play:(_)async{},details:(_)async{},moreResources:(){},library:(){}))));
  await tester.pump();
  await tester.pump();
  expect(owner.discovering,isTrue);
  expect(find.textContaining('节目目录可用'),findsOneWidget);
  await tester.longPress(find.text('第1期'));
  await tester.pumpAndSettle();
  expect(owner.discovering,isTrue);
  expect(find.text('夸克：搜索中'),findsOneWidget);
  await tester.pump(const Duration(seconds:181));
  expect(owner.discovering,isTrue);
  owner.result.complete();
  await tester.pumpAndSettle();
  expect(find.text('夸克：已发现，尚未准备'),findsOneWidget);
  await tester.pumpWidget(const SizedBox());
  controller.dispose();
 });
 for (final result in ['failed', 'empty', 'cancelled', 'leave']) {
  testWidgets('source dialog displays $result and releases work on departure', (tester) async {
   SharedPreferences.setMockInitialValues({});
   final prefs=await SharedPreferences.getInstance();
   final controller=f.Controller(prefs,MovieWatchStateStore(prefs),f.Api(),m.Memory());
   final owner=BlockedOwner(controller,work,EpisodeBindingStore(prefs))..outcome=result;
   await tester.pumpWidget(MaterialApp(home:Scaffold(body:VarietyCatalogue(owner:owner,
      youtubeFactory:()=>Youtube(),play:(_)async{},details:(_)async{},moreResources:(){},library:(){}))));
   await tester.pump();
   await tester.pump();
   await tester.longPress(find.text('第1期'));
   await tester.pumpAndSettle();
   expect(owner.discovering,isTrue);
   if (result == 'leave') {
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(owner.discovering,isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(owner.pageDiscovery.wasCancelled,isTrue);
   } else if (result == 'cancelled') {
    owner.pageDiscovery.cancel();
   }
   owner.result.complete();
   await tester.pumpAndSettle();
   if (result != 'leave') {
    final status = {'failed':'夸克：探查失败','empty':'夸克：本次尚未发现对应节目',
        'cancelled':'夸克：探查已取消'};
    expect(find.text(status[result]!),findsOneWidget);
    await tester.pumpWidget(const SizedBox());
   }
   controller.dispose();
  });
 }
 testWidgets('Quark choice survives page re-entry, reuses prepared media and can switch back to YouTube',(tester)async{
  tester.view.physicalSize=const Size(1920,1080);tester.view.devicePixelRatio=1;
  addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();
  final controller=f.Controller(prefs,MovieWatchStateStore(prefs),f.Api(),m.Memory());
  final owner=Owner(controller,work,EpisodeBindingStore(prefs));var plays=0,youtube=0;
  const channel=MethodChannel('ltv/content');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel,(call)async{youtube++;return 'opened';});
  Future<void> mount(int generation)async{
   await tester.pumpWidget(MaterialApp(home:Scaffold(body:VarietyCatalogue(key:ValueKey(generation),owner:owner,youtubeFactory:()=>Youtube(),
     play:(_)async{plays++;},details:(_)async{},moreResources:(){},library:(){}))));
   await tester.pumpAndSettle();
  }
  await mount(1);expect(owner.saves,0);
  await tester.longPress(find.text('第1期'));await tester.pumpAndSettle();
  await tester.tap(find.text('使用夸克备用（仅准备该项）'));await tester.pumpAndSettle();
  expect(owner.saves,1);expect(plays,1);
  await mount(2);await tester.tap(find.text('第1期'));await tester.pumpAndSettle();
  expect(owner.saves,1);expect(plays,2);expect(youtube,0);
  await tester.longPress(find.text('第1期'));await tester.pumpAndSettle();
  await tester.tap(find.text('使用YouTube来源'));await tester.pumpAndSettle();expect(youtube,1);
  await mount(3);await tester.tap(find.text('第1期'));await tester.pumpAndSettle();
  expect(youtube,2);expect(owner.saves,1);
  await tester.pumpWidget(const SizedBox());controller.dispose();controller.watch.dispose();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel,null);
 });
 test('programme parts retain independent logical identities',(){
  expect(VarietyEpisode.parse('第1期上').key,isNot(VarietyEpisode.parse('第1期下').key));
  expect(VarietyEpisode.parse('第1期陪看').key,isNot(VarietyEpisode.parse('第1期').key));
 });
}

class BlockedOwner extends Owner {
 final result=Completer<void>();
 String outcome='found';
 BlockedOwner(super.service,super.target,super.store){choices.clear();}
 @override Future<void> discover({Object? owner,int? prepareEpisode,String? prepareSlot}) async {
  final run=pageDiscovery.run((token) async {
   await result.future;
   if (token.cancelled) return;
   if (outcome == 'failed') {discoveryFailure='fixture failure';return;}
   discoveryComplete=true;
   if(outcome=='found') {
    final slot=video.episode.key;
    final c=SmartCandidate(source:'fixture',file:'fixture',slot:slot,label:'第1期.mkv',bytes:6000000000,state:EvidenceState.verified);
    choices[slot]=SmartChoice(c,[],false,'fixture');
    catalogueRevision++;
   }
  },owner:owner);
  notifyListeners();
  await run;
  notifyListeners();
 }
}