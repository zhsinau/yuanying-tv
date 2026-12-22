import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'serial_progress_test.dart' show ctx;

void main() {
  setUp(()=>SharedPreferences.setMockInitialValues({}));
  test('completion-only, compatible rollback writes and re-upgrade retain one authority',() async {
    final prefs=await SharedPreferences.getInstance();
    var store=MovieWatchStateStore(prefs);
    await store.applySerialReceipt(ctx(),completed:true,resourceId:'a');
    expect(store.isSerialWatched(ctx(fid:'replacement')),true);
    expect(store.getSerial(ctx()),isNull);
    await store.recordSerial(ctx(episode:8),positionMs:600000,durationMs:3600000,resourceId:'b');
    // Rollback uses exactly this A1-aware serializer, with other features disabled.
    store=MovieWatchStateStore(prefs);
    await store.markSerial(ctx(),false);
    await store.recordSerial(ctx(episode:8),positionMs:900000,durationMs:3600000,resourceId:'b');
    final revision=store.serialRevision(ctx());
    store=MovieWatchStateStore(prefs);
    expect(store.isSerialWatched(ctx()),false);
    expect(store.serialRevision(ctx()),revision);
    expect(store.getSerial(ctx(episode:8))!.positionMs,900000);
    await store.applySerialReceipt(ctx(),completed:true,resourceId:'a',expectedRevision:0);
    expect(store.isSerialWatched(ctx()),false);
    await store.applySerialReceipt(ctx(),completed:true,resourceId:'a',expectedRevision:revision);
    expect(MovieWatchStateStore(prefs).isSerialWatched(ctx()),true);
    final data=jsonDecode(prefs.getString('serial-watch-v1')!);
    expect((data['rows'] as List).any((r)=>r['key']==ctx().key),false);
    expect((data['stateOnlyRows'] as List).where((r)=>r['key']==ctx().key),hasLength(1));
    // Original 8206 reader can still decode every legacy row.
    for(final row in data['rows']) {SerialWatchState.fromJson(row);}
  });
  test('watched boundary (75% with under five minutes left), rewatch, manual reset and state-only transition',() async {
    final prefs=await SharedPreferences.getInstance(),store=MovieWatchStateStore(prefs);
    await store.recordSerial(ctx(),positionMs:749000,durationMs:1000000,resourceId:'a');
    expect(store.isSerialWatched(ctx()),false);
    await store.recordSerial(ctx(),positionMs:750000,durationMs:1000000,resourceId:'a');
    await store.recordSerial(ctx(),positionMs:10000,durationMs:1000000,resourceId:'a');
    expect(store.isSerialWatched(ctx()),true);
    expect(store.getSerial(ctx())!.positionMs,750000);
    await store.markSerial(ctx(),false);
    expect(store.getSerial(ctx())!.resumeMs,0);
    await store.markSerial(ctx(episode:9),true);
    await store.markSerial(ctx(episode:9),false);
    await store.recordSerial(ctx(episode:9),positionMs:400000,durationMs:1000000,resourceId:'c');
    expect(store.getSerial(ctx(episode:9))!.continuing,true);
    expect(store.isSerialWatched(ctx(profile:'other')),false);
    expect(store.isSerialWatched(ctx(episode:10)),false);
  });
  test('duplicate authority rejects writes without deleting raw storage',() async {
    final row=SerialWatchState(ctx().key,400000,1000000,false,'a').toJson();
    final raw=jsonEncode({'schema':1,'rows':[row],'episodeStateExtension':1,'stateOnlyRows':[{'key':ctx().key,'watched':true,'manualRevision':0}]});
    SharedPreferences.setMockInitialValues({'serial-watch-v1':raw});
    final prefs=await SharedPreferences.getInstance(),store=MovieWatchStateStore(prefs);
    await expectLater(store.markSerial(ctx(),true),throwsStateError);
    expect(prefs.getString('serial-watch-v1'),raw);
  });
}
