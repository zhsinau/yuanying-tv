import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'v244_episodic_test.dart' as serial;
import 'serial_progress_test.dart' show ctx;
import 'serial_program_continue_test.dart' show subject;

void main() {
 test('candidate -> compatible rollback -> candidate persisted envelope',() async {
  const stage=String.fromEnvironment('ROUNDTRIP_STAGE',defaultValue:'upgrade');
  final file=File(const String.fromEnvironment('ROUNDTRIP_FILE',defaultValue:'../serial_continue_evidence/compatibility-roundtrip.json'));
  SharedPreferences.setMockInitialValues(stage=='upgrade'?{}:Map<String,Object>.from(jsonDecode(file.readAsStringSync())));
  final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),item=subject(total:12);
  final c3=ctx(content:item,episode:3),c4=ctx(content:item,episode:4),c5=ctx(content:item,episode:5);
  if(stage=='upgrade') {
    final lease=await watch.beginSerialPlayback(c3);
    await watch.applySerialReceipt(c3,completed:true,resourceId:'3',expectedProgramRevision:lease);
    await watch.recordSerial(c4,positionMs:199000,durationMs:1000000,resourceId:'4');
    await watch.markSerial(c5,false);
    await watch.removeSerialProgram('dad',item);
  } else if(stage=='rollback') {
    expect(watch.isSerialWatched(c3),true);
    expect(watch.getSerial(c3),isNull);
    expect(watch.getSerial(c4)!.positionMs,199000);
    expect(watch.serialPrograms('dad'),isEmpty);
    await watch.markSerial(c3,false);
    await watch.recordSerial(c4,positionMs:250000,durationMs:1000000,resourceId:'4');
    await watch.applySerialReceipt(c5,completed:true,resourceId:'5',expectedRevision:0);
  } else {
    expect(watch.isSerialWatched(c3),false);
    expect(watch.serialRevision(c3),1);
    expect(watch.isSerialWatched(c5),false);
    expect(watch.getSerial(c4)!.positionMs,250000);
    expect(watch.serialPrograms('dad'),isEmpty);
    expect(watch.serialContinuing('dad'),isEmpty);
    final lease=await watch.beginSerialPlayback(c4);
    await watch.recordSerial(c4,positionMs:300000,durationMs:1000000,resourceId:'4',expectedProgramRevision:lease);
    expect(watch.serialPrograms('dad'),hasLength(1));
    expect(watch.serialRevision(c3),1);
  }
  final raw=prefs.getString('serial-watch-v1')!,data=jsonDecode(raw);
  final keys=(data['rows'] as List).map((r)=>r['key']).toSet();
  expect((data['stateOnlyRows'] as List).any((r)=>keys.contains(r['key'])),false);
  file.writeAsStringSync(jsonEncode({for(final key in prefs.getKeys())key:prefs.get(key)}));
 });
 test('explicit source release survives rollback, rollback manual activation clears it for re-upgrade',() async {
  const stage=String.fromEnvironment('ROUNDTRIP_STAGE',defaultValue:'upgrade');
  final file=File(const String.fromEnvironment('ROUNDTRIP_FILE',defaultValue:'../serial_continue_evidence/compatibility-roundtrip.json'));
  SharedPreferences.setMockInitialValues(Map<String,Object>.from(jsonDecode(file.readAsStringSync())));
  final prefs=await SharedPreferences.getInstance(),item=subject(total:12),store=EpisodeBindingStore(prefs,profile:'dad');
  final reset='serial.selection-reset.v1:${jsonEncode(['dad',item.key])}';
  if(stage=='upgrade') {
    final f=serial.file('S01E01.mp4');
    await store.save(item.key,[EpisodeSourceBinding(contentKey:item.key,kind:'tv',share:f.share,directoryFid:'chosen',directoryPath:'/Show',confirmed:true,snapshot:[EpisodeSnapshotFile(f)])]);
    await prefs.setBool(reset,true);
  }
  final c=SerialContentController(item,store,search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]));
  final b=c.bindings.single;
  final manual=ManualEpisodeAssignment(contentKey:item.key,kind:'tv',episode:1,file:b.snapshot.first.file);
  c.manualAssignments[manual.key]=manual;
  if(stage=='rollback') {
    expect(c.presentationBinding,isNull);expect(prefs.getBool(reset),true);
    await c.activate(b);expect(prefs.getBool(reset),false);expect(c.presentationBinding!.identity,b.identity);
  } else if(stage!='upgrade') {
    expect(prefs.getBool(reset),false);expect(c.presentationBinding!.identity,b.identity);
  } else {expect(c.presentationBinding,isNull);}
  file.writeAsStringSync(jsonEncode({for(final key in prefs.getKeys())key:prefs.get(key)}));c.dispose();
 });
}
