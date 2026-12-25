import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/metadata_search.dart';
import 'package:flauncher/providers/local_metadata_index.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/widgets/metadata_search_page.dart';
import '../support/wait.dart';

const movie=ContentItem(id:'tmdb:movie:51533',isTv:false,title:'让子弹飞',originalTitle:'Let the Bullets Fly',overview:'',date:'2010',providerIds:{'tmdb':'51533'},trustedAliases:['讓子彈飛']);
const tv=ContentItem(id:'tmdb:tv:2',isTv:true,title:'庆余年',originalTitle:'Joy of Life',overview:'',date:'2019',providerIds:{'tmdb':'2'});
class EmptyIndex extends LocalMetadataIndex {
 @override Future<void> initialize() async {}
}
class Suggestions extends SuggestionProvider {
  int calls=0;bool fail=false;
  @override bool get unavailable=>fail;
  @override Future<List<String>> suggest(String q,MetadataCancellation c) async{calls++;if(fail)throw const MetadataFailure('timeout');return q=='qyn'?['庆余年']:['让子弹飞'];}
}
class DeleteTransport extends JsonTransport {
  int deletes=0;Map<String,dynamic>? deleteBody;
  bool deleted=false,wrongParent=false,wrongName=false,fail=false,pending=false,visibleAfter=false,emptyInside=false;
  @override Future<Map<String,dynamic>> request(Uri uri,{Map<String,dynamic>? body,Map<String,String> headers=const {},Cancellation? cancellation,void Function(List<String>)? cookies}) async {
    cancellation?.check();
    if(uri.path.endsWith('/file/sort')){
      final parent=uri.queryParameters['pdir_fid'];
      return {'code':0,'status':200,'data':{'list':parent=='0'?[{'fid':'root','file_name':wrongName?'USER':'YUANYING','dir':true}]:deleted&&!visibleAfter||emptyInside&&parent=='job'?[]:[{'fid':'job','file_name':'job_123','dir':true,'pdir_fid':wrongParent?'outside':'root'}]}};
    }
    if(uri.path.endsWith('/file/delete')){deletes++;deleteBody=body;if(fail)return {'status':200,'code':500};deleted=true;return {'status':200,'code':0,if(pending)'data':{'task_id':'delete-task'}};}
    if(uri.path.endsWith('/task'))return {'status':200,'code':0,'data':{'task_id':'delete-task','status':2}};
    throw StateError('Unexpected endpoint ${uri.path}');
  }
}
void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 setUp((){SharedPreferences.setMockInitialValues({});TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(QuarkShareResolver.platform,(call) async=>call.method=='readQuarkCookies'?['__pus=test-account; Path=/']:null);});
 test('mapping preserves movie/TV identity same name years missing poster and pages',(){
   final result=mapMetadataSearch({'total_pages':2,'results':[{'id':1,'title':'同名','release_date':'1990-01-01'},{'id':2,'title':'同名','release_date':'2026-01-01'},{'id':3,'title':'成人','adult':true}]},'movie',1);
   expect(result.items.length,2);expect(result.items.first.poster,isNull);expect(result.items.map((i)=>i.year),['1990','2026']);expect(result.hasMore,true);
   final mixed=mapMetadataSearch({'results':[{'id':1,'name':'节目','media_type':'tv'},{'id':2,'name':'演员','media_type':'person'}]},'all',1);expect(mixed.items.single.isTv,true);
   final all=mapMetadataSearch({'results':[{'id':4,'name':'综艺','media_type':'tv','genre_ids':[10764]},{'id':5,'name':'剧','media_type':'tv','genre_ids':[18]},{'id':6,'title':'片','media_type':'movie','genre_ids':[10767]}]},'all',1);expect(all.items.map((i)=>i.contentType),['variety','tv','movie']);
   final variety=mapMetadataSearch({'results':[{'id':4,'name':'综艺','genre_ids':[10764]},{'id':5,'name':'未知节目'}]},'variety',1);
   expect(variety.items.length,2);expect(variety.items.first.contentType,'variety');expect(variety.items.last.isTv,true);
   expect(mapMetadataSearch({'results':[]},'tv',1).items,isEmpty);
 });
 test('iqiyi ignores untrusted metadata filters promotional noise and dedupes',(){
   final names=IqiyiSuggestion.parse({'code':'A00000','data':[{'name':'让子弹飞','year':2026,'aid':9,'picture_url':'evil'},{'name':'让子弹飞'},{'name':'让子弹飞电影完整版'},{'name':'庆余年'},{'name':''}]});
   expect(names,['让子弹飞','庆余年']);
   expect(()=>IqiyiSuggestion.parse({'code':'BAD'}),throwsA(isA<MetadataFailure>()));
 });
 test('controller debounces coalesces same query and converts suggestion into new query only on selection',() async {
   final prefs=await SharedPreferences.getInstance(),provider=Suggestions();var requests=0;
   final controller=MetadataSearchController(preferences:prefs,provider:provider,local:(q,t)=>[],lookup:(q,t,p,c) async{requests++;return MetadataPage([movie]);});
   controller.setQuery('r');controller.setQuery('rz');controller.setQuery('rzdf');controller.setQuery('rzdf');
   await Future<void>.delayed(const Duration(milliseconds:480));
   expect(requests,1);expect(provider.calls,1);expect(controller.suggestions.single.title,'让子弹飞');expect(controller.query,'rzdf');
   controller.dispose();
 });
 test('stale search and suggestion failure cannot overwrite newer query',() async {
   final prefs=await SharedPreferences.getInstance(),provider=Suggestions()..fail=true;final old=Completer<MetadataPage>();
   final controller=MetadataSearchController(preferences:prefs,provider:provider,local:(q,t)=>[],lookup:(q,t,p,c)=>q=='old'?old.future:Future.value(const MetadataPage([tv])));
   controller.setQuery('old',immediate:true);controller.setQuery('庆余年',immediate:true);old.complete(const MetadataPage([movie]));
   await Future<void>.delayed(const Duration(milliseconds:460));
   expect(controller.items.single.key,tv.key);expect(controller.state,MetadataSearchState.results);expect(controller.suggestionUnavailable,true);controller.dispose();
 });
 test('metadata auth network zero disabled suggestion and pagination are distinct',() async {
   final prefs=await SharedPreferences.getInstance();await prefs.setBool('metadata.suggestion.enabled',false);final provider=Suggestions();var mode='auth';
   final controller=MetadataSearchController(preferences:prefs,provider:provider,local:(q,t)=>[],lookup:(q,t,p,c) async{
     if(mode=='auth'||mode=='douban'||mode=='network')throw MetadataFailure(mode);
     return mode=='zero'?const MetadataPage([]):MetadataPage(p==1?[movie]:[tv],page:p,hasMore:p==1);
   });
   for(final entry in [('auth',MetadataSearchState.authRequired),('douban',MetadataSearchState.doubanUnavailable),('network',MetadataSearchState.networkError),('zero',MetadataSearchState.zeroResult),('success',MetadataSearchState.results)]){
     mode=entry.$1;controller.setQuery(mode,immediate:true);await Future<void>.delayed(const Duration(milliseconds:15));expect(controller.state,entry.$2);
   }
   await controller.loadMore();expect(controller.items.map((i)=>i.key),[movie.key,tv.key]);expect(controller.hasMore,false);expect(provider.calls,0);controller.dispose();
 });
 test('snapshot manual build reads local metadata; rebuild fail preserves; delete only index',() async {
   final dir=await Directory.systemTemp.createTemp('ltv-index-test');addTearDown(()=>deleteWhenReleased(dir));
   final other=File('${dir.path}/watch-progress.json');await other.writeAsString('preserve');
   final index=LocalMetadataIndex(directory:() async=>dir);await index.initialize();expect(index.exists,false);expect(await dir.list().length,1);
   await index.rebuild([movie,movie,tv]);expect(index.count,2);expect(index.exists,true);
   for(final query in ['让','rangzi','rzdf','Let the Bullets','讓子彈飛'])expect(index.suggest(query,'movie').single.item!.key,movie.key,reason:query);
   expect(index.suggest('qyn','tv').single.item!.key,tv.key);expect(index.suggest('不存在','all'),isEmpty);
   await index.rebuild([]);expect(index.count,2);expect(index.error,isNotNull);
   await index.rebuild([movie]);expect(index.count,1);
   final loaded=LocalMetadataIndex(directory:() async=>dir);await loaded.initialize();expect(loaded.count,1);loaded.dispose();
   await index.delete();expect(index.exists,false);expect(await other.readAsString(),'preserve');index.dispose();
 });
 test('failed atomic replacement leaves old snapshot valid',() async {
   final dir=await Directory.systemTemp.createTemp('ltv-index-atomic');addTearDown(()=>deleteWhenReleased(dir));
   final old=LocalMetadataIndex(directory:() async=>dir);await old.rebuild([movie]);old.dispose();
   final index=LocalMetadataIndex(directory:() async=>dir,writeOverride:(_,__) async=>throw const FileSystemException('write failed'));await index.initialize();await index.rebuild([tv]);
   expect(index.suggest('rzdf','movie').single.item!.key,movie.key);expect(index.error,isNotNull);index.dispose();
 });
 test('snapshot scans only explicit metadata namespaces never credentials/resource data',() async {
   final dir=await Directory.systemTemp.createTemp('ltv-index-scope');addTearDown(()=>deleteWhenReleased(dir));final prefs=await SharedPreferences.getInstance();
   await Directory('${dir.path}/discovery').create();await File('${dir.path}/discovery/credential').writeAsString('not-json-secret');
   await File('${dir.path}/discovery/trending.json').writeAsString(jsonEncode({'items':[movie.toJson()]}));
   await File('${dir.path}/resolver.json').writeAsString(jsonEncode({'items':[tv.toJson()]}));
   final index=LocalMetadataIndex(directory:() async=>dir);final items=await index.availableSnapshot(prefs,[]);expect(items.map((i)=>i.key),[movie.key]);index.dispose();
 });
 test('scoped GC uses exact API body confirms disappearance and denies generic delete',() async {
   final api=DeleteTransport(),q=QuarkShareResolver(transport:DeleteTransport());
   await expectLater(q.archiveApi('file/delete',Cancellation(),body:{'filelist':['user-file']}),throwsA(isA<PlaybackFailure>()));
   final resolver=QuarkShareResolver(transport:api),account=(await resolver.workspaceAccount())!;
   await resolver.deleteWorkspaceJob(account:account,rootFid:'root',jobFid:'job',jobName:'job_123',cancellation:Cancellation(),stillCollectable:() async=>true);
   expect(api.deletes,1);expect(api.deleteBody,{'action_type':2,'filelist':['job'],'exclude_fids':[]});
 });
 test('GC denies root wrong account unrelated folders active task cancellation and API failure',() async {
   for(final mode in ['root','account','name','parent','active','cancel','failure','visible']){
     final api=DeleteTransport()..wrongParent=(mode=='parent')..wrongName=(mode=='name')..fail=(mode=='failure')..visibleAfter=(mode=='visible');final q=QuarkShareResolver(transport:api),account=(await q.workspaceAccount())!,token=Cancellation();if(mode=='cancel')token.cancel();
     await expectLater(q.deleteWorkspaceJob(account:mode=='account'?'other':account,rootFid:'root',jobFid:mode=='root'?'root':'job',jobName:'job_123',cancellation:token,stillCollectable:() async=>mode!='active'),throwsA(isA<PlaybackFailure>()),reason:mode);
     if(!['failure','visible'].contains(mode))expect(api.deletes,0,reason:mode);
   }
 });
 test('GC of an empty show folder looks inside right before deleting',() async {
   Future<void> run(DeleteTransport api) async { final q=QuarkShareResolver(transport:api);
     await q.deleteEmptyWork(account:(await q.workspaceAccount())!,rootFid:'root',workFid:'job',workName:'job_123',cancellation:Cancellation()); }
   final full=DeleteTransport();await expectLater(run(full),throwsA(isA<PlaybackFailure>()));expect(full.deletes,0);
   final empty=DeleteTransport()..emptyInside=true;await run(empty);expect(empty.deleteBody!['filelist'],['job']);
 });
 test('GC async task must finish and resource absence must be confirmed',() async {
   final api=DeleteTransport()..pending=true,q=QuarkShareResolver(transport:api),account=(await q.workspaceAccount())!;
   await q.deleteWorkspaceJob(account:account,rootFid:'root',jobFid:'job',jobName:'job_123',cancellation:Cancellation(),stillCollectable:() async=>true);expect(api.deletes,1);
 });
 test('switch type while search pending cancels old generation and returns correct type',() async {
   final prefs=await SharedPreferences.getInstance(),old=Completer<MetadataPage>();final calls=<String>[];
   final controller=MetadataSearchController(preferences:prefs,provider:Suggestions(),local:(q,t)=>[],lookup:(q,t,p,c){calls.add(t);return t=='movie'?old.future:Future.value(const MetadataPage([tv]));});
   controller.setQuery('same',immediate:true);controller.setType('tv');old.complete(const MetadataPage([movie]));
   await Future<void>.delayed(const Duration(milliseconds:25));expect(calls,['movie','tv']);expect(controller.items.single.key,tv.key);controller.dispose();
 });
 test('cached metadata avoids requests and stale cache survives network failure',() async {
   final prefs=await SharedPreferences.getInstance();var requests=0;
   final controller=MetadataSearchController(preferences:prefs,provider:Suggestions(),local:(q,t)=>[],lookup:(q,t,p,c) async{requests++;return const MetadataPage([movie]);});
   controller.setQuery('cached',immediate:true);await Future<void>.delayed(const Duration(milliseconds:25));controller.pause();controller.setQuery('cached',immediate:true);await Future<void>.delayed(const Duration(milliseconds:25));expect(requests,1);controller.dispose();
   final key=prefs.getStringList('metadata.search.keys.v3')!.single;
   final old=jsonDecode(prefs.getString(key)!) as Map<String,dynamic>;old['saved']=DateTime.now().subtract(const Duration(days:2)).toUtc().toIso8601String();await prefs.setString(key,jsonEncode(old));
   final offline=MetadataSearchController(preferences:prefs,provider:Suggestions(),local:(q,t)=>[],lookup:(q,t,p,c) async=>throw const MetadataFailure('network'));
   offline.setQuery('cached',immediate:true);await Future<void>.delayed(const Duration(milliseconds:25));expect(offline.state,MetadataSearchState.offlineCache);expect(offline.items.single.key,movie.key);offline.dispose();
 });
 test('iqiyi request uses query only and handles short Chinese pinyin and initials',() async {
   final seen=<String>[];final provider=IqiyiSuggestion(readOverride:(uri,token) async{expect(uri.host,'suggest.video.iqiyi.com');expect(uri.queryParameters['if'],'mobile');seen.add(uri.queryParameters['key']!);return {'code':'A00000','data':[{'name':'title','year':9999,'vid':'untrusted'}]};});
   for(final q in ['rzdf','rangzi','qyn','让'])expect(await provider.suggest(q,MetadataCancellation()),['title']);expect(seen,['rzdf','rangzi','qyn','让']);provider.dispose();
 });
 testWidgets('production search page boots with shared application providers', (tester) async {
   await tester.binding.setSurfaceSize(const Size(960,540));addTearDown(()=>tester.binding.setSurfaceSize(null));
   final prefs=await SharedPreferences.getInstance();
   final index=EmptyIndex(),discovery=DiscoveryService();
   await tester.pumpWidget(MultiProvider(providers:[Provider<SharedPreferences>.value(value:prefs),ChangeNotifierProvider<LocalMetadataIndex>.value(value:index),ChangeNotifierProvider<DiscoveryService>.value(value:discovery)],child:const MaterialApp(home:MetadataSearchPage())));
   await tester.pumpAndSettle();expect(find.text('影视搜索'),findsOneWidget);expect(tester.takeException(),isNull);expect(index.exists,false);
   await tester.pumpWidget(const SizedBox());index.dispose();discovery.dispose();
 });
 testWidgets('system input releases D-pad focus to posters without waiting on IME metrics', (tester) async {
   await tester.binding.setSurfaceSize(const Size(960,540));addTearDown(()=>tester.binding.setSurfaceSize(null));final prefs=await SharedPreferences.getInstance();
   final controller=MetadataSearchController(preferences:prefs,provider:Suggestions(),local:(q,t)=>[],lookup:(q,t,p,c) async=>const MetadataPage([movie]));
   await tester.pumpWidget(MaterialApp(home:MetadataSearchPage(controller:controller,onOpen:(_) async{})));
   await tester.tap(find.text('系统键盘'));await tester.pump();await tester.enterText(find.byType(TextField),'Interstellar');await tester.pump(const Duration(milliseconds:500));await tester.pump();
   await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);await tester.pump();await tester.pump();
   expect(find.byType(TextField),findsNothing);expect(FocusManager.instance.primaryFocus!.debugLabel,contains('Content'));expect(tester.takeException(),isNull);
   await tester.pumpWidget(const SizedBox());controller.dispose();
 });
 testWidgets('remote keyboard input suggestions metadata selection and detail return retain query', (tester) async {
   await tester.binding.setSurfaceSize(const Size(960,540));addTearDown(()=>tester.binding.setSurfaceSize(null));final prefs=await SharedPreferences.getInstance();
   final controller=MetadataSearchController(preferences:prefs,provider:Suggestions(),local:(q,t)=>[],lookup:(q,t,p,c) async=>const MetadataPage([movie]));
   String? opened;
   await tester.pumpWidget(MaterialApp(home:MetadataSearchPage(controller:controller,onOpen:(item) async{opened=item.key;})));
   await tester.tap(find.text('系统键盘'));await tester.pump();
   await tester.enterText(find.byType(TextField),'rzdf');await tester.pump();
   await tester.pump(const Duration(milliseconds:500));await tester.pump();expect(controller.query,'rzdf');expect(find.text('让子弹飞'),findsWidgets);
   expect(tester.takeException(),isNull);
   await tester.tap(find.text('让子弹飞').first);await tester.pump();expect(controller.query,'让子弹飞');
   await tester.pump(const Duration(milliseconds:25));await tester.pump();await tester.pump();
   // The first poster is selected: OK opens it.
   expect(FocusManager.instance.primaryFocus!.debugLabel,contains('Content'));
   // Choose the actual poster (suggestion itself is only a query).
   await tester.tap(find.byKey(const ValueKey('tmdb:movie:51533')).last);await tester.pump();expect(opened,movie.key);expect(controller.query,'让子弹飞');expect(find.text('2010 · 电影'),findsOneWidget);
   expect(tester.takeException(),isNull);await tester.pumpWidget(const SizedBox());controller.dispose();
 });
}
