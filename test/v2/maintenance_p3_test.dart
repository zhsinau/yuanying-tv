import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/manual_video_proof.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'proof_writer_pipeline_test.dart' show ProofPlayback;
import 'recall_session_test.dart' show TestQuark;
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import '../support/serial_content_8216.dart' as frozen;
import 'v244_episodic_test.dart' show show,file,binding;
class Counting extends SerialContentController {
 int count=0,micros=0;
 Counting(EpisodeBindingStore store):super(show,store,search:(_,__)async=>[],read:(_,__,___,____)async=>throw StateError('No IO'));
 @override EpisodeProjection projection(EpisodeSourceBinding b,{Set<String> verifiedVideos=const {},Set<String> directoryMp3Candidates=const {}}) {
  count++;final clock=Stopwatch()..start();try{return super.projection(b,verifiedVideos:verifiedVideos,directoryMp3Candidates:directoryMp3Candidates);}finally{micros+=clock.elapsedMicroseconds;}
 }
}
class ProofMemory extends ResourceDiscoveryStorage {
 final rows=<String,Map<String,dynamic>>{};
 @override Future<Map<String,dynamic>?> read(String key)async=>rows[key];
 @override Future<Map<String,dynamic>?> readCritical(String key)async=>rows[key];
}
void main(){
 setUpAll(() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('ltv/playback'),
    (call)async=>call.method=='readQuarkCookies'?['__pus=PCperformance; Domain=.quark.cn; Path=/']:null);
 });

 testWidgets('47 late/unknown resume,12 control: same UI and fewer build projections; focus and fresh state',(tester)async{
  tester.view.physicalSize=const Size(1920,1080);tester.view.devicePixelRatio=1;
  addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
  final output=<Object?>[];
  for(final size in [12,47])for(final resume in ['none','last','unknown',if(size==47)'manual-proof']) {
   final texts=<List<String>>[],counts=<int>[],updates=<List<List<String>>>[];
   for(final reuse in [false,true]) {
    SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad');
    final b=binding(confirmed:true,active:true,files:[for(var i=1;i<=size;i++)file('${i.toString().padLeft(2,'0')}.${resume=='manual-proof' && [5,8].contains(i)?'mp3':'mkv'}',id:'$i',path:'/测试剧集/$i.mkv')]);
    await store.save(show.key,[b]);final watch=MovieWatchStateStore(prefs);
    if(resume!='none')await watch.recordSerial(SerialProgressContext.forFile(profile:'dad',content:show,file:resume=='last'?b.snapshot.last.file:file('unknown.mkv',id:'unknown'),binding:b),positionMs:199000,durationMs:2700000,resourceId:'last');
    final model=Counting(store);
    final proof=ProofMemory(),service=ProofPlayback(prefs,watch,TestQuark(),proof);
    if(resume=='manual-proof') {
      for(final row in b.snapshot.where((r)=>!r.file.isVideo)) {
        final f=row.file;
        proof.rows[manualVideoKey(f)]={'size':f.size,'name':f.name,'parent':f.parentId,'modified':null,'container':'MP4'};
      }
      final f=b.snapshot[7].file;
      final assignment=ManualEpisodeAssignment(contentKey:show.key,kind:'tv',episode:8,file:f,extensionRescue:true);
      model.manualAssignments={assignment.key:assignment};
    }

    await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:watch),ChangeNotifierProvider<PlaybackController>.value(value:service)],child:MaterialApp(home:Scaffold(body:reuse
     ? SerialContentPage(content:show,controller:model,embedded:true,startController:false,playFile:resume=='manual-proof'?null:(_)async{})
     : frozen.SerialContentPage(content:show,controller:model,embedded:true,startController:false,playFile:resume=='manual-proof'?null:(_)async{})))));
    model.notifyListeners();await tester.pumpAndSettle();
    texts.add(tester.widgetList<Text>(find.byType(Text)).map((t)=>t.data ?? '').toList());
    final samples=<Map<String,int>>[];
    for(var n=0;n<12;n++) {model.count=0;model.micros=0;model.notifyListeners();await tester.pumpAndSettle();if(n>=2)samples.add({'count':model.count,'projectionUs':model.micros});}
    counts.add(samples.first['count']!);output.add({'size':size,'resume':resume,'reuse':reuse,'samples':samples});
    final events=<List<String>>[];
    if(resume=='manual-proof') {
      final saved=Map<String,Map<String,dynamic>>.from(proof.rows);
      proof.rows.clear();model.notifyListeners();await tester.pumpAndSettle();
      events.add(tester.widgetList<Text>(find.byType(Text)).map((t)=>t.data ?? '').toList());
      proof.rows.addAll(saved);model.notifyListeners();await tester.pumpAndSettle();
      events.add(tester.widgetList<Text>(find.byType(Text)).map((t)=>t.data ?? '').toList());
      final assignment=ManualEpisodeAssignment(contentKey:show.key,kind:'tv',episode:9,file:b.snapshot[7].file,extensionRescue:true);
      model.manualAssignments={assignment.key:assignment};model.notifyListeners();await tester.pumpAndSettle();
      events.add(tester.widgetList<Text>(find.byType(Text)).map((t)=>t.data ?? '').toList());
    }
    updates.add(events);
    // State notification must see new data, with no cross-build snapshot.
    model.current!.snapshot.add(EpisodeSnapshotFile(file('${size+1}.mkv',id:'new',path:'/测试剧集/${size+1}.mkv')));model.notifyListeners();await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);await tester.pumpAndSettle();
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox());model.dispose();service.dispose();watch.dispose();
   }
   expect(texts[1],texts[0]);expect(updates[1],updates[0]);expect(counts[1],resume=='manual-proof'?lessThanOrEqualTo(2):1);expect(counts[0],greaterThan(counts[1]));
  }
  File('../p3-production-comparison.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert(output));
 });
}
