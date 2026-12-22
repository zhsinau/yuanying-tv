import 'dart:async';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
const m=ContentItem(id:'movie:dirty',isTv:false,title:'给阿嬷的情书',originalTitle:'Dear You',overview:'',date:'2026');
class MemoryStorage extends ResourceDiscoveryStorage{
 Map<String,dynamic>? saved;
 @override Future<Map<String,dynamic>?> read(String key)async=>null;
 @override Future<void> write(String key,Map<String,dynamic> value)async{saved=value;}
}
class TestSources extends FrozenMovieSources{
 int calls=0;bool empty=false;final owners=<String>[];
 @override Future<List<ShareCandidate>> search(MovieSourceSpec s,ContentItem movie,Cancellation t,String owner)async{
  owners.add(owner);if(s.id!='site1')return [];calls++;if(empty)return [];
  return [for(var i=0;i<4;i++)ShareCandidate(shareId:'share$i',name:m.title,source:s.id)];
 }
}
class TestQuark extends QuarkShareResolver{
 @override Future<String?> workspaceAccount() async => 'fixture-account';
 @override Future<ResolvedMedia> resolveManualFile(ShareFile f,Cancellation t) => resolveShare(f,t);

 final inspected=<String>[];bool onlySuspected=true,rank4Confirmed=false;Duration delay=Duration.zero;
 ShareFile file(ShareCandidate c)=>ShareFile(share:c,id:'file${c.shareId}',parentId:'0',name:onlySuspected&&!(rank4Confirmed&&c.shareId=='share3')?'4K.WEB-DL.mkv':'Dear.You.2026.2160p.WEB-DL.mkv',path:onlySuspected&&!(rank4Confirmed&&c.shareId=='share3')?'/给 A 嬷D情书/4K.WEB-DL.mkv':null,size:23000000000,duration:7116);
 @override Future<List<ShareFile>> inspectMovie(ShareCandidate c,Cancellation t,int Function(String) p,{bool Function(List<ShareFile>)? stopWhen})async{inspected.add(c.shareId);if(delay!=Duration.zero||c.shareId=='share0')await Future<void>.delayed(delay!=Duration.zero?delay:const Duration(seconds:9));t.check();return [file(c)];}
 @override Future<List<ShareFile>> listShare(ShareCandidate c,{String parent='0',Cancellation? cancellation})async{cancellation?.check();return [file(c)];}
 @override Future<ResolvedMedia> resolveShare(ShareFile f,Cancellation t)async{t.check();return ResolvedMedia(file:f,upstream:Uri.https('example.invalid','/test'),headers:{},refresh:(_)=>throw StateError('unused'));}
}
class TestBytes extends MediaReadiness{
 bool fail=false;int calls=0;
 @override Future<void> verify(ResolvedMedia media,Cancellation t)async{calls++;t.check();if(fail)throw const PlaybackFailure('RANGE_FAILED');}
}
void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 test('suspected-only is visible during and after discovery; manual choice still verifies media',()async{
  await ContextQualifier.load();fakeAsync((a){final src=TestSources(),q=TestQuark(),bytes=TestBytes(),store=MemoryStorage();final session=MovieSession('suspect',m,q,src,bytes,store);session.start();a.flushMicrotasks();a.elapse(const Duration(seconds:10));a.flushMicrotasks();expect(session.defaultResource,isNull);expect(session.suspected,isNotEmpty);expect(session.state,MovieResourceState.suspectedOnly);a.elapse(const Duration(seconds:70));a.flushMicrotasks();expect(session.state,MovieResourceState.suspectedOnly);expect(session.discovering,false);
   bytes.fail=true;Object? failure;session.selectSuspected(session.suspected.first).catchError((Object e){failure=e;throw e;}).then((_) {},onError:(Object _){});a.flushMicrotasks();expect(failure,isA<PlaybackFailure>());expect(session.defaultResource,isNull);
   bytes.fail=false;session.selectSuspected(session.suspected.first);a.flushMicrotasks();expect(session.defaultResource!.userConfirmed,true);expect(bytes.calls,2);expect(store.saved!['resources'],isEmpty);expect(session.state,MovieResourceState.ready);session.setPlaying(true);session.setPlaying(false);expect(session.defaultResource!.userConfirmed,true);session.dispose();src.close();bytes.close();
  });
 });
 test('rank4 survives FAST deadline; later confirmed bytes replace suspected-only automatically',()async{
  await ContextQualifier.load();fakeAsync((a){final src=TestSources(),q=TestQuark(),bytes=TestBytes();q.rank4Confirmed=true;q.delay=const Duration(seconds:9);final session=MovieSession('queue',m,q,src,bytes,MemoryStorage());session.start();a.flushMicrotasks();a.elapse(const Duration(seconds:9));a.flushMicrotasks();expect(session.suspected,isNotEmpty);a.elapse(const Duration(seconds:30));a.flushMicrotasks();expect(q.inspected,contains('share3'));expect(session.defaultResource,isNotNull);expect(session.suspected,isNotEmpty);expect(session.state,isNot(MovieResourceState.suspectedOnly));session.dispose();src.close();bytes.close();});
 });
 test('NO_RESOURCE retry owns a new generation; repeated deep uses distinct attempt identities',()async{
  await ContextQualifier.load();fakeAsync((a){final src=TestSources()..empty=true,q=TestQuark(),bytes=TestBytes();final session=MovieSession('retry',m,q,src,bytes,MemoryStorage());session.start();a.flushMicrotasks();a.elapse(const Duration(seconds:3));a.flushMicrotasks();expect(session.state,MovieResourceState.noResource);final generation=session.attemptGeneration;session.retry();expect(session.attemptGeneration,greaterThan(generation));expect(session.state,MovieResourceState.searching);a.flushMicrotasks();a.elapse(const Duration(seconds:3));a.flushMicrotasks();expect(src.calls,2);session.moreResources();a.elapse(const Duration(milliseconds:1));a.flushMicrotasks();session.moreResources();a.elapse(const Duration(milliseconds:1));a.flushMicrotasks();final owners=src.owners.where((s)=>s.contains(':deep')&&s.endsWith(':site8')).toList();expect(owners.length,2);expect(owners[0],isNot(owners[1]));session.dispose();src.close();bytes.close();});
 });
}
