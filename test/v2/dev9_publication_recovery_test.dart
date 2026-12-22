import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/widgets/preparation_progress.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'dev9_upgrade_integration_test.dart' as upgrade;
import 'final_resolver_test.dart' as f;
class InterruptedMemory extends f.Memory {
 bool interrupt=false;
 @override Future<void> write(String key,Map<String,dynamic> value)async{
 if(interrupt&&key.startsWith('smart-prepare:')&&value['publication']==null&&jsonEncode(value['media']).contains('.DV.'))throw StateError('fixture interrupted final plan write');
 await super.write(key,value);
 }
}
void main(){TestWidgetsFlutterBinding.ensureInitialized();
 test('verified publication journal repairs interruption without resave or duplicate episode',()async{
 SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),memory=InterruptedMemory(),api=upgrade.UpgradeApi();
 await memory.write('${QuarkWorkspace.registryKey}:fixture-account',{'rootFid':'root','jobs':{}});
 final owner=upgrade.Owner(prefs,MovieWatchStateStore(prefs),api,memory),store=EpisodeBindingStore(prefs),smart=SmartPreparationService(owner,base.work,store);
 await smart.prepare(slot:'1:26');final old=smart.selectedMedia['1:26']!.identity.id;
 api.dual=true;await smart.discover();memory.interrupt=true;
 await smart.prepare(slot:'1:26');
 expect(smart.batch!.error,contains('任务记录保存失败'));expect(api.saves,2);expect(store.load(base.work.key).single.snapshot.single.file.identity.id,isNot(old));
 final saved=await memory.readCritical(smart.key);expect(saved!['publication'],isNotNull);
 smart.suspend();memory.interrupt=false;final restored=SmartPreparationService(owner,base.work,store);await restored.restore();await Future<void>.delayed(Duration.zero);await restored.batch?.completion;
 expect(restored.sampleReady,true);expect(restored.preparedCandidates['1:26']!.dv,true);expect(restored.selectedMedia['1:26']!.identity.id,isNot(old));expect(api.saves,2);expect(store.load(base.work.key).single.snapshot.length,1);
 restored.suspend();owner.dispose();
 });
 testWidgets('UI estimate is local, disappears on real error and disposes its timer',(tester)async{
 SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),api=upgrade.UpgradeApi(),owner=upgrade.Owner(prefs,MovieWatchStateStore(prefs),api,f.Memory());
 final smart=SmartPreparationService(owner,base.work,EpisodeBindingStore(prefs));smart.preparationStarted=DateTime.now().subtract(const Duration(seconds:180));final gate=Completer<void>();final pending=smart.pageDiscovery.run((_)=>gate.future);smart.phase='保存和解压中';
 await tester.pumpWidget(MaterialApp(home:Scaffold(body:PreparationProgressView(smart))));expect(find.byType(LinearProgressIndicator),findsOneWidget);expect(find.textContaining('估算'),findsOneWidget);
 await tester.pump(const Duration(seconds:2));smart.error='网络异常，等待恢复';await tester.pumpWidget(MaterialApp(home:Scaffold(body:PreparationProgressView(smart))));expect(find.byType(LinearProgressIndicator),findsNothing);
 await tester.pumpWidget(const SizedBox.shrink());smart.suspend();gate.complete();await pending;owner.dispose();
 });
}
