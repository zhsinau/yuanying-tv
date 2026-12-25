import 'dart:async';import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/smart_preparation.dart';import 'package:flauncher/playback/smart_preparation_service.dart';import 'package:flauncher/playback/episode_binding.dart';import 'package:flauncher/playback/movie_watch_state.dart';import 'package:flauncher/models/content_item.dart';
import 'smart_prepare_integration_test.dart' as base;import 'final_resolver_test.dart' as f;
class Store extends f.Memory {int full=0,light=0,bytes=0;Completer<void>? gate;bool fail=false;
 @override Future<void> write(String key,Map<String,dynamic> value)async{
  if(key.startsWith('smart-watch:')){light++;if(gate!=null)await gate!.future;if(fail)throw StateError('disk unavailable');}
  if(key.startsWith('smart-prepare:'))full++;
  bytes+=utf8.encode(jsonEncode(value)).length;await super.write(key,value);
 }
}
Future<({base.Controller controller,Store store,SmartPreparationService smart})> fixture()async{
 SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),store=Store();
 final live=base.Controller(prefs,MovieWatchStateStore(prefs),base.Api(),store);
 final smart=SmartPreparationService(live,base.work,EpisodeBindingStore(prefs));smart.plan=SmartPreparationPlan(id:'plan',account:'fixture-account',content:base.work.key,target:'1:19');
 return (controller:live,store:store,smart:smart);
}
void main(){TestWidgetsFlutterBinding.ensureInitialized();
 test('100 distinct idle works bounded; page consumer and unsaved plan pinned',()async{
  final x=await fixture();final owner=Object();
  for(var i=0;i<100;i++){final work=ContentItem(id:'work$i',title:'作品$i',date:'2026',overview:'',isTv:true);final s=SmartPreparationService(x.controller,work,EpisodeBindingStore(x.controller.preferences));x.controller.smartPreparations['default:${work.key}']=s;if(i==0)s.attachView(owner);}
  x.controller.smartPreparations['dirty']=x.smart;x.controller.trimSmartPreparations();expect(x.controller.smartPreparations.length,6);expect(x.controller.smartPreparations['dirty'],same(x.smart));
  expect(x.controller.smartPreparations.values.where((s)=>s.safeIdle).length,4);expect(x.store.data,isEmpty);x.controller.dispose();
 });
 test('a page covered by a menu or the player keeps its plan',()async{
  final x=await fixture();final page=Object();
  SmartPreparationService make(int i)=>x.controller.smartPreparations['w$i']=SmartPreparationService(x.controller,ContentItem(id:'work$i',title:'作品$i',date:'2026',overview:'',isTv:true),EpisodeBindingStore(x.controller.preferences));
  final open=make(0)..holdPage(page)..attachView(page);
  for(var i=1;i<10;i++){make(i);}
  open.detachView(page);x.controller.trimSmartPreparations();
  expect(x.controller.smartPreparations['w0'],same(open));expect(x.controller.smartPreparations.length,5);
  open.releasePage(page);x.controller.trimSmartPreparations();
  expect(x.controller.smartPreparations.containsKey('w0'),false);expect(x.controller.smartPreparations.length,4);
  x.controller.dispose();
 });
 test('watch checkpoints do not reserialize directory except reliable 300 second boundary',()async{
  final x=await fixture();await x.smart.onWatch('session',1,299999);expect(x.store.full,0);expect(x.smart.plan!.watch.confirmed,false);
  await x.smart.onWatch('session',1,300000);expect(x.store.full,1);expect(x.smart.plan!.watch.confirmed,true);
  await x.smart.onWatch('session',1,400000);expect(x.store.full,1);expect(x.store.light,3);
  final restored=SmartPreparationService(x.controller,base.work,EpisodeBindingStore(x.controller.preferences));await restored.restore();expect(restored.plan!.watch.activeMs,400000);expect(restored.plan!.watch.confirmed,true);x.controller.dispose();
 });
 test('slow disk holds one active and one latest pending watch snapshot',()async{
  final x=await fixture();x.store.gate=Completer<void>();final pending=[for(var i=1;i<=100;i++)x.smart.onWatch('session',1,i)];await pumpEventQueue();expect(x.store.light,1);expect(x.smart.safeIdle,false);x.store.gate!.complete();await Future.wait(pending);expect(x.store.light,2);expect(x.smart.plan!.watch.activeMs,100);expect(x.store.full,0);x.controller.dispose();
 });
 test('disk failure and old revision cannot authorize tasks or idle eviction',()async{
  final x=await fixture();x.store.fail=true;await expectLater(x.smart.onWatch('session',1,100),throwsStateError);expect(x.smart.safeIdle,false);await x.smart.onWatch('old',0,300000);expect(x.smart.plan!.watch.confirmed,false);x.store.fail=false;await x.smart.onWatch('session',1,300000);expect(x.smart.plan!.watch.confirmed,true);expect(x.store.full,1);x.controller.dispose();
 });
}
