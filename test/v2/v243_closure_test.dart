import 'dart:io';
import 'dart:async';
import 'final_resolver_test.dart' as fixture;
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/media_readiness.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/release_semantics.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/providers/watchlist.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/tmdb_mapper.dart';

class MemoryFeed extends FeedStorage {
 final rows = <String, Map<String,dynamic>>{};
 @override Future<Map<String,dynamic>?> read(String p,String k) async => rows['$p:$k'];
 @override Future<void> write(String p,String k,Map<String,dynamic> d) async { rows['$p:$k']=jsonDecode(jsonEncode(d)); }
}
const movie = ContentItem(id:'tmdb:movie:1',isTv:false,title:'测试电影',overview:'',date:'2026',runtimeMinutes:120,providerIds:{'tmdb':'1'});
// Keep the intentionally failing file objectively first under deterministic dev14 ranking.
class FailoverInspector extends fixture.RescueInspector {
 @override Future<List<ShareFile>> inspectMovie(ShareCandidate c,Cancellation t,int Function(String) rank,{bool Function(List<ShareFile>)? stopWhen}) async => [
  for(final id in ['first','backup']) ShareFile(share:c,id:id,parentId:'0',name:'Test.Movie.2026.1080p.WEB-DL.$id.mkv',size:id=='first'?21000000000:20000000000,duration:7200,path:'/Test Movie 2026/Test.Movie.2026.1080p.WEB-DL.$id.mkv')];
}
class FailoverBytes extends MediaReadiness {
 final attempts=<String>[];
 @override Future<void> verify(ResolvedMedia m,Cancellation t) async { attempts.add(m.file.id); t.check(); if(m.file.id=='first') throw const PlaybackFailure('TIMEOUT'); }
}
class WorkspaceApi extends fixture.ArchiveApi {
 String jobName=''; int deleted=0; bool wrongParent=false;
 @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation token,{Map<String,dynamic>? body,Map<String,String> params=const {}}) async {
  if(path=='file') {jobName='${body?['dir_path']}'.split('/').last; return {'data':{'fid':jobName=='YUANYING'?'root':'scope'}};}
  if(path=='file/sort') return {'data':{'list':[for(final r in await listOwned(ShareFile(share:fixture.share,id:'',parentId:params['pdir_fid']!,name:'',size:0),token)) {'fid':r.id,'pdir_fid':r.parentId,'file_name':r.name,'dir':r.directory}]}};
  if(path=='file/delete') {expect(body?['filelist'],['scope']);deleted++;return {'code':0};}
  return super.archiveApi(path,token,body:body,params:params);
 }
 @override Future<void> deleteWorkspaceJob({required String account,required String rootFid,required String jobFid,required String jobName,required Cancellation cancellation,required Future<bool> Function() stillCollectable, String? parentRootFid, String? workName}) async {
   expect(rootFid,'root');expect(jobFid,'scope');expect(jobName,this.jobName);
   expect(await stillCollectable(),true);cancellation.check();deleted++;
 }
 @override Future<List<ShareFile>> listOwned(ShareFile context,Cancellation token) async {
  if(context.parentId=='root') return [ShareFile(share:fixture.share,id:'scope',parentId:wrongParent?'outside':'root',name:jobName,size:0,directory:true),const ShareFile(share:fixture.share,id:'user-file',parentId:'root',name:'job_user_owned',size:0,directory:true)];
  return [];
 }
}
void main() {
 TestWidgetsFlutterBinding.ensureInitialized();
 test('explicit episode boundaries include underscores and equivalents but not title letters', () {
  for(final marker in ['_S01E01_', '.s01e08.', '-S1-E2-', '[S02E03]', '_Season_1_Episode_2_', '第十二集']) expect(ReleaseSemantics.episode('movie$marker.mkv'),true,reason:marker);
  for(final title in ['SE电影.mkv','S01电影.mkv','ES01E01title.mkv','A计划.mkv']) expect(ReleaseSemantics.episode(title),false,reason:title);
 });
 test('unknown English needs strong context; known mismatch and episode still veto', () async {
  await ContextQualifier.load();
  final share=ShareCandidate(shareId:'test',name:'测试电影 2026');
  ShareFile file(String path) => ShareFile(share:share,id:path,parentId:'0',name:path.split('/').last,size:20000000000,duration:7200,path:path);
  final correct=file('/测试电影 2026/Unresolved.English.2026.2160p.WEB-DL.mkv');
  expect(ContextQualifier.foreignTitleConflict(movie,correct),false);
  expect(ContextQualifier.qualify(movie,correct,[correct]).confirmed,true);
  final weak=file('/无关文件夹/Unrelated.English.2026.2160p.mkv');
  expect(ContextQualifier.qualify(movie,weak,[weak]).confirmed,false);
  final known=ContentItem.fromJson({...movie.toJson(),'originalTitle':'Actual Original'});
  expect(ContextQualifier.foreignTitleConflict(known,correct),false);
  expect(ContextQualifier.qualify(known,correct,[correct]).confirmed,true); // Unrecognized text is not a known other work.
  final explicit=ContentItem.fromJson({...known.toJson(),'providerIds':{'imdb':'tt1234567'}});
  final conflict=file('/测试电影 2026/Other.tt7654321.2026.mkv');expect(ContextQualifier.foreignTitleConflict(explicit,conflict),true);
  final episode=file('/测试电影/测试电影_S01E01_2026.mkv');
  expect(ContextQualifier.qualify(movie,episode,[episode]).confidence,'REJECT');
 });
 test('real Baxian unknown English fuses independent evidence, weak context cannot', () async {
  await ContextQualifier.load();
  final target=ContentItem.fromJson({...movie.toJson(),'title':'八仙！','runtimeMinutes':144});
  const name='All.Wishes.Come.True.2026.1080p.WEB-SCREENER.LEAKED.CLEAN.Chinese.DDP5.1.Audio.x264.CHS.mp4';
  ShareFile file(String source,{String filename=name,double duration=8597}) => ShareFile(share:ShareCandidate(shareId:'fixture',name:source,source:'site8'),id:filename,parentId:'parent',name:filename,size:4255290192,duration:duration,path:'/8丨x/$filename');
  final actual=file('八仙！ (2026)（1080P超清）【喜剧/动画/奇幻/冒险】正式版');
  expect(ContextQualifier.qualify(target,actual,[actual]).confirmed,true);
  final weak=file('电影合集',filename:'Unrelated.English.2026.1080p.WEB-DL.Chinese.mp4');
  expect(ContextQualifier.qualify(target,weak,[weak]).confirmed,false);
  final short=file('八仙！ (2026)',duration:5100);
  expect(ContextQualifier.qualify(target,short,[short]).confirmed,false);
  final episode=file('八仙！ (2026)',filename:'Unrelated.English.2026.S01E01.WEB-DL.Chinese.mp4');
  expect(ContextQualifier.qualify(target,episode,[episode]).confidence,'REJECT');
  final differentYear=file('八仙！ (2026)',filename:name.replaceAll('2026','2025'));
  expect(ContextQualifier.qualify(target,differentYear,[differentYear]).confidence,'REJECT');
  expect(ContextQualifier.qualify(target,actual,[actual, file('八仙！ (2026)',filename:'Other.Feature.2026.WEB-DL.Chinese.mp4')]).confirmed,false);
 });
 test('real Amma dirty parent and neutral foreign title retain HQ confirmation', () async {
  await ContextQualifier.load();
  final target=ContentItem.fromJson({...movie.toJson(),'title':'给阿嬷的情书','originalTitle':'Dear Grandma','runtimeMinutes':118,'providerIds':{'tmdb':'fixture','imdb':'tt1234567'}});
  const share=ShareCandidate(shareId:'amma',name:'给阿嬷的情书 (2026) [4K-HDR] [60FPS] [国语&原声] [内嵌简中]',source:'site7');
  ShareFile file(String name) => ShareFile(share:share,id:name,parentId:'parent',name:name,size:12286124106,duration:7010,path:'/G恠DＥ炪QI白勺яòò (2026)/$name');
  final actual=file('Out.of.the.Past.2026.2160p.WEB-DL.H265.HDR.DDP.mkv');
  final q=ContextQualifier.qualify(target,actual,[actual]);expect(q.confirmed,true);expect(q.tier,'HQ-A');
  final explicit=file('Out.of.the.Past.tt7654321.2026.2160p.WEB-DL.mkv');
  expect(ContextQualifier.qualify(target,explicit,[explicit]).confidence,'REJECT');
  final episode=file('Out.of.the.Past.2026.S01E01.2160p.WEB-DL.mkv');
  expect(ContextQualifier.qualify(target,episode,[episode]).confidence,'REJECT');
 });
 test('same-work quality renditions and neutral names inherit exact source runtime evidence', () async {
  await ContextQualifier.load();
  final target=ContentItem.fromJson({...movie.toJson(),'title':'给阿嬷的情书','runtimeMinutes':118});
  const share=ShareCandidate(shareId:'renditions',name:'给阿嬷的情书 (2026) 4K HDR SDR DV 普通话+潮汕话 中字',source:'site8');
  ShareFile file(String name,int size,{double duration=7116,String parent='G 給啨书'}) => ShareFile(share:share,id:name,parentId:'parent',name:name,size:size,duration:duration,path:'/$parent/$name');
  final files=[file('4K DV杜比视界 高码率.mkv',29524905545),file('4K HDR 高码率.mkv',23694820243),file('4K SDR 高码率.mkv',19239582297),file('4K.mkv',2543946785)];
  for(final f in files) expect(ContextQualifier.qualify(target,f,files).confirmed,true,reason:f.name);
  final languages=[file('[4K][潮汕话].mp4',5182071651),file('[4K][普通话].mp4',5178388641)];
  for(final f in languages) expect(ContextQualifier.qualify(target,f,languages).confirmed,true);
  final mixed=file('Dear.You.2026.1080p.H264.mkv',5682931662,parent:'G 给阿.MDQS 1080P');
  expect(ContextQualifier.qualify(target,mixed,[mixed]).confirmed,true);
  final nativeSource=ShareFile(share:const ShareCandidate(shareId:'native',name:'给阿嬷的情书 点击打开 给阿嬷的情书 第1集',source:'site2'),id:'native',parentId:'parent',name:mixed.name,size:mixed.size,duration:7117,path:mixed.path);
  expect(ContextQualifier.qualify(target,nativeSource,[nativeSource]).confirmed,true);
  final small=file('1080P.mp4',898355335,parent:'给阿嬷的情书');
  final sq=ContextQualifier.qualify(target,small,[...files,small]);
  expect(sq.confirmed,true);expect(sq.tier,'HQ-C');
  final unrelated=file('Other.Feature.2026.1080p.mkv',15000000000,duration:6300);
  expect(ContextQualifier.qualify(target,files.first,[...files,unrelated]).confirmed,false);
 });
 test('saved real Amma directory corpus qualifies every previous suspected without network', () async {
  await ContextQualifier.load();
  final rows=(jsonDecode(await File('test/fixtures/v243_amma_recall.json').readAsString()) as List).cast<Map>();
  final target=ContentItem.fromJson({...movie.toJson(),'title':'给阿嬷的情书','runtimeMinutes':118});
  ShareFile from(Map r) => ShareFile(share:ShareCandidate(shareId:'corpus',name:r['sourceTitle'],source:r['provider']),id:r['path'],parentId:'parent',name:r['filename'],path:r['path'],size:r['bytes'],duration:(r['duration'] as num).toDouble());
  final results=<Map<String,dynamic>>[];
  for(final row in rows) {
    final f=from(row);
    final siblings=rows.where((r)=>r['provider']==row['provider'] && r['sourceTitle']==row['sourceTitle'] && (r['path'] as String).split('/').take((r['path'] as String).split('/').length-1).join('/') == f.path.split('/').take(f.path.split('/').length-1).join('/')).map(from).toList();
    final q=ContextQualifier.qualify(target,f,siblings);
    results.add({'filename':f.name,'path':f.path,'provider':f.share.source,'before':row['disposition'],'after':q.confidence,'identity':q.identity,'main':q.main,'tier':q.tier,'reasons':q.reasons});

  }
  expect(results.where((r)=>r['before']=='suspected' && r['after']!='CONFIRMED').map((r)=>r['path']).toList(),isEmpty);
 });
 test('saved Department multi-English-rendition corpus is not a collection ambiguity', () async {
  await ContextQualifier.load();
  final rows=(jsonDecode(await File('test/fixtures/v243_department_recall.json').readAsString()) as List).cast<Map>();
  final target=ContentItem.fromJson({...movie.toJson(),'title':'一个部门的诞生','runtimeMinutes':109});
  ShareFile from(Map r) => ShareFile(share:ShareCandidate(shareId:'corpus',name:r['sourceTitle'],source:r['provider']),id:r['path'],parentId:'parent',name:r['filename'],path:r['path'],size:r['bytes'],duration:(r['duration'] as num).toDouble());
  final results=<Map<String,dynamic>>[];
  for(final row in rows) {
    final f=from(row);
    final siblings=rows.where((r)=>r['provider']==row['provider'] && r['sourceTitle']==row['sourceTitle'] && (r['path'] as String).split('/').take((r['path'] as String).split('/').length-1).join('/') == f.path.split('/').take(f.path.split('/').length-1).join('/')).map(from).toList();
    final q=ContextQualifier.qualify(target,f,siblings);
    results.add({'filename':f.name,'path':f.path,'provider':f.share.source,'before':row['disposition'],'after':q.confidence,'identity':q.identity,'main':q.main,'tier':q.tier,'reasons':q.reasons});

  }
  expect(results.where((r)=>r['before']=='suspected' && r['after']!='CONFIRMED').map((r)=>r['path']).toList(),isEmpty);
 });
 test('logical release presentation dedupes mirrors while retaining releases', () {
  ShareFile file(String id,String share,{int size=4255290192,String name='All.Wishes.2026.mp4'}) => ShareFile(share:ShareCandidate(shareId:share,name:'八仙！ (2026)',source:'site8'),id:id,parentId:'parent',name:name,size:size,duration:8597);
  final a=file('a','share1'),b=file('b','share2');
  expect(a.sameLogicalRelease(b),true);
  final decorated=ShareFile(share:const ShareCandidate(shareId:'mirror',name:'🗄 八仙！ (2026)',source:'site8'),id:'mirror',parentId:'mirror',name:a.name,size:a.size,duration:a.duration);
  expect(a.sameLogicalRelease(decorated),true);
  expect(a.sameLogicalRelease(file('c','share3',size:4255290193)),false);
  expect(a.sameLogicalRelease(file('d','share4',name:'All.Wishes.2026.2160p.mp4')),false);
 });
 test('partial provider outage does not masquerade as media connection failure', () {
  expect(MovieSession.sourcesUnavailable(['SUCCESS','TIMEOUT','COOLDOWN']),false);
  expect(MovieSession.sourcesUnavailable(['ZERO_RESULT','NETWORK_ERROR']),false);
  expect(MovieSession.sourcesUnavailable(['TIMEOUT','RATE_LIMITED','NOT_LAUNCHED']),true);
  expect(MovieSession.sourcesUnavailable(['NOT_LAUNCHED']),false);
 });
 test('profile intentions share one daily movie; completion affects only owner', () async {
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();final watch=MovieWatchStateStore(prefs),w=WatchlistStore(prefs,watch);
  await w.toggle('dad',movie);await w.toggle('mom',movie);
  expect(w.nextDue(DateTime.now())?.key,movie.key);
  await w.checked(movie,available:true,quality:'2160P');expect(w.hasNew('dad'),true);expect(w.hasNew('mom'),true);expect(w.nextDue(DateTime.now()),null);
  await watch.mark('dad',movie,true);expect(w.hasNew('dad'),false);expect(w.hasNew('mom'),true);
  await w.checked(movie,available:false);expect(w.nextDue(DateTime.now()),null);expect(w.nextDue(DateTime.now().add(const Duration(days:1,seconds:1)))?.key,movie.key);
  w.dispose();watch.dispose();
 });
 test('GC protects unowned artifacts and saves in progress', () {
  final row={'createdByLauncher':true,'state':'IDLE','lastUsed':DateTime.now().subtract(const Duration(days:31)).toIso8601String()};
  expect(QuarkWorkspace.collectable(row,DateTime.now()),true);
  for(final state in ['SAVING','EXTRACTING','UNKNOWN']) expect(QuarkWorkspace.collectable({...row,'state':state},DateTime.now()),false);
  for(final state in ['ACTIVE','PENDING_SERVER_TASK']) expect(QuarkWorkspace.collectable({...row,'state':state,'lastUsed':DateTime.now().subtract(const Duration(days:29)).toIso8601String()},DateTime.now()),false);
  expect(QuarkWorkspace.collectable({...row,'createdByLauncher':false},DateTime.now()),false);
  // Switched off while playing: after a month that is no playback any more.
  expect(QuarkWorkspace.collectable({...row,'state':'PLAYING'},DateTime.now()),true);
  expect(QuarkWorkspace.collectable({...row,'state':'PLAYING','lastUsed':DateTime.now().toIso8601String()},DateTime.now()),false);
 });
 test('TMDB trailer is official YouTube Trailer only and local language preferred', () {
  expect(TmdbMapper.trailerId({'videos':{'results':[{'site':'YouTube','type':'Trailer','official':true,'key':'abcdefghijk','iso_639_1':'en'},{'site':'YouTube','type':'Trailer','official':true,'key':'lmnopqrstuv','iso_639_1':'zh'}]}}),'lmnopqrstuv');
  expect(TmdbMapper.trailerId({'videos':{'results':[{'site':'YouTube','type':'Trailer','official':false,'key':'abcdefghijk'}]}}),null);
  expect(TmdbMapper.trailerId({'videos':{'results':[{'site':'YouTube','type':'Teaser','official':true,'key':'abcdefghijk','iso_639_1':'cn'}]}}),'abcdefghijk');
 });
 test('transport failure advances bounded backup without rejecting movie identity', () async {
   await ContextQualifier.load(); final bytes=FailoverBytes(), sources=fixture.RescueSources(false), inspector=FailoverInspector();
   final session=MovieSession('failover-fixture',fixture.movie,inspector,sources,bytes,fixture.Memory());
   final ready=Completer<void>(); session.addListener(() {if(session.resources.isNotEmpty && !ready.isCompleted)ready.complete();}); session.start();
   try { await ready.future.timeout(const Duration(seconds:2)); expect(bytes.attempts,['first','first','backup']); expect(session.defaultResource?.file.id,'backup');expect(session.state, isNot(MovieResourceState.noResource)); } finally {session.dispose();sources.close();bytes.close();}
 });


 test('Douban to trusted TMDB enrichment does not split watch intent and availability', () async {
   SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(await SharedPreferences.getInstance());final w=WatchlistStore(prefs,watch);
   final original=ContentItem.fromJson({...movie.toJson(),'id':'douban:1','providerIds':{'douban':'1'}});
   final enriched=ContentItem.fromJson({...original.toJson(),'providerIds':{'douban':'1','tmdb':'1'}});
   await w.toggle('dad',original);await w.checked(enriched,available:true);expect(w.hasNew('dad'),true);expect(w.items('dad').length,1);w.dispose();watch.dispose();
 });

 test('GC deletes only exact owned expired scope and retires its archive journal', () async {
  final api=WorkspaceApi(), storage=fixture.Memory(),token=Cancellation(); final workspace=QuarkWorkspace(api,storage);
  await workspace.createJob('movie',token,journalKey:'bound-journal');
  final registry=storage.data.values.firstWhere((r)=>r['jobs']!=null), row=(registry['jobs'] as Map)['scope'] as Map;
  row['state']='IDLE';row['lastUsed']=DateTime.now().subtract(const Duration(days:31)).toIso8601String();
  await workspace.collectOne(token);expect(api.deleted,1);expect(storage.data['bound-journal'],isEmpty);
 });
 test('GC: a folder deleted by hand, or one that fails, does not block the others', () async {
  final api=WorkspaceApi(), storage=fixture.Memory(); final workspace=QuarkWorkspace(api,storage);
  await workspace.createJob('movie',Cancellation());
  final key=storage.data.keys.firstWhere((k)=>storage.data[k]!['jobs']!=null);
  Map jobs()=>storage.data[key]!['jobs'] as Map;
  final old=DateTime.now().subtract(const Duration(days:31)).toIso8601String();
  final row={...jobs()['scope'] as Map,'state':'IDLE','lastUsed':old};
  storage.data[key]!['jobs']={'removed':{...row,'fid':'removed','name':'job_1'},'user-file':{...row,'fid':'user-file','name':'job_2'},'scope':row};
  await workspace.collectOne(Cancellation());
  expect(jobs().keys,['user-file','scope']);expect(api.deleted,0);
  await workspace.collectOne(Cancellation()); // name no longer matches: kept, tried again tomorrow
  expect(jobs().keys,['user-file','scope']);expect(api.deleted,0);
  await workspace.collectOne(Cancellation());
  expect(jobs().keys,['user-file']);expect(api.deleted,1);
 });
 test('GC ownership mismatch never deletes even matching basename', () async {
  final api=WorkspaceApi(), storage=fixture.Memory(),token=Cancellation(); final workspace=QuarkWorkspace(api,storage);
  await workspace.createJob('movie',token);final registry=storage.data.values.firstWhere((r)=>r['jobs']!=null), row=(registry['jobs'] as Map)['scope'] as Map;
  row['state']='IDLE';row['lastUsed']=DateTime.now().subtract(const Duration(days:31)).toIso8601String();api.wrongParent=true;
  await workspace.collectOne(token);expect(api.deleted,0);
 });

}
