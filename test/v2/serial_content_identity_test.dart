import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_content_identity.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/widgets/discovery_widgets.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'v244_episodic_test.dart' show file,share;

class LocalIdentityStorage extends ResourceDiscoveryStorage {
  @override Future<Map<String,dynamic>?> read(String k)async=>null;
  @override Future<Map<String,dynamic>?> readCritical(String k)async=>null;
}
class LocalIdentityQuark extends QuarkShareResolver {
  @override Future<SerialDirectoryListing> listSerialDirectory(ShareCandidate s,String fid,String path,Cancellation t,{int maxPages=4})async=>
    SerialDirectoryListing([file('01.mkv',path:'/同名剧集/01.mkv')]);
}
class LocalIdentityPlayback extends PlaybackController {
  LocalIdentityPlayback(super.p,super.w);
  @override final quark=LocalIdentityQuark();
  @override final discoveryStorage=LocalIdentityStorage();
}

// Exercise the real trailer-only adapter too: it historically discarded the
// matched TV ID when native detail supplied no cross-provider identity.
class MatchedIdentityMetadata extends DiscoveryService {
  final bool matched;
  MatchedIdentityMetadata(this.matched);
  @override bool get hasCredential=>true;
  @override Future<ContentItem> enrich(ContentItem native)async=>matched
      ? native.fillMissing(item('tmdb:tv:289080',{'tmdb':'289080'})) : native;
}
final tenFiles=[for(var n=1;n<=10;n++)file(
  '${n.toString().padLeft(2,'0')}.${n>=5 && n<=8?'mp3':'mkv'}')];
class TenIdentityStorage extends LocalIdentityStorage {
  @override Future<Map<String,dynamic>?> read(String key)async {
    for(final f in tenFiles.where((f)=>f.name.endsWith('.mp3'))) {
      if(key=='serial.manual-video.v1:${f.identity.id}')
        return {'size':f.size,'name':f.name,'parent':f.parentId,'modified':null,'container':'MP4'};
    }
    return null;
  }
}
class TenIdentityQuark extends QuarkShareResolver {
  @override Future<SerialDirectoryListing> listSerialDirectory(ShareCandidate s,String fid,String path,Cancellation t,{int maxPages=4})async=>SerialDirectoryListing(tenFiles);
}
class TenIdentityPlayback extends PlaybackController {
  TenIdentityPlayback(super.p,super.w);
  @override final quark=TenIdentityQuark();
  @override final discoveryStorage=TenIdentityStorage();
}

ContentItem item(String id,Map<String,String> ids,{bool tv=true})=>ContentItem(
  id:id,title:'同名剧集',isTv:tv,overview:'',date:'2026',providerIds:ids);
Future<void> bind(EpisodeBindingStore store,ContentItem item)async=>store.save(item.key,[
  EpisodeSourceBinding(contentKey:item.key,kind:'tv',share:share,directoryFid:'ordinary',directoryPath:'/同名剧集',
    confirmed:true,active:true,snapshot:[EpisodeSnapshotFile(file('01.mkv',path:'/同名剧集/01.mkv'))])]);
