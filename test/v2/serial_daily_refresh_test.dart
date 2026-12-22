import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_refresh_policy.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'v244_episodic_test.dart' show show,binding,file;

void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 setUp(()=>SharedPreferences.setMockInitialValues({}));
 test('mixed extension folder retains permitted files after manual watched assignment without invented episode identity',()async{
  final prefs=await SharedPreferences.getInstance();
  final files=[for(var n=1;n<=8;n++)file('${n.toString().padLeft(2,'0')}.${n<=4?'mp4':'mp3'}',id:'$n',path:'/Show/${n.toString().padLeft(2,'0')}.${n<=4?'mp4':'mp3'}'),file('09.zip',id:'zip')];
  final b=binding(confirmed:true,active:true,files:files);
  final c=SerialContentController(show,EpisodeBindingStore(prefs),read:(_,__,___,____)async=>const SerialDirectoryListing([]),search:(_,__)async=>[]);
  final one=ManualEpisodeAssignment(contentKey:show.key,kind:'tv',episode:1,file:files.first);
  c.manualAssignments={one.key:one};
  final permitted=files.skip(4).take(4).map((f)=>f.identity.id).toSet();
  final p=c.projection(b,verifiedVideos:permitted);
  expect(p.units,hasLength(8));
  expect(p.units.expand((u)=>u.resources).map((r)=>r.file.id).toSet(),{'1','2','3','4','5','6','7','8'});
  expect(p.units.where((u)=>u.resources.single.file.name.endsWith('.mp3')).every((u)=>!u.locator.structured && u.locator.episodes.isEmpty),true);
  expect(p.raw.single.file.id,'zip');
  expect(c.projection(b).units,hasLength(4));
  final five=ManualEpisodeAssignment(contentKey:show.key,kind:'tv',episode:5,file:files[4],extensionRescue:true);
  c.manualAssignments[five.key]=five;
  final assigned=c.projection(b,verifiedVideos:permitted);
  expect(assigned.units,hasLength(8));expect(assigned.raw.single.file.id,'zip');
  expect(assigned.units.expand((u)=>u.resources).where((r)=>r.file.id=='5'),hasLength(1));
  expect(b.snapshot,hasLength(9));c.dispose();
 });
 test('confirmed active normal folder adds 9, retains identity and partial retries',()async{
  final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs,profile:'dad');
  final b=binding(confirmed:true,active:true,files:[file('S01E08.mkv',id:'8')]);b.userConfirmed=true;
  b.snapshot.add(EpisodeSnapshotFile(file('08.zip',id:'old-zip'),available:false));
  await store.save(show.key,[b]);
  var now=DateTime.utc(2026,10,13),reads=0,complete=true;
  final c=SerialContentController(show,store,refreshClock:()=>now,search:(_,__)async=>throw StateError('No search'),
   read:(_,__,___,____)async{reads++;return SerialDirectoryListing([file('S01E08.mkv',id:'8'),file('S01E09.mkv',id:'9'),file('S01E09.mkv',id:'9'),file('09.zip',id:'new-zip')],complete:complete);});
  final identity=c.current!.identity;
  await c.start();expect(reads,1);expect(c.current!.identity,identity);expect(c.projection(c.current!).units,hasLength(2));
  expect(c.current!.snapshot.any((r)=>r.file.id=='new-zip'),false);
  expect(c.current!.snapshot.firstWhere((r)=>r.file.id=='old-zip').available,false);
  await c.checkDaily();expect(reads,1);
  now=now.add(const Duration(days:1));complete=false;await c.checkDaily();expect(reads,2);
  expect(c.refreshPolicy!.data['successDay'],'2026-10-13');
  await c.setTrackingMode('paused');now=now.add(const Duration(days:1));await c.checkDaily();expect(reads,2);
  complete=true;await c.refresh();expect(reads,3);expect(c.refreshPolicy!.mode,'paused');
  await c.setTrackingMode('finished');await c.checkDaily();expect(reads,3);await c.refresh();expect(reads,4);
  c.dispose();
 });
 test('unconfirmed, inactive and ZIP extracted bindings have no new daily policy',()async{
  final prefs=await SharedPreferences.getInstance();
  for(final mode in ['unconfirmed','inactive','zip']) {
    final normal=binding(confirmed:mode!='unconfirmed',active:mode!='inactive');normal.userConfirmed=true;
    final b=mode=='zip'?EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:normal.share,directoryFid:normal.directoryFid,directoryPath:normal.directoryPath,confirmed:true,userConfirmed:true,active:true,extracted:true):normal;
    final store=EpisodeBindingStore(prefs);await store.save(show.key,[b]);
    var reads=0;
    final c=SerialContentController(show,store,search:(_,__)async=>[],read:(_,__,___,____)async{reads++;return SerialDirectoryListing([],complete:true);});
    c.current=b;await c.checkDaily();expect(reads,0);expect(c.refreshPolicy,isNull);c.dispose();
  }
 });
}
