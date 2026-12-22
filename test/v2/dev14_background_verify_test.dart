import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/playback_priority.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'dev9_upgrade_integration_test.dart' as upgrade;
import 'final_resolver_test.dart' as f;
class PressuredApi extends upgrade.UpgradeApi {
 void Function()? release;
 void Function()? onSave;
 @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation t,{Map<String,dynamic>? body,Map<String,String> params=const{}})async{
 final result=await super.archiveApi(path,t,body:body,params:params);
 if(path=='share/sharepage/save'){onSave?.call();if(onSave==null&&saves==2)release=PlaybackPriority.shared.begin();}
 return result;
 }
}
class CountReady extends upgrade.ControlledReady {int calls=0;@override Future<void> verify(ResolvedMedia m,Cancellation t)async{calls++;return super.verify(m,t);}}
class CountOwner extends upgrade.Owner { @override final CountReady check=CountReady();CountOwner(super.p,super.w,super.a,super.memory); }
void main(){TestWidgetsFlutterBinding.ensureInitialized();test('background supplement VERIFY waits during foreground buffering, then resumes without another save',()async{
 SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),memory=f.Memory(),api=PressuredApi();await memory.write('${QuarkWorkspace.registryKey}:fixture-account',{'rootFid':'root','jobs':{}});
 final watch=MovieWatchStateStore(prefs),owner=CountOwner(prefs,watch,api,memory),s=SmartPreparationService(owner,base.work,EpisodeBindingStore(prefs));
 try{
 await s.prepare(slot:'1:26');await s.onWatch('watch',1,300000);
 for(var i=0;i<200&&api.release==null;i++)await Future<void>.delayed(const Duration(milliseconds:2));
 expect(api.release,isNotNull);await Future<void>.delayed(const Duration(milliseconds:30));expect(owner.check.calls,1);
 api.release!();await upgrade.settle(s);expect(api.saves,5);expect(owner.check.calls,5);
 }finally{api.release?.call();s.suspend();await s.batch?.completion;owner.dispose();}
 });
 test('explicit work A exited before cloud result never bypasses work B playback protection',()async{
 SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),memory=f.Memory(),api=PressuredApi();await memory.write('${QuarkWorkspace.registryKey}:fixture-account',{'rootFid':'root','jobs':{}});
 final watch=MovieWatchStateStore(prefs),owner=CountOwner(prefs,watch,api,memory),s=SmartPreparationService(owner,base.work,EpisodeBindingStore(prefs)),view=Object();
 s.attachView(view);api.onSave=(){s.detachView(view);api.release=PlaybackPriority.shared.begin();};
 final work=s.prepare(slot:'1:26');
 try{
 for(var i=0;i<200&&api.release==null;i++)await Future<void>.delayed(const Duration(milliseconds:2));
 expect(api.release,isNotNull);await Future<void>.delayed(const Duration(milliseconds:30));expect(owner.check.calls,0);
 api.release!();await work;await s.batch?.completion;expect(api.saves,1);expect(s.sampleReady,true);
 }finally{api.release?.call();s.suspend();await work;await s.batch?.completion;owner.dispose();}
 });
}
