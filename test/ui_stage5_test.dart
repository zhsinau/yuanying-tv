import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/models/content_item.dart';
import 'v2/serial_progress_test.dart' as fixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(()=>SharedPreferences.setMockInitialValues({}));
  test('display fields leave progress keys and 30 second resume unchanged',() async {
    final preferences=await SharedPreferences.getInstance();
    final store=MovieWatchStateStore(preferences), context=fixture.ctx();
    expect(context.key,jsonEncode(['dad',fixture.show.key,'tv',['episode',1,7,null,null]]));
    await store.recordSerial(context,positionMs:600000,durationMs:3600000,resourceId:'a');
    final restored=MovieWatchStateStore(preferences);
    expect(restored.getSerial(context)!.resumeMs,570000);
    expect(restored.serialContinuing('dad').single.item!.key,fixture.show.key);
    expect(restored.serialContinuing('mom'),isEmpty);
    store.dispose();restored.dispose();
  });
  test('exact program aggregation retains different episodes and manual source change',() async {
    final store=MovieWatchStateStore(await SharedPreferences.getInstance());
    await store.recordSerial(fixture.ctx(episode:7),positionMs:600000,durationMs:3600000,resourceId:'a');
    await store.recordSerial(fixture.ctx(episode:8),positionMs:900000,durationMs:3600000,resourceId:'b');
    expect(store.serialContinuing('dad'),hasLength(1));
    expect(store.getSerial(fixture.ctx(episode:7))!.positionMs,600000);
    expect(store.getSerial(fixture.ctx(episode:8,fid:'replacement',manual:true))!.resumeMs,870000);
    const other=ContentItem(id:'tmdb:tv:2',isTv:true,title:'show',overview:'',date:'2026');
    await store.recordSerial(fixture.ctx(content:other),positionMs:600000,durationMs:3600000,resourceId:'c');
    expect(store.serialContinuing('dad'),hasLength(2));
    store.dispose();
  });
  test('legacy rows resume but no viewing time is fabricated',() async {
    final context=fixture.ctx();
    SharedPreferences.setMockInitialValues({'serial-watch-v1':jsonEncode({'schema':1,'rows':[SerialWatchState(context.key,600000,3600000,false,'a').toJson()]})});
    final store=MovieWatchStateStore(await SharedPreferences.getInstance());
    expect(store.getSerial(context)!.resumeMs,570000);
    expect(store.getSerial(context)!.playedAt,isNull);
    expect(store.serialContinuing('dad'),isEmpty);
    store.dispose();
  });
  test('mismatched optional snapshot cannot associate progress to another work',() {
    final data={...SerialWatchState(fixture.ctx().key,600000,3600000,false,'a').toJson(),'playedAt':'2026-10-10T10:00:00','item':const ContentItem(id:'tmdb:tv:2',isTv:true,title:'show',overview:'',date:'2026').toJson()};
    final row=SerialWatchState.fromJson(data);
    expect(row.item,isNull);expect(row.resumeMs,570000);
  });
  test('watched and corrupt ledger safeguards are unchanged',() async {
    final store=MovieWatchStateStore(await SharedPreferences.getInstance());
    await store.recordSerial(fixture.ctx(),positionMs:3500000,durationMs:3600000,resourceId:'a');
    expect(store.serialContinuing('dad'),isEmpty);
    expect(store.getSerial(fixture.ctx())!.resumeMs,0);
    store.dispose();
    SharedPreferences.setMockInitialValues({'serial-watch-v1':'broken'});
    final corrupt=MovieWatchStateStore(await SharedPreferences.getInstance());
    await expectLater(corrupt.recordSerial(fixture.ctx(),positionMs:600000,durationMs:3600000,resourceId:'a'),throwsStateError);
    corrupt.dispose();
  });
}
