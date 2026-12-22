import 'package:flutter/services.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/widgets/for_you_page.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'v244_episodic_test.dart' show file;
import 'ui_restoration_test.dart' show OfflineFeeds,MemoryFeeds;
import 'serial_progress_test.dart' show ctx;
import 'serial_program_continue_test.dart' show subject;

class LocalEvidence extends ResourceDiscoveryStorage {
 final rows=<String,Map<String,dynamic>>{};
 @override Future<Map<String,dynamic>?> readCritical(String key) async=>rows[key];
 @override Future<void> write(String key,Map<String,dynamic> value) async {rows[key]=value;}
}
class LocalPlayback extends PlaybackController {
 final LocalEvidence evidence;
 LocalPlayback(super.preferences,super.watch,this.evidence);
 @override ResourceDiscoveryStorage get discoveryStorage=>evidence;
}
void main(){
 testWidgets('search-only series restores into home without catalogue, removal persists',(tester)async{
  SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'});final prefs=await SharedPreferences.getInstance();
  final item=subject(total:12);
  await MovieWatchStateStore(prefs).recordSerial(ctx(content:item,episode:3),positionMs:199000,durationMs:1000000,resourceId:'3');
  final watch=MovieWatchStateStore(prefs),people=Personalization(prefs),metadata=DiscoveryService();
  final hub=DiscoveryHub(prefs,douban:ContentFeed(OfflineFeeds(),storage:MemoryFeeds()),bilibili:ContentFeed(OfflineFeeds(),storage:MemoryFeeds()));
  await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:watch),ChangeNotifierProvider.value(value:people),ChangeNotifierProvider.value(value:metadata),ChangeNotifierProvider.value(value:hub)],
    child:MaterialApp(home:Scaffold(body:ForYouPage(focusHeader:(){},focusDock:(){},showSettings:(){})))));
  await tester.pumpAndSettle();expect(find.text('继续播放 (1)'),findsOneWidget);
  await tester.tap(find.text('继续播放 (1)'));await tester.pumpAndSettle();
  expect(find.text(item.title),findsWidgets);expect(hub.douban.items,isEmpty);
  expect(find.text('移除电视剧'),findsNothing);
  tester.state<ContentGridState>(find.byType(ContentGrid).last).focusContent();await tester.pump();
  await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);await tester.pump(const Duration(seconds:1));await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);await tester.pumpAndSettle();
  await tester.tap(find.text('移除'));await tester.pumpAndSettle();
  expect(find.text('继续播放 (0)'),findsOneWidget);expect(MovieWatchStateStore(prefs).isContinueHidden('dad',item),true);
  expect(watch.getSerial(ctx(content:item,episode:3))!.positionMs,199000);
  await tester.pumpWidget(const SizedBox());watch.dispose();people.dispose();hub.dispose();metadata.dispose();
 });
 testWidgets('home next episode uses persistent manual assignment, not filename inference',(tester)async{
  SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'});final prefs=await SharedPreferences.getInstance();
  final item=subject(total:12),watch=MovieWatchStateStore(prefs),people=Personalization(prefs),metadata=DiscoveryService();
  final files=[file('3.mkv',id:'3'),file('4.mkv',id:'4')];
  final b=EpisodeSourceBinding(contentKey:item.key,kind:'tv',share:files.first.share,directoryFid:'season',directoryPath:'',confirmed:true,userConfirmed:true,active:true,snapshot:files.map((f)=>EpisodeSnapshotFile(f)).toList());
  await EpisodeBindingStore(prefs,profile:'dad').save(item.key,[b]);
  final local=LocalEvidence(),playback=LocalPlayback(prefs,watch,local);
  await ManualEpisodeStore(local,profile:'dad').save(item.key,'tv',{
    '1:3':ManualEpisodeAssignment(contentKey:item.key,kind:'tv',season:1,episode:3,file:files[0]),
    '1:4':ManualEpisodeAssignment(contentKey:item.key,kind:'tv',season:1,episode:4,file:files[1]),
  });
  await watch.applySerialReceipt(ctx(content:item,episode:3,manual:true),completed:true,resourceId:'3');
  final hub=DiscoveryHub(prefs,douban:ContentFeed(OfflineFeeds(),storage:MemoryFeeds()),bilibili:ContentFeed(OfflineFeeds(),storage:MemoryFeeds()));
  await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:watch),ChangeNotifierProvider.value(value:people),ChangeNotifierProvider.value(value:metadata),ChangeNotifierProvider.value(value:hub),ChangeNotifierProvider<PlaybackController>.value(value:playback)],child:MaterialApp(home:Scaffold(body:ForYouPage(focusHeader:(){},focusDock:(){},showSettings:(){})))));
  await tester.pumpAndSettle();await tester.tap(find.text('继续播放 (1)'));await tester.pumpAndSettle();
  expect(find.text('第4集 · 待播放'),findsWidgets);expect(watch.serialPrograms('dad'),hasLength(1));expect(watch.getSerial(ctx(content:item,episode:4)),isNull);
  await tester.pumpWidget(const SizedBox());playback.dispose();watch.dispose();people.dispose();hub.dispose();metadata.dispose();
 });

}
