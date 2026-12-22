import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/douban_feed.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_program_progress.dart';
import 'serial_progress_test.dart' show ctx;

ContentItem subject({int? total,String title='搜索得到的剧',String id='42',String? countId}) {
  final item=DoubanFeedApi.mapItem({'id':id,'type':'tv','title':title,'year':'2026','cover_url':'https://example.com/poster.jpg',
    if(total!=null)'episodes_count':total},verifiedDetailSubject:countId??id);
  return item;
}

void main(){
 setUp(()=>SharedPreferences.setMockInitialValues({}));
 test('search-only 3m19 checkpoint creates restartable program and retains poster/source',()async{
  final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),item=subject(total:12);
  final c=ctx(content:item,episode:3);
  final lease=await watch.beginSerialPlayback(c);
  await watch.recordSerial(c,positionMs:199000,durationMs:1800000,resourceId:'fid-3',expectedProgramRevision:lease);
  final restart=MovieWatchStateStore(prefs),entry=restart.serialPrograms('dad').single;
  expect(entry.item.key,item.key);expect(entry.item.title,item.title);expect(entry.item.poster,item.poster);
  expect(entry.bindingIdentity,c.bindingIdentity);expect(entry.lastResourceId,'fid-3');
  expect(restart.getSerial(c)!.positionMs,199000);expect(restart.getSerial(c)!.resumeMs,169000);
  expect(restart.serialContinuation('dad',entry.item)!.targetKey,c.key);
  expect(restart.serialPrograms('other'),isEmpty);
 });
 test('episode3 completion points at4; metadata12/resource3 and unknown totals retain entry',()async{
  final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),item=subject(total:12);
  final c3=ctx(content:item,episode:3),c4=ctx(content:item,episode:4);
  await watch.applySerialReceipt(c3,completed:true,resourceId:'fid-3');
  expect(watch.getSerial(c3),isNull);expect(watch.isSerialWatched(c3),true);
  final next=watch.serialContinuation('dad',item,available:[c3,c4])!;
  expect(next.targetKey,c4.key);expect(next.label,'第4集 · 待播放');
  expect(watch.getSerial(c4),isNull);
  final waiting=watch.serialContinuation('dad',item,available:[c3])!;
  expect(waiting.finished,false);expect(waiting.label,'已看到第3集 · 查看选集');expect(waiting.targetKey,isNull);
  final unknown=subject(id:'43');await watch.applySerialReceipt(ctx(content:unknown,episode:3),completed:true,resourceId:'x');
  expect(watch.serialContinuation('dad',unknown)!.finished,false);
 });
 test('trusted final playback removes only derived card; manual-only, seasons, parts and mismatch do not',()async{
  final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),item=subject(total:12);
  final c12=ctx(content:item,episode:12);
  await watch.recordSerial(c12,positionMs:950000,durationMs:1000000,resourceId:'12');
  expect(watch.serialContinuation('dad',item,available:[c12])!.finished,true);
  expect(watch.isSerialWatched(c12),true);
  expect(watch.serialContinuation('dad',item,available:[c12,ctx(content:item,episode:13)])!.finished,false);
  await watch.markSerial(c12,false);expect(watch.serialContinuation('dad',item)!.finished,false);
  final manual=subject(total:12,id:'44');final m12=ctx(content:manual,episode:12);
  await watch.recordSerial(m12,positionMs:199000,durationMs:1000000,resourceId:'m');await watch.markSerial(m12,true);
  expect(watch.serialContinuation('dad',manual)!.finished,false);
  for(final ambiguous in [subject(total:12,id:'45',title:'搜索剧第二季'),subject(total:12,id:'46',countId:'wrong'),subject(total:12,id:'47',title:'搜索剧 下部')]) {
    await watch.applySerialReceipt(ctx(content:ambiguous,episode:12),completed:true,resourceId:'x');
    expect(watch.serialContinuation('dad',ambiguous)!.finished,false);
  }
  final season2=subject(total:12,id:'48');await watch.applySerialReceipt(ctx(content:season2,episode:12,season:2),completed:true,resourceId:'x');
  expect(watch.serialContinuation('dad',season2)!.finished,false);
  final untrusted=subject(total:12,id:'49');await watch.applySerialReceipt(ctx(content:untrusted,episode:12,season:null),completed:true,resourceId:'x');
  expect(watch.serialContinuation('dad',untrusted)!.finished,false);
 });
 test('explicit manual unseasoned episodes advance, never infer final season',()async{
  final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),item=subject(total:3);
  final c3=ctx(content:item,episode:3,season:null,manual:true),c4=ctx(content:item,episode:4,season:null,manual:true);
  await watch.applySerialReceipt(c3,completed:true,resourceId:'3');
  expect(watch.serialContinuation('dad',item,available:[c3,c4])!.targetKey,c4.key);
  expect(watch.serialContinuation('dad',item,available:[c3])!.finished,false);
 });
 test('manual removal survives stale receipts/restart, explicit new qualified play rejoins',()async{
  final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),item=subject(total:12),c=ctx(content:subject(total:12),episode:3);
  final lease=await watch.beginSerialPlayback(c);
  await watch.recordSerial(c,positionMs:199000,durationMs:1000000,resourceId:'3',expectedProgramRevision:lease);
  await watch.removeSerialProgram('dad',item);
  expect(watch.getSerial(c)!.positionMs,199000);
  await watch.applySerialReceipt(c,completed:true,resourceId:'3',expectedProgramRevision:lease);
  expect(watch.serialPrograms('dad'),isEmpty);expect(MovieWatchStateStore(prefs).serialPrograms('dad'),isEmpty);
  await watch.applySerialReceipt(c,completed:true,resourceId:'3');expect(watch.serialPrograms('dad'),isEmpty);
  final next=ctx(content:item,episode:4),newLease=await watch.beginSerialPlayback(next);
  expect(watch.serialPrograms('dad'),isEmpty);
  await watch.recordSerial(next,positionMs:59999,durationMs:1000000,resourceId:'4',expectedProgramRevision:newLease);
  expect(watch.serialPrograms('dad'),isEmpty);
  await watch.recordSerial(next,positionMs:60000,durationMs:1000000,resourceId:'4',expectedProgramRevision:newLease);
  expect(watch.serialPrograms('dad'),hasLength(1));
 });
 test('manual correction stays authoritative and movies keep five-minute gate',()async{
  final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),item=subject(total:12),c=ctx(content:subject(total:12),episode:3);
  await watch.applySerialReceipt(c,completed:true,resourceId:'3');await watch.markSerial(c,false);
  await watch.applySerialReceipt(c,completed:true,resourceId:'3',expectedRevision:0);
  expect(watch.isSerialWatched(c),false);expect(watch.serialPrograms('dad'),hasLength(1));
  expect(watch.serialContinuation('dad',item)!.targetKey,c.key);
  expect(progressContinuing(199000,1000000,false),false);
  expect(progressContinuing(300000,1000000,false),true);
 });
}
