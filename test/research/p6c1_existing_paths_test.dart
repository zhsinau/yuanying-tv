// Investigation only: exercises unchanged 8217 parsing/display/progress paths.
// Does NOT implement the proposed association policy.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episodic_parser.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/serial_mp3_eligibility.dart';
import 'package:flauncher/widgets/episode_display_label.dart';
import '../v2/v244_episodic_test.dart' show show,file,binding;

void main(){
 test('existing filename and progress evidence before RAW_DISPLAY: no production policy changes',()async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();
  final files=[for(var n=1;n<=12;n++)file('${n.toString().padLeft(2,'0')}.${n>=5&&n<=8?'mp3':'mkv'}',id:'$n',path:'/show/${n.toString().padLeft(2,'0')}.${n>=5&&n<=8?'mp3':'mkv'}')];
  final b=EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:files.first.share,directoryFid:'folder',directoryPath:'/show',confirmed:true,active:true,snapshot:[for(final f in files)EpisodeSnapshotFile(f)]);
  final model=SerialContentController(show,EpisodeBindingStore(prefs,profile:'dad'),read:(_,__,___,____)async=>throw StateError('No IO'),search:(_,__)async=>throw StateError('No IO'));
  final admitted={for(final f in files.where((f)=>f.name.endsWith('.mp3')))directoryMp3CandidateKey(f)};
  final projection=model.projection(b,directoryMp3Candidates:admitted);
  expect(projection.units.length,12);
  final rows=<Map<String,Object?>>[];
  for(final n in [1,6,7]){
   final f=files[n-1],u=projection.units.firstWhere((u)=>u.resources.any((r)=>r.file.identity.id==f.identity.id));
   final parsed=EpisodicParser.parse(f,showConfirmed:true,siblings:files,directoryMp3Eligible:directoryMp3Candidate(f,admitted));
   final progress=SerialProgressContext.forFile(profile:'dad',content:show,file:f,binding:b,unit:u);
   expect(parsed.reason,'AMBIGUOUS_BARE_NUMBER');expect(parsed.confidence,EpisodeConfidence.low);
   expect(u.locator.reason,'RAW_DISPLAY');expect(progress.logical,false);
   expect(tvEpisodeDisplayLabel(f.name),n.toString().padLeft(2,'0'));
   rows.add({'fixture':f.name,'originalParserReason':parsed.reason,'originalConfidence':parsed.confidence.name,
    'display':tvEpisodeDisplayLabel(f.name),'projectedReason':u.locator.reason,'logical':progress.logical,'slot':progress.slot});
  }
  final explicit=file('第06集.mp3',path:'/show/第06集.mp3');
  final ep=EpisodicParser.parse(explicit,showConfirmed:true,directoryMp3Eligible:true);
  expect(ep.episodes,[6]);expect(ep.season,isNull);expect(ep.structured,true);
  final context=SerialProgressContext.forFile(profile:'dad',content:show,file:explicit,binding:b,unit:EpisodeUnit(ep,[EpisodeSnapshotFile(explicit)]));
  expect(context.logical,false);
  final standard=file('S01E06.mp4');final original=binding(confirmed:true,active:true,files:[standard]);
  final standardUnit=EpisodeProjection.fromBinding(original).units.single;
  final logical=SerialProgressContext.forFile(profile:'dad',content:show,file:standard,binding:original,unit:standardUnit);
  expect(logical.logical,true);expect(logical.slot,['episode',1,6,null,null]);
  File('../P6C1_EXISTING_PATHS_FIXTURE.json').writeAsStringSync(jsonEncode({'simulatedOnly':true,'rows':rows,
    'explicitNoSeason':{'reason':ep.reason,'episodes':ep.episodes,'season':ep.season,'logical':context.logical},
    'explicitSeason':{'slot':logical.slot,'logical':logical.logical}}));
  model.dispose();
 });
}
