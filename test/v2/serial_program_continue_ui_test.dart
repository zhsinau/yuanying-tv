import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'serial_program_continue_test.dart' show subject;
import 'v244_episodic_test.dart' show file;

void main(){
 testWidgets('completed episode points at next without auto playing; restart resolves same saved binding',(tester)async{
  SharedPreferences.setMockInitialValues({});
  final prefs=await SharedPreferences.getInstance(),item=subject(total:12),store=EpisodeBindingStore(prefs,profile:'dad');
  final files=[file('S01E03.mkv',id:'3'),file('S01E04.mkv',id:'4')];
  final b=EpisodeSourceBinding(contentKey:item.key,kind:'tv',share:files.first.share,directoryFid:'season',directoryPath:'/Season 1',confirmed:true,userConfirmed:true,active:true,snapshot:files.map((f)=>EpisodeSnapshotFile(f)).toList());
  await store.save(item.key,[b]);
  final unit=EpisodeProjection.fromBinding(b).units.first;
  final c3=SerialProgressContext.forFile(profile:'dad',content:item,file:files.first,binding:b,unit:unit);
  await MovieWatchStateStore(prefs).applySerialReceipt(c3,completed:true,resourceId:'3');
  final watch=MovieWatchStateStore(prefs),model=SerialContentController(item,store,search:(_,__)async=>[],read:(_,__,___,____)async=>throw StateError('No network'));
  String? played;
  await tester.pumpWidget(ChangeNotifierProvider.value(value:watch,child:MaterialApp(home:Scaffold(body:SerialContentPage(content:item,controller:model,embedded:true,detailPresentation:true,startController:false,playFile:(f)async{played=f.id;})))));
  await tester.pumpAndSettle();expect(played,isNull);expect(find.text('第4集'),findsOneWidget);
  await tester.tap(find.text('第4集'));await tester.pumpAndSettle();expect(played,'4');
  expect(model.current!.identity,b.identity);expect(model.current!.snapshot.map((r)=>r.file.id),['3','4']);
  await tester.pumpWidget(const SizedBox());model.dispose();watch.dispose();
 });
 testWidgets('raw same-resource checkpoint resumes episode2, never first file',(tester)async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),item=subject(total:12),store=EpisodeBindingStore(prefs,profile:'dad');
  final files=[file('01.mkv',id:'1'),file('02.mkv',id:'2')];
  final b=EpisodeSourceBinding(contentKey:item.key,kind:'tv',share:files.first.share,directoryFid:'folder',directoryPath:'',confirmed:true,userConfirmed:true,active:true,snapshot:files.map((f)=>EpisodeSnapshotFile(f)).toList());
  await store.save(item.key,[b]);
  final c2=SerialProgressContext.forFile(profile:'dad',content:item,file:files[1],binding:b);
  expect(c2.logical,false);
  await MovieWatchStateStore(prefs).recordSerial(c2,positionMs:199000,durationMs:1000000,resourceId:files[1].identity.id);
  final watch=MovieWatchStateStore(prefs),model=SerialContentController(item,store,search:(_,__)async=>[],read:(_,__,___,____)async=>throw StateError('No network'));
  String? played;
  await tester.pumpWidget(ChangeNotifierProvider.value(value:watch,child:MaterialApp(home:Scaffold(body:SerialContentPage(content:item,controller:model,embedded:true,detailPresentation:true,startController:false,playFile:(f)async{played=f.id;})))));
  await tester.pumpAndSettle();expect(find.text('继续观看'),findsOneWidget);
  await tester.tap(find.text('继续观看'));await tester.pumpAndSettle();expect(played,'2');
  expect(watch.getSerial(c2)!.positionMs,199000);
  await tester.pumpWidget(const SizedBox());model.dispose();watch.dispose();
 });

}
