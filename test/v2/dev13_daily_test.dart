import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/daily_refresh_policy.dart';
import '../content_feed_test.dart' show FakeFeed,MemoryFeedStorage;

void main(){
 test('device-local midnight refreshes once, restart reuses success, failures retain cache and manual retry works',()async{
  var now=DateTime(2026,11,4,23,59);
  final api=FakeFeed(),disk=MemoryFeedStorage();
  ContentFeed create()=>ContentFeed(api,storage:disk,localDaily:true,clock:()=>now);
  final feed=create();await feed.refresh();expect(api.calls,1);
  expect(localDay(now),'2026-11-04');now=DateTime(2026,11,5,0,0);await feed.refresh();expect(api.calls,2);
  final restart=create();await restart.refresh();expect(api.calls,2);
  final old=restart.items.map((r)=>r.key).toList();now=DateTime(2026,11,6);api.fail=true;
  await restart.refresh();expect(restart.items.map((r)=>r.key),old);
  await restart.refresh();expect(api.calls,3);
  api.fail=false;await restart.refresh(force:true);expect(api.calls,4);
  await restart.refresh();expect(api.calls,4);feed.dispose();restart.dispose();
 });
}
