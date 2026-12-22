import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'final_resolver_test.dart' as f;
const dv=ShareCandidate(shareId:'dv-upgrade',name:'嫁金钗 2026 4K DV');
const backupDv = ShareCandidate(shareId:'backup-dv',name:'嫁金钗 2026 4K DV');
class UpgradeApi extends base.Api {
 bool rotate = false;
 bool dual=false,offline=false;
 int size(String share,int ep)=>ep!=26?6000000000:((share==dv.shareId?5.51:share==backupDv.shareId?5.35:1.35)*1073741824).round();
 String name(String share,int ep)=>'S01E$ep.4K.${share==dv.shareId||share==backupDv.shareId||ep!=26?'DV':'SDR'}.mkv';
 @override Future<SerialDirectoryListing> listSerialDirectory(ShareCandidate s,String parent,String path,Cancellation t,{int maxPages=4})async {if(offline)throw const PlaybackFailure('NETWORK_TIMEOUT');return SerialDirectoryListing([
 for(var ep=26;ep<=30;ep++)ShareFile(share:s,id:'episode$ep',parentId:parent,name:name(s.shareId,ep),path:'$path/${name(s.shareId,ep)}',size:size(s.shareId,ep),duration:3000,videoWidth:3840)]);}
 @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation t,{Map<String,dynamic>? body,Map<String,String> params=const{}})async{
 final result=await super.archiveApi(path,t,body:body,params:params);
 if(path=='share/sharepage/save'){
 final ep=int.parse((body!['fid_list'] as List).single.toString().substring(7)),parent=body['to_pdir_fid'] as String,s=body['pwd_id'] as String;
 final old=owned[parent]!.last;owned[parent]![owned[parent]!.length-1]=ShareFile(share:old.share,id:old.id,parentId:parent,name:name(s,ep),size:size(s,ep),duration:3000,accountOwned:true);
 }
 return result;
 }
}
class Sources implements SearchProvider {
 final UpgradeApi api;Sources(this.api);@override String get id=>'fixture';
 @override Future<List<SearchResource>> search(SearchQuery q,{Cancellation? cancellation})async=>[
 for(final s in [base.share,if(api.dual)dv,if(api.rotate)backupDv])SearchResource(title:s.name,shareUrl:Uri.parse('https://pan.quark.cn/s/${s.shareId}'),providerId:id)];
}
class ControlledReady extends MediaReadiness {
 bool timeoutLargeDv=false;
 bool fail=false;Completer<void>? entered,gate;
 @override Future<void> verify(ResolvedMedia m,Cancellation t)async{
 if(entered!=null&&!entered!.isCompleted)entered!.complete();await gate?.future;t.check();if(timeoutLargeDv && m.file.size == (5.51*1073741824).round())throw const PlaybackFailure('NETWORK_TIMEOUT');if(fail)throw const PlaybackFailure('MEDIA_HEADER_INVALID');m.verifiedPrefix=Uint8List(4096);
 }
}
class Owner extends base.Controller {
 final ControlledReady check=ControlledReady();bool playing=false;
 Owner(SharedPreferences p,MovieWatchStateStore w,UpgradeApi a,ResourceDiscoveryStorage memory):super(p,w,a,memory,source:Sources(a));
 @override ControlledReady get mediaReadiness=>check;
 @override bool smartMediaPlaying(String id)=>playing;
}
Future<void> settle(SmartPreparationService s)async{
 for(var i=0;i<300;i++){await Future<void>.delayed(const Duration(milliseconds:2));await s.batch?.completion;if(s.batch?.running!=true&&s.selectedMedia.length>=5)return;}
 fail('bounded queue did not settle');
}
void main(){TestWidgetsFlutterBinding.ensureInitialized();
 for(final failReady in [false,true])test('26 upgrade ${failReady?'verification failure retains fallback':'publishes atomically and retains watch progress'}; 27-30 unchanged',()async{
 SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),memory=f.Memory(),api=UpgradeApi();
 await memory.write('${QuarkWorkspace.registryKey}:fixture-account',{'rootFid':'root','jobs':{}});
 final watch=MovieWatchStateStore(prefs),owner=Owner(prefs,watch,api,memory),store=EpisodeBindingStore(prefs),smart=SmartPreparationService(owner,base.work,store);
 await smart.prepare(slot:'1:26');await smart.onWatch('watch',1,300000);await settle(smart);
 final original=smart.selectedMedia['1:26']!,before={for(final e in smart.selectedMedia.entries)e.key:e.value.identity.id};
 final binding=store.load(base.work.key).single,unit=EpisodeProjection.fromBinding(binding).units.singleWhere((u)=>u.locator.episodes.single==26);
 final progress=SerialProgressContext.forFile(profile:store.profile,content:base.work,file:original,binding:binding,unit:unit);
 await watch.recordSerial(progress,positionMs:600000,durationMs:3000000,resourceId:original.identity.id);
 owner.playing=true;api.dual=true;await smart.discover();await smart.batch?.completion;
 expect(smart.choices['1:26']!.selected.source,startsWith(dv.shareId));expect(api.saves,5);expect(smart.sampleReady,true);
 owner.check.fail=failReady;owner.check.entered=Completer<void>();owner.check.gate=Completer<void>();owner.playing=false;
 final next=smart.afterPlayback(smart.plan!.revision);await owner.check.entered!.future;
 expect(smart.selectedMedia['1:26']!.identity.id,original.identity.id);expect(store.load(base.work.key).single.preparedSlots.keys,contains(original.identity.id));
 api.offline=true;await smart.discover();api.offline=false;expect(smart.discoveryComplete,false);expect(smart.phase,'媒体验证中');expect(smart.selectedMedia['1:26']!.identity.id,original.identity.id);
 owner.check.gate!.complete();await next;await smart.batch?.completion;
 expect(api.saves,6);
 if(failReady){expect(smart.selectedMedia['1:26']!.identity.id,original.identity.id);expect(smart.upgradeStatus('1:26'),contains('保留'));}
 else {expect(smart.selectedMedia['1:26']!.identity.id,isNot(original.identity.id));expect(smart.preparedCandidates['1:26']!.dv,true);}
 for(var ep=27;ep<=30;ep++)expect(smart.selectedMedia['1:$ep']!.identity.id,before['1:$ep']);
 expect(EpisodeProjection.fromBinding(store.load(base.work.key).single).units.length,5);expect(watch.getSerial(progress)?.positionMs,600000);
 expect(api.owned.values.expand((v)=>v).any((v)=>v.identity.id==original.identity.id),true);
 await smart.discover();await Future<void>.delayed(Duration.zero);await smart.batch?.completion;expect(api.saves,6);smart.suspend();await smart.batch?.completion;owner.dispose();
 });

 test('a timed-out DV upgrade reuses its receipt and then rotates to independent DV', () async {
   SharedPreferences.setMockInitialValues({});
   final prefs = await SharedPreferences.getInstance(), memory = f.Memory(), api = UpgradeApi();
   await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid':'root','jobs':{}});
   final owner = Owner(prefs, MovieWatchStateStore(prefs), api, memory);
   final smart = SmartPreparationService(owner, base.work, EpisodeBindingStore(prefs));
   try {
     await smart.prepare(slot:'1:26');
     await smart.onWatch('watch',1,300000);
     await settle(smart);
     owner.playing = true;
     api.dual = api.rotate = true;
     await smart.discover();
     await smart.batch?.completion;
     owner.check.timeoutLargeDv = true;
     owner.playing = false;
     await smart.afterPlayback(smart.plan!.revision);
     final deadline = Stopwatch()..start();
     while (deadline.elapsed < const Duration(seconds: 5) &&
         smart.preparedCandidates['1:26']?.source.startsWith(backupDv.shareId) != true) {
       await Future<void>.delayed(const Duration(milliseconds: 10));
     }
     expect(smart.preparedCandidates['1:26']!.source, startsWith(backupDv.shareId));
     expect(api.saves, 7);
     expect(smart.upgradeStatus('1:26'), contains('已升级'));
   } finally {
     smart.suspend();
     await smart.batch?.completion;
     owner.dispose();
   }
 });
}