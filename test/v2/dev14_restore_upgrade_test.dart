import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'dev9_upgrade_integration_test.dart' as upgrade;
import 'final_resolver_test.dart' as f;
void main(){TestWidgetsFlutterBinding.ensureInitialized();
 for(final manual in [false,true])test('manual=$manual restored completed HDR does not override cached material DV upgrade',()async{
 SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),memory=f.Memory(),api=upgrade.UpgradeApi();
 await memory.write('${QuarkWorkspace.registryKey}:fixture-account',{'rootFid':'root','jobs':{}});
 final watch=MovieWatchStateStore(prefs),owner=upgrade.Owner(prefs,watch,api,memory),store=EpisodeBindingStore(prefs),s=SmartPreparationService(owner,base.work,store);
 await s.prepare(slot:'1:26');await s.batch?.completion;s.suspend();
 final entry=memory.data.entries.singleWhere((e)=>e.key.startsWith('smart-prepare:v2:'));
 final rows=entry.value['candidates'] as List;
 if(manual)(entry.value['plan'] as Map)['manualChoices']={'1:26':s.choices['1:26']!.selected.file};
 final old=rows.cast<Map>().firstWhere((v)=>v['slot']=='1:26');
 rows.add({...old,'source':'new-dv','file':'new-dv-fid','label':'嫁金钗/4K DV 高码率/S01E26.mkv','bytes':6000000000,'seconds':3000,'state':'verified','complete':true});
 final restored=SmartPreparationService(owner,base.work,store)..suspend();
 try{await restored.restore();expect(restored.selectedMedia['1:26'],isNotNull);expect(restored.choices['1:26']!.selected.file,manual?s.choices['1:26']!.selected.file:'new-dv-fid');expect(api.saves,1);}finally{restored.suspend();owner.dispose();}
 });
}
