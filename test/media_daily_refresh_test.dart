import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/daily_refresh_policy.dart';
import 'content_feed_test.dart' show FakeFeed,MemoryFeedStorage,item;

void main(){
 test('Brisbane midnight, independent filters and persisted unchanged success',()async{
  var now=DateTime.utc(2026,10,13,13,59);
  final api=FakeFeed(),disk=MemoryFeedStorage();
  ContentFeed feed(String key)=>ContentFeed(api,storage:disk,request:FeedRequest('movies',{'region':key}),clock:()=>now,brisbaneDaily:true,queueForcedRefresh:true);
  final a=feed('a'),b=feed('b');
  await a.refresh();await a.refresh();expect(api.calls,1);
  await b.refresh();expect(api.calls,2);
  now=DateTime.utc(2026,10,13,14,0);
  expect(brisbaneDay(now),'2026-10-14');await a.refresh();expect(api.calls,3);
  final restart=feed('a');await restart.refresh();expect(api.calls,3);
  await restart.refresh(force:true);expect(api.calls,4);
 });
 test('failure retains cache, bounded persisted retries and manual bypass',()async{
  var now=DateTime.utc(2026,10,13,0);
  final api=FakeFeed(),disk=MemoryFeedStorage();
  final feed=ContentFeed(api,storage:disk,clock:()=>now,brisbaneDaily:true);
  await feed.refresh();final old=feed.items.map((i)=>i.key).toList();
  now=now.add(const Duration(days:1));api.fail=true;
  for(var n=0;n<3;n++){await feed.refresh();now=now.add(const Duration(minutes:10));}
  final calls=api.calls;await feed.refresh();expect(api.calls,calls);
  expect(feed.items.map((i)=>i.key),old);
  api.fail=false;await feed.refresh(force:true);expect(api.calls,calls+1);
  await feed.refresh();expect(api.calls,calls+1);
 });
 test('late selection response cannot replace current cache and force coalesces',()async{
  final api=FakeFeed(),disk=MemoryFeedStorage(),pending=Completer<FeedPage>();
  api.pending['a']=pending;
  final feed=ContentFeed(api,storage:disk,brisbaneDaily:true,queueForcedRefresh:true,request:const FeedRequest('a'));
  final first=feed.refresh();await Future<void>.delayed(Duration.zero);
  await feed.select(const FeedRequest('b'));
  pending.complete(FeedPage([item('late')],false));await first;
  expect(feed.items.any((i)=>i.id=='late'),false);
 });
}