void main(){
  setUp(()=>SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'}));
  for(final matched in [true,false]) {
    testWidgets('native popular/search detail retains matched identity without trailer: $matched',(tester)async{
      await tester.binding.setSurfaceSize(const Size(1920,1080));
      final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad');
      final canonical=item('tmdb:tv:289080',{'tmdb':'289080'});
      final b=EpisodeSourceBinding(contentKey:canonical.key,kind:'tv',share:share,directoryFid:'season',directoryPath:'/测试剧集/Season 1',
        confirmed:true,active:true,lastRefresh:DateTime.now(),complete:true,snapshot:tenFiles.map(EpisodeSnapshotFile.new).toList());
      await store.save(canonical.key,[b]);
      final watch=MovieWatchStateStore(prefs); final people=Personalization(prefs),metadata=MatchedIdentityMetadata(matched),playback=TenIdentityPlayback(prefs,watch);
      final first=SerialProgressContext.forFile(profile:'dad',content:canonical,file:tenFiles.first,binding:b,unit:EpisodeProjection.fromBinding(b).units.first);
      final third=SerialProgressContext.forFile(profile:'dad',content:canonical,file:tenFiles[2],binding:b,unit:EpisodeProjection.fromBinding(b).units[2]);
      await watch.markSerial(first,true);await watch.recordSerial(third,positionMs:893043,durationMs:2725056,resourceId:tenFiles[2].identity.id);
      final beforeWatch=prefs.getString('serial-watch-v1'),beforeBinding=prefs.getString(store.key(canonical.key));
      final native=item('douban:37296949',{'douban':'37296949'});
      // Before the fix the real adapter returned native unchanged (no trailer).
      expect((await metadata.trailerDetail(native)).providerIds['tmdb'],isNull);
      await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:watch),
        ChangeNotifierProvider.value(value:people),ChangeNotifierProvider<DiscoveryService>.value(value:metadata),
        ChangeNotifierProvider<PlaybackController>.value(value:playback)],child:MaterialApp(home:Scaffold(body:
          MediaDetails(media:native,loadDetail:(_)async=>native,feedback:(_)async{})))));
      await tester.pumpAndSettle();
      final serial=tester.widget<SerialContentPage>(find.byType(SerialContentPage));
      expect(serial.content.key,matched?canonical.key:native.key);
      if(matched) {
        for(var n=1;n<=10;n++)expect(find.text('${n.toString().padLeft(2,'0')}${n==1?' ✓':''}'),findsOneWidget);
      } else { expect(find.text('尚未选择夸克片源'),findsOneWidget); }
      expect(prefs.getString('serial-watch-v1'),beforeWatch);
      expect(prefs.getString(store.key(canonical.key)),beforeBinding);
      expect(store.load(native.key),isEmpty);
      await tester.pumpWidget(const SizedBox());await tester.pump();
      playback.dispose();metadata.dispose();people.dispose();watch.dispose();
      await tester.binding.setSurfaceSize(null);
    });
  }
  test('popular provider entry restores search binding, checkpoint and watched identity without migration',()async{
    final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad'),watch=MovieWatchStateStore(prefs);
    final search=item('tmdb:tv:289080',{'tmdb':'289080'});await bind(store,search);
    final b=store.load(search.key).single;
    final p=SerialProgressContext.forFile(profile:'dad',content:search,file:b.snapshot.single.file,binding:b);
    final lease=await watch.beginSerialPlayback(p);
    await watch.recordSerial(p,positionMs:199000,durationMs:1000000,resourceId:b.snapshot.single.file.identity.id,expectedProgramRevision:lease);
    final before={for(final k in prefs.getKeys())k:prefs.get(k)};
    final popular=item('douban:example',{'douban':'example','tmdb':'289080'});
    final resolved=resolveBoundSerialContent(popular,store,watch);
    expect(resolved.key,search.key);expect(resolved.providerIds['douban'],'example');
    final restored=store.load(resolved.key).single;
    final context=SerialProgressContext.forFile(profile:'dad',content:resolved,file:restored.snapshot.single.file,binding:restored);
    expect(context.key,p.key);expect(watch.getSerial(context)!.positionMs,199000);
    await watch.markSerial(context,true);
    expect(MovieWatchStateStore(prefs).isSerialWatched(p),true);
    expect(resolveBoundSerialContent(popular,store,MovieWatchStateStore(prefs)).key,search.key);
    expect(store.load(popular.key),isEmpty);
    expect(before.keys.toSet().difference(prefs.getKeys()),isEmpty);
    watch.dispose();
  });
  testWidgets('popular detail resolves async metadata to existing search binding and continue action',(tester)async{
    await tester.binding.setSurfaceSize(const Size(1920,1080));
    final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad'),watch=MovieWatchStateStore(prefs);
    final search=item('tmdb:tv:289080',{'tmdb':'289080'});await bind(store,search);
    final b=store.load(search.key).single;
    final p=SerialProgressContext.forFile(profile:'dad',content:search,file:b.snapshot.single.file,binding:b);
    await watch.recordSerial(p,positionMs:199000,durationMs:1000000,resourceId:b.snapshot.single.file.identity.id);
    final people=Personalization(prefs),metadata=DiscoveryService(),playback=LocalIdentityPlayback(prefs,watch);
    final load=Completer<ContentItem>();
    await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:watch),
      ChangeNotifierProvider.value(value:people),ChangeNotifierProvider<DiscoveryService>.value(value:metadata),
      ChangeNotifierProvider<PlaybackController>.value(value:playback)],child:MaterialApp(home:Scaffold(body:
        MediaDetails(media:item('douban:37296949',{'douban':'37296949'}),loadDetail:(_)=>load.future,feedback:(_)async{})))));
    await tester.pump();
    expect(tester.widget<SerialContentPage>(find.byType(SerialContentPage)).content.key,'douban:37296949');
    load.complete(item('douban:37296949',{'douban':'37296949','tmdb':'289080'}));
    await tester.pumpAndSettle();
    expect(tester.widget<SerialContentPage>(find.byType(SerialContentPage)).content.key,search.key);
    expect(find.text('继续观看'),findsOneWidget);
    expect(watch.getSerial(p)!.positionMs,199000);expect(store.load('douban:37296949'),isEmpty);
    await tester.pumpWidget(const SizedBox());await tester.pump();
    playback.dispose();metadata.dispose();people.dispose();watch.dispose();
    await tester.binding.setSurfaceSize(null);
  });
  test('same ID works without progress; same title alone, conflicting IDs, movies and other profile do not join',()async{
    final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad'),watch=MovieWatchStateStore(prefs);
    await bind(store,item('tmdb:tv:42',{'tmdb':'42'}));
    final shared=item('douban:known',{'tmdb':'42','douban':'known'});
    expect(resolveBoundSerialContent(shared,store,watch).key,'tmdb:tv:42');
    for(final incoming in [item('douban:unknown',{'douban':'unknown'}),item('tmdb:tv:43',{'tmdb':'43'}),item('tmdb:movie:42',{'tmdb':'42'},tv:false)])
      expect(resolveBoundSerialContent(incoming,store,watch).key,incoming.key);
    expect(resolveBoundSerialContent(shared,EpisodeBindingStore(prefs,profile:'child'),watch).key,shared.key);
    watch.dispose();
  });
  test('multiple confirmed identities, explicit reset and existing direct binding never silently consolidate',()async{
    final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad'),watch=MovieWatchStateStore(prefs);
    await bind(store,item('tmdb:tv:42',{'tmdb':'42'}));
    await bind(store,item('douban:known',{'douban':'known'}));
    final incoming=item('list:third',{'tmdb':'42','douban':'known'});
    final before={for(final k in prefs.getKeys())k:prefs.get(k)};
    expect(resolveBoundSerialContent(incoming,store,watch).key,incoming.key);
    final direct=item('douban:known',{'tmdb':'42','douban':'known'});
    expect(resolveBoundSerialContent(direct,store,watch).key,direct.key);
    // Returning to an explicitly released canonical binding keeps that key;
    // its existing reset flag still suppresses playback and recommendation.
    await prefs.remove(store.key('douban:known'));
    await prefs.setBool('serial.selection-reset.v1:${jsonEncode(['dad','tmdb:tv:42'])}',true);
    expect(resolveBoundSerialContent(incoming,store,watch).key,'tmdb:tv:42');
    expect(prefs.getBool('serial.selection-reset.v1:${jsonEncode(['dad','tmdb:tv:42'])}'),true);
    expect(before[store.key('tmdb:tv:42')],prefs.get(store.key('tmdb:tv:42')));
    watch.dispose();
  });
}

