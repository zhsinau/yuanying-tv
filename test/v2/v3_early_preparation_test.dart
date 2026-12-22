import 'package:flauncher/playback/local_range_proxy.dart';
import 'dart:async';import 'dart:io';
import 'package:flutter_test/flutter_test.dart';import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/smart_preparation.dart';import 'package:flauncher/playback/smart_preparation_service.dart';import 'package:flauncher/playback/episode_binding.dart';import 'package:flauncher/playback/movie_watch_state.dart';import 'package:flauncher/playback/resource.dart';import 'package:flauncher/playback/pansou.dart';import 'package:flauncher/playback/search_provider.dart';import 'package:flauncher/playback/quark_workspace.dart';
import 'smart_prepare_integration_test.dart' as base;import 'final_resolver_test.dart' as f;
const first=ShareCandidate(shareId:'early-main',name:'嫁金钗 2026 4K DV 高码');
const later=ShareCandidate(shareId:'early-backup',name:'嫁金钗 2026 4K DV 高码');
class Source implements SearchProvider {@override String get id=>'fixture';@override Future<List<SearchResource>> search(SearchQuery q,{Cancellation? cancellation})async=>[for(final s in [first,later])SearchResource(title:s.name,shareUrl:s.uri,providerId:id)];}
class Api extends base.Api {
 final second=Completer<void>();final readingSecond=Completer<void>();int firstBytes=6000000000;bool headerFailure=false,loseReceipt=false, switchAccountDuringRead=false;
 @override Future<Map<String,dynamic>> archiveSubmission(String path,Cancellation t,Map<String,dynamic> body)async{
   final result=await super.archiveSubmission(path,t,body);
   if(loseReceipt && path=='share/sharepage/save')throw const SocketException('fixture lost receipt');
   return result;
 }
 @override Future<SerialDirectoryListing> listSerialDirectory(ShareCandidate s,String parent,String path,Cancellation t,{int maxPages=4})async{
  if(s.shareId==later.shareId){if(!readingSecond.isCompleted)readingSecond.complete();void stop(){if(!second.isCompleted)second.complete();}t.attach(stop);try{await second.future;t.check();}finally{t.detach(stop);}}
  if(switchAccountDuringRead)account='other-account';
  return SerialDirectoryListing([ShareFile(share:s,id:'episode10',parentId:parent,name:'S01E10.mkv',path:'$path/S01E10.mkv',size:s.shareId==first.shareId?firstBytes:8000000000,videoWidth:3840,duration:2700),ShareFile(share:s,id:'episode11',parentId:parent,name:'S01E11.mkv',path:'$path/S01E11.mkv',size:6000000000,videoWidth:3840,duration:2700)]);
 }
}
class HeldReady extends base.Ready {
 final started=Completer<void>(),release=Completer<void>();
 @override Future<void> verify(ResolvedMedia media,Cancellation token)async{
  if(!started.isCompleted)started.complete();await release.future;token.check();await super.verify(media,token);
 }
}
class HeldController extends base.Controller {
 final HeldReady held;
 HeldController(super.preferences,super.watch,super.api,super.memory,this.held):super(source:Source());
 @override HeldReady get mediaReadiness=>held;
}
Future<({base.Controller controller,SmartPreparationService smart,Api api,f.Memory memory,Object owner})> fixture({HeldReady? held})async{
 SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),api=Api(),memory=f.Memory();await memory.write('${QuarkWorkspace.registryKey}:fixture-account',{'rootFid':'root','jobs':{}});
 final c=held==null?base.Controller(prefs,MovieWatchStateStore(prefs),api,memory,source:Source()):HeldController(prefs,MovieWatchStateStore(prefs),api,memory,held);final s=SmartPreparationService(c,base.work,EpisodeBindingStore(prefs));final owner=Object();s.attachView(owner);return(controller:s.service as base.Controller,smart:s,api:api,memory:memory,owner:owner);
}
Future<void> until(bool Function() test)async{for(var i=0;i<100&&!test();i++)await pumpEventQueue();expect(test(),true);}
void main(){TestWidgetsFlutterBinding.ensureInitialized();
 test('DV thresholds, chosen target, quality declarations and ZIP single identity',(){
  SmartCandidate c(int size,{String label='4K DV',String slot='1:10',bool zip=false,bool complete=true})=>SmartCandidate(source:'s',file:'f',slot:slot,label:label,bytes:size,width:3840,zip:zip,complete:complete,state:EvidenceState.verified);
  expect(EarlyDvPreparation.qualifies(c(4900000000),'1:10'),false);expect(EarlyDvPreparation.qualifies(c(5000000000),'1:10'),true);expect(EarlyDvPreparation.qualifies(c(5500000000,zip:true),'1:10'),true);
  expect(EarlyDvPreparation.qualifies(c(8000000000,label:'4K HDR'),'1:10'),false);expect(EarlyDvPreparation.qualifies(c(8000000000,label:'4K DV 全集'),'1:10'),false);expect(EarlyDvPreparation.qualifies(c(6000000000,complete:false),'1:10'),false);expect(EarlyDvPreparation.qualifies(c(6000000000),'1:1'),false);
 });
 test('target10 becomes playable before full search ends; later8GB retained without duplicate save',()async{
  final x=await fixture();final scan=x.smart.discover(owner:x.owner,prepareEpisode:10);await x.api.readingSecond.future;
  await until(()=>x.smart.sampleReady);expect(x.smart.discovering,true);expect(x.api.saves,1);expect(x.smart.plan!.target,'1:10');expect(x.smart.plan!.watch.confirmed,false);
  x.api.second.complete();await scan;expect(x.smart.choices.keys.toSet(),{'1:10','1:11'});expect(x.smart.choices['1:10']!.selected.bytes,8000000000);expect(x.smart.choices['1:10']!.backups.length,1);expect(x.api.saves,1);expect(x.smart.preparedCandidates['1:10']!.bytes,6000000000);expect(x.smart.sampleReady,true);
  x.smart.detachView(x.owner);x.controller.dispose();
 });
 test('page/read cancellation does not cancel a submitted legitimate sample',()async{
  final x=await fixture();final scan=x.smart.discover(owner:x.owner,prepareEpisode:10);await x.api.readingSecond.future;await until(()=>x.smart.sampleReady);
  x.smart.detachView(x.owner);await scan;expect(x.smart.selectedMedia.containsKey('1:10'),true);expect(x.api.saves,1);expect(x.smart.pageDiscovery.running,false);expect(x.memory.data.keys.any((k)=>k.startsWith('serial-video-save:')),true);x.controller.dispose();
 });
 test('read-only discovery cannot trigger preparation, even with eligible DV',()async{
  final x=await fixture();x.api.second.complete();await x.smart.discover(owner:x.owner);expect(x.api.saves,0);expect(x.smart.plan,isNull);expect(x.smart.choices.length,2);x.smart.detachView(x.owner);x.controller.dispose();
 });
 test('exit cancels discovery while in-flight verification and its receipt complete safely',()async{
  final x=await fixture(held:HeldReady());
  final actual=(x.controller as HeldController).held;
  final scan=x.smart.discover(owner:x.owner,prepareEpisode:10);
  await actual.started.future;expect(x.api.saves,1);expect(x.smart.batch!.token.cancelled,false);
  x.smart.detachView(x.owner);await scan;expect(x.smart.batch!.token.cancelled,false);
  actual.release.complete();await x.smart.batch!.completion;expect(x.smart.sampleReady,true);expect(x.api.saves,1);x.controller.dispose();
 });
 test('lost save receipt remains UNKNOWN and does not resubmit; full discovery continues',()async{
  final x=await fixture();x.api.loseReceipt=true;
  final scan=x.smart.discover(owner:x.owner,prepareEpisode:10);await x.api.readingSecond.future;
  // Shares are read concurrently now: the second read can start before the first share's early batch exists.
  await until(()=>x.smart.batch!=null);await x.smart.batch!.completion;expect(x.api.saves,1);expect(x.smart.sampleReady,false);
  expect(x.memory.data.values.any((j)=>j['saveSubmitted']==true && j['saveTask']==null),true);
  x.api.second.complete();await scan;expect(x.smart.choices.length,2);expect(x.api.saves,1);x.smart.detachView(x.owner);x.controller.dispose();
 });

 test('account change during directory read invalidates early preparation intent',()async{
  final x=await fixture();x.api.switchAccountDuringRead=true;x.api.second.complete();
  await x.smart.discover(owner:x.owner,prepareEpisode:10);expect(x.api.saves,0);expect(x.smart.plan,isNull);
  await x.smart.restore();await x.smart.discover(owner:x.owner);expect(x.api.saves,0);expect(x.smart.plan,isNull);
  x.smart.detachView(x.owner);x.controller.dispose();
 });

}
