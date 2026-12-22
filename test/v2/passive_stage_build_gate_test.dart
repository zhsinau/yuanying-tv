import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/resource.dart';
class GateLog extends PlaybackDiagnostic {
 final rows=<String>[];
 final begins=<Map<String,dynamic>>[];
 GateLog():super(Future.value(Directory.systemTemp));
 @override void record(String event,Map<String,dynamic> fields){}
 @override bool recordPassive(String event,Map<String,dynamic> fields){rows.add(event);if(event=='passive_begin')begins.add(fields);return true;}
}
void main(){test('compiled diagnostic/rollback gate accepts only exact target bytes',()async{
 for(final size in [50810206197,88618623682]){
  final log=GateLog(),dir=await Directory.systemTemp.createTemp('passive-build-gate-');
  late ResolvedMedia media;
  media=ResolvedMedia(file:ShareFile(share:const ShareCandidate(shareId:'fixture',name:'fixture'),id:'f',parentId:'0',name:'fixture.mkv',size:size),upstream:Uri.parse('http://127.0.0.1'),headers:const{},refresh:(_)async=>media);
  final session=PlaybackSession(id:'a'*48,media:media,directory:dir,log:log);
  final expected=PassiveStageProbe.compiledEnabled;
  expect(session.rollingPrefetch,PlaybackSession.rollingPrefetchEnabled);
  expect(session.passive!=null,expected);
  if(expected){expect(log.begins.single['fileBytes'],size);expect(log.begins.single['media'],matches(RegExp(r'^[a-f0-9]{24}$')));}
  expect(session.acceptance!=null,const bool.fromEnvironment('AUTO_FAULT_EVIDENCE')||const bool.fromEnvironment('PLAYBACK_DIAGNOSTIC_METRICS'));
  await session.close();await log.close();
  expect(log.rows.contains('passive_begin'),expected);
 }
});}
