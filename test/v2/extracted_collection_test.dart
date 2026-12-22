import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';

const show=ContentItem(id:'serial',title:'剧',originalTitle:'',isTv:true,overview:'',date:'2026');
ShareFile zip(int n,{String share='source',String parent='parent'})=>ShareFile(
 share:ShareCandidate(shareId:share,name:'剧'),id:'zip$n',parentId:parent,name:'$n.zip',size:100);
ShareFile media(int n,{String share='source'})=>ShareFile(
 share:ShareCandidate(shareId:share,name:'剧'),id:'media$n',parentId:'generated$n',name:'$n.mkv',size:100,
 accountOwned:true,provenance:ResourceProvenance(movieKey:show.key,movieYear:'2026',shareId:share,
 sourceTitle:'剧',movieParent:'/剧/',originalArchiveFid:'zip$n',savedArchiveFid:'saved$n',
 saveTaskId:'save$n',unarchiveTaskId:'extract$n',scopeFid:'scope$n',generatedFid:'generated$n'));
EpisodeSourceBinding binding(List<int> ns,{String account='account',String share='source',String parent='parent'})=>
 extractionBinding(show,[for(final n in ns)SerialExtractionResult(zip(n,share:share,parent:parent),[media(n,share:share)])],
 account,batchArchives:[for(final n in ns)zip(n,share:share,parent:parent)])!;
Future<SerialContentController> controller() async=>SerialContentController(show,
 EpisodeBindingStore(await SharedPreferences.getInstance()),search:(_,__)async=>[],
 read:(_,__,___,____)async=>const SerialDirectoryListing([]));
class FailingStore extends EpisodeBindingStore {
 FailingStore(super.prefs);
 @override Future<void> save(String content,List<EpisodeSourceBinding> rows) async { throw StateError('injected write failure'); }
}
void main(){
 setUp(()=>SharedPreferences.setMockInitialValues({}));
 test('partial batch then single17/18 yields one 18-file active collection and survives restart',()async{
  final c=await controller();await c.addExtracted(binding(List.generate(16,(i)=>i+1)));
  c.current=c.bindings.single;await c.confirmCurrent();
  await c.addExtracted(binding([17]));await c.addExtracted(binding([18]));
  expect(c.bindings,hasLength(1));expect(c.bindings.single.snapshot,hasLength(18));
  expect(c.current!.active,true);expect(c.current!.userConfirmed,true);
  final restarted=await controller();expect(restarted.bindings.single.snapshot,hasLength(18));
  c.dispose();restarted.dispose();
 });
 test('failed/omitted outcome preserves old available file and archive recovery reference',()async{
  final c=await controller();await c.addExtracted(binding([1,2]));
  await c.addExtracted(binding([2]),checkedArchiveIds:{'zip1','zip2'});
  expect(c.bindings.single.snapshot.every((r)=>r.available),true);
  expect(c.bindings.single.sourceArchives,hasLength(2));c.dispose();
 });
 test('legacy subset keys migrate idempotently with active confirmation',(){
  final a=EpisodeSourceBinding.fromJson({...binding([1,2]).toJson(),'directoryFid':'batch:old'});
  a.active=true;a.confirmed=true;a.userConfirmed=true;
  final b=EpisodeSourceBinding.fromJson({...binding([3]).toJson(),'directoryFid':'extract-task-3'});
  final merged=unifyExtractedBindings([b,a]);expect(merged,hasLength(1));
  expect(merged.single.active,true);expect(merged.single.snapshot,hasLength(3));
  expect(unifyExtractedBindings(merged).single.toJson(),merged.single.toJson());
 });
 test('account share and original parent boundaries never merge',(){
  expect(unifyExtractedBindings([binding([1]),binding([2],account:'other'),
   binding([3],share:'other'),binding([4],parent:'other')]),hasLength(4));
 });
 test('unknown or conflicting provenance stays independent',(){
  final b=binding([1]);final raw=EpisodeSourceBinding.fromJson({...b.toJson(),'directoryFid':'legacy',
   'sourceArchives':[]});
  expect(unifyExtractedBindings([b,raw]),hasLength(2));
 });
 test('same label never deduplicates different media fid',(){
  final a=binding([1]),b=binding([2]);
  final merged=unifyExtractedBindings([a,b]);expect(merged.single.snapshot,hasLength(2));
 });
 test('repeat same input does not duplicate file or archive',()async{
  final c=await controller();await c.addExtracted(binding([1]));await c.addExtracted(binding([1]));
  expect(c.bindings.single.snapshot,hasLength(1));expect(c.bindings.single.sourceArchives,hasLength(1));c.dispose();
 });
 test('lost archive reference can be recovered only from exact same-account stored source',(){
  final full=binding([1,2]);
  final damaged=EpisodeSourceBinding.fromJson({...full.toJson(),'directoryFid':'legacy',
    'sourceArchives':[serializeSerialFile(zip(1))]});
  final result=unifyExtractedBindings([damaged,binding([2])]);
  expect(result,hasLength(1));expect(result.single.sourceArchives,hasLength(2));
  expect(unifyExtractedBindings([damaged,binding([2],account:'other')]),hasLength(2));
 });
 test('persistence failure leaves original binding list and current unchanged',()async{
  final c=SerialContentController(show,FailingStore(await SharedPreferences.getInstance()),
    search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]));
  final old=binding([1]);old.active=true;old.confirmed=true;c.bindings.add(old);c.current=old;
  await expectLater(c.addExtracted(binding([2])),throwsStateError);
  expect(c.bindings.single,old);expect(c.current,old);expect(old.snapshot,hasLength(1));c.dispose();
 });
 test('append does not steal a different source currently being browsed',()async{
  final c=await controller();await c.addExtracted(binding([1]));
  c.current=c.bindings.single;await c.confirmCurrent();
  final other=await c.addExtracted(binding([2],share:'other'));c.current=other;
  await c.addExtracted(binding([3]));expect(c.current!.identity,other.identity);c.dispose();
 });
 test('corrupt candidate storage does not become an empty writable collection',()async{
  final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(await SharedPreferences.getInstance());
  await prefs.setString(store.key(show.key),'[null]');
  expect(()=>store.load(show.key),throwsStateError);expect(prefs.getString(store.key(show.key)),'[null]');
 });
}
