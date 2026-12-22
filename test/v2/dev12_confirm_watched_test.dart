import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'manual_episode_assignment_test.dart' show Memory;
import 'v244_episodic_test.dart' show show,binding,file;

void main(){
 for(final fail in [false,true]){
  testWidgets('unstructured confirmation ${fail?'failed persistence':'cancel'} preserves old progress and identity',(t)async{
   SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),memory=Memory();
   final store=EpisodeBindingStore(prefs,profile:'dad'),watch=MovieWatchStateStore(prefs);
   final b=binding(confirmed:true,active:true,files:[file('01.mkv',id:'one',path:'/测试剧集/01.mkv')]);await store.save(show.key,[b]);
   final before=SerialProgressContext.forFile(profile:'dad',content:show,file:b.snapshot.first.file,binding:b);
   await watch.recordSerial(before,positionMs:199000,durationMs:1000000,resourceId:b.snapshot.first.file.identity.id);
   final snapshot={for(final k in prefs.getKeys())k:prefs.get(k)};
   final model=SerialContentController(show,store,manualStore:ManualEpisodeStore(memory,profile:'dad'),search:(_,__)async=>[],read:(_,__,___,____)async=>throw StateError('No network'));
   await t.pumpWidget(ChangeNotifierProvider.value(value:watch,child:MaterialApp(home:Scaffold(body:SerialContentPage(content:show,controller:model,embedded:true,startController:false,playFile:(_)async{})))));
   await t.pumpAndSettle();final unit=model.projection(model.current!).units.single;
   await t.longPress(find.byKey(ValueKey('unit:${model.current!.identity}:${unit.key}')));await t.pumpAndSettle();
   await t.tap(find.text('确认集号并标记已看'));await t.pumpAndSettle();
   if(fail){memory.fail=true;await t.tap(find.text('保存 1 个指定'));await t.pumpAndSettle();expect(find.text('保存失败，原指定保持不变，请重试'),findsOneWidget);}
   await t.binding.handlePopRoute();await t.pumpAndSettle();
   expect(model.manualAssignments,isEmpty);expect(memory.data,isEmpty);
   expect(watch.getSerial(before)!.positionMs,199000);expect(watch.isSerialWatched(before),false);
   expect({for(final k in prefs.getKeys())k:prefs.get(k)},snapshot);
   await t.pumpWidget(const SizedBox());model.dispose();watch.dispose();
  });
 }
}
