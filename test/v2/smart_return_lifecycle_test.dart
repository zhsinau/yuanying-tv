import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
const show=ContentItem(id:'return-fixture',title:'已准备剧集',date:'2026',isTv:true,overview:'');
const media=ShareFile(share:ShareCandidate(shareId:'owned',name:'fixture'),id:'media',parentId:'parent',name:'random.mkv',size:123,accountOwned:true);
EpisodeSourceBinding binding()=>EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:media.share,directoryFid:'smart:fixture',directoryPath:'prepared',extracted:true,confirmed:true,active:true,accountScope:'account',preparedSlots:{media.identity.id:'1:19'},snapshot:[const EpisodeSnapshotFile(media)]);
class SaveFails extends EpisodeBindingStore {
 SaveFails(super.prefs);
 @override Future<void> save(String content,List<EpisodeSourceBinding> rows)async=>throw StateError('fixture persistence unavailable');
}
class MissingList extends QuarkShareResolver {
 bool empty=false;
 @override Future<Map<String,dynamic>> archiveApi(String p,Cancellation t,{Map<String,dynamic>? body,Map<String,String> params=const {}})async=>{'status':200,'code':0,'data':empty?{'list':[]}:<String,dynamic>{}};
}
void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 test('incomplete refresh and persistence failure do not revoke verified media or leave loading stuck',()async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),b=binding();
  final model=SerialContentController(show,SaveFails(prefs),read:(_,__,___,____)async=>const SerialDirectoryListing([],complete:false),readExtracted:(_,__)async=>const SerialDirectoryListing([],complete:false),search:(_,__)async=>[]);
  model.bindings.add(b);model.current=b;await model.refresh();expect(model.loading,false);expect(b.snapshot.single.available,true);expect(model.error,contains('保存暂失败'));model.dispose();
 });
 test('late completion after detail disposal does not notify destroyed listeners',()async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),b=binding(),pending=Completer<SerialDirectoryListing>();
  final model=SerialContentController(show,EpisodeBindingStore(prefs),read:(_,__,___,____)=>pending.future,readExtracted:(_,__)=>pending.future,search:(_,__)async=>[]);
  model.bindings.add(b);model.current=b;var notifications=0;model.addListener(()=>notifications++);
  final work=model.refresh();final before=notifications;model.dispose();pending.complete(const SerialDirectoryListing([]));await work;expect(notifications,before);
 });
 test('missing owned directory list is incomplete evidence, genuine empty list remains distinct',()async{
  final api=MissingList();await expectLater(api.listOwned(media,Cancellation()),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','DIRECTORY_PARTIAL')));
  api.empty=true;expect(await api.listOwned(media,Cancellation()),isEmpty);
 });
 test('prepared exact fid maps random output names without altering file identities',(){
  final b=binding(),unit=EpisodeProjection.fromBinding(b).units.single;expect(unit.locator.episodes,[19]);expect(unit.resources.single.file.id,'media');
  final restored=EpisodeSourceBinding.fromJson(b.toJson());expect(EpisodeProjection.fromBinding(restored).units.single.key,unit.key);
  expect(unifyExtractedBindings([b]).single.identity,b.identity);
 });
}
