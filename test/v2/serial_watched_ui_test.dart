import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'manual_episode_assignment_test.dart' show Memory;
import 'v244_episodic_test.dart' show show,binding,file;

void main(){
 testWidgets('watched tick, manual correction and remote focus survive persistence',(tester)async{
  SharedPreferences.setMockInitialValues({});
  final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad'),watch=MovieWatchStateStore(prefs);
  final b=binding(confirmed:true,active:true,files:[file('S01E08.mkv',id:'8')]);await store.save(show.key,[b]);
  final model=SerialContentController(show,store,search:(_,__)async=>[],read:(_,__,___,____)async=>throw StateError('No automatic network'));
  final unit=model.projection(model.current!).units.single;
  final progress=SerialProgressContext.forFile(profile:'dad',content:show,file:unit.resources.first.file,binding:model.current,unit:unit);
  await tester.pumpWidget(ChangeNotifierProvider.value(value:watch,child:MaterialApp(home:SerialContentPage(content:show,controller:model,startController:false))));
  await tester.pumpAndSettle();
  final tile=find.byKey(ValueKey('unit:${model.current!.identity}:${unit.key}'));
  final focus=tester.widget<TvTile>(tile).focusNode!;
  focus.requestFocus();await tester.pump();
  await watch.applySerialReceipt(progress,completed:true,resourceId:'8');await tester.pumpAndSettle();
  expect(find.descendant(of:tile,matching:find.textContaining('✓')),findsOneWidget);
  await tester.longPress(tile);await tester.pumpAndSettle();expect(find.text('取消已看'),findsOneWidget);
  await tester.tap(find.text('取消已看'));await tester.pumpAndSettle();
  expect(watch.isSerialWatched(progress),false);expect(focus.hasFocus,true);
  expect(MovieWatchStateStore(prefs).serialRevision(progress),1);
  await tester.pumpWidget(const SizedBox());model.dispose();watch.dispose();
 });
 testWidgets('unstructured video offers explicit episode confirmation and watched correction',(tester)async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad'),watch=MovieWatchStateStore(prefs);
  final b=binding(confirmed:true,active:true,files:[file('01.mkv',id:'1',path:'/测试剧集/01.mkv')]);await store.save(show.key,[b]);
  final previous=SerialProgressContext.forFile(profile:'dad',content:show,file:b.snapshot.first.file,binding:b);
  final oldLease=await watch.beginSerialPlayback(previous);
  await watch.recordSerial(previous,positionMs:199000,durationMs:1000000,resourceId:b.snapshot.first.file.identity.id,expectedProgramRevision:oldLease);
  final model=SerialContentController(show,store,manualStore:ManualEpisodeStore(Memory(),profile:'dad'),search:(_,__)async=>[],read:(_,__,___,____)async=>throw StateError('No network'));
  await tester.pumpWidget(ChangeNotifierProvider.value(value:watch,child:MaterialApp(home:Scaffold(body:SerialContentPage(content:show,controller:model,embedded:true,startController:false,playFile:(_)async{})))));
  await tester.pumpAndSettle();
  await tester.longPress(find.byKey(ValueKey('unit:${model.current!.identity}:${model.projection(model.current!).units.single.key}')));await tester.pumpAndSettle();
  expect(find.text('确认集号并标记已看'),findsOneWidget);await tester.tap(find.text('确认集号并标记已看'));await tester.pumpAndSettle();
  expect(find.text('目标季：未指定（不推断第1季）'),findsOneWidget);
  await tester.tap(find.text('保存 1 个指定'));await tester.pumpAndSettle();
  final unit=model.projection(model.current!).units.single,progress=SerialProgressContext.forFile(profile:'dad',content:show,file:b.snapshot.first.file,binding:model.current,unit:model.projection(model.current!).units.single,assignment:model.manualAssignments.values.single);
  expect(progress.logical,true);expect(watch.isSerialWatched(progress),true);expect(MovieWatchStateStore(prefs).isSerialWatched(progress),true);
  expect(watch.serialProgram('dad',show.key)!.lastEpisodeKey,progress.key);expect(watch.getSerial(previous)!.positionMs,199000);
  await watch.recordSerial(previous,positionMs:250000,durationMs:1000000,resourceId:'old',expectedRevision:0,expectedProgramRevision:oldLease);
  expect(watch.serialProgram('dad',show.key)!.lastEpisodeKey,progress.key);expect(watch.getSerial(previous)!.positionMs,199000);
  final tile=find.byKey(ValueKey('unit:${model.current!.identity}:${unit.key}'));
  expect(find.descendant(of:tile,matching:find.textContaining('✓')),findsOneWidget);
  await tester.longPress(tile);await tester.pumpAndSettle();expect(find.text('取消已看'),findsOneWidget);
  await tester.tap(find.text('取消已看'));await tester.pumpAndSettle();expect(watch.isSerialWatched(progress),false);
  await tester.pumpWidget(const SizedBox());model.dispose();watch.dispose();
 });

}
