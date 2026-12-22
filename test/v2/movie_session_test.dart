import 'dart:async';
import 'dart:io';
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

const target=ContentItem(id:'test:movie',isTv:false,title:'星际穿越',originalTitle:'Interstellar',overview:'',date:'2014');
class Sources extends FrozenMovieSources {
  final fourK=Completer<void>();
  @override Future<List<ShareCandidate>> search(MovieSourceSpec spec,ContentItem m,Cancellation t,String owner) async {
    if(spec.id=='site2')await fourK.future;
    if(!['site1','site2','site3'].contains(spec.id))return [];
    return [ShareCandidate(shareId:spec.id,name:'星际穿越 2014',source:spec.id)];
  }
}
class Inspector extends QuarkShareResolver {
  @override Future<String?> workspaceAccount() async => "fixture-account";
  @override Future<List<ShareFile>> inspectMovie(ShareCandidate c,Cancellation t,int Function(String) p,{bool Function(List<ShareFile>)? stopWhen}) async => [
    ShareFile(share:c,id:c.shareId,parentId:'0',name:'Interstellar.2014.${c.source=='site1'?'1080p':'2160p'}.WEB-DL.mkv',
      size:c.source=='site1'?15000000000:c.source=='site2'?30000000000:60000000000,duration:10000)];
  @override Future<ResolvedMedia> resolveShare(ShareFile f,Cancellation t) async => ResolvedMedia(file:f,
    upstream:Uri.https('example.invalid','/test'),headers:{},refresh:(_)=>throw StateError('unused'));
}
class Bytes extends MediaReadiness {
  final gate=Completer<void>();
  @override Future<void> verify(ResolvedMedia m,Cancellation t) async {await gate.future;t.check();}
}
Future<void> until(bool Function() predicate) async {
  for(var i=0;i<100&&!predicate();i++){await Future<void>.delayed(const Duration(milliseconds:10));}
  expect(predicate(),true);
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('no READY before byte verification; 1080p becomes playable and larger equal-format 4K dynamically upgrades before play',() async {
    await ContextQualifier.load();final dir=await Directory.systemTemp.createTemp('movie-session-');
    final sources=Sources(), bytes=Bytes();
    final session=MovieSession('one',target,Inspector(),sources,bytes,ResourceDiscoveryStorage(directory:()async=>dir));
    try {
      session.start();await Future<void>.delayed(const Duration(milliseconds:30));
      expect(session.defaultResource,isNull);expect(session.state,MovieResourceState.searching);
      bytes.gate.complete();await until(()=>session.resources.isNotEmpty);
      expect(session.state,MovieResourceState.playableSearching);
      sources.fourK.complete();await until(()=>session.locked);
      await until(()=>session.resources.length==3);
      final locked=session.defaultResource!.file.identity.id;
      expect(session.defaultResource!.file.size,60000000000);
      expect(session.defaultResource!.file.share.source,'site3');
      expect(session.state,MovieResourceState.ready);
      final previous = session.defaultResource!;
      final refreshed = await Inspector().resolveShare(previous.file, Cancellation());
      session.refreshVerifiedMedia(previous, refreshed);
      expect(identical(session.defaultResource!.media, refreshed), true);
      expect(session.defaultResource!.fresh, true);
      expect(session.locked, true);
      expect(session.defaultResource!.file.identity.id, locked);
      session.setPlaying(true);session.setPlaying(false);
      expect(session.defaultResource!.file.identity.id,locked);
    } finally {session.dispose();sources.close();bytes.close();}
  });
  test('detail metadata enrichment reaches the same running movie session',() async {
    await ContextQualifier.load();final dir=await Directory.systemTemp.createTemp('movie-enrichment-');
    final sources=Sources(),bytes=Bytes();final original=ContentItem.fromJson({...target.toJson(),'originalTitle':''});
    final session=MovieSession('metadata',original,Inspector(),sources,bytes,ResourceDiscoveryStorage(directory:()async=>dir));
    session.start();session.updateMetadata(target);
    expect(session.id,'metadata');expect(session.movie.originalTitle,'Interstellar');
    session.dispose();sources.fourK.complete();bytes.gate.complete();sources.close();bytes.close();
  });
  test('noncancelable source result after exit cannot publish into disposed session',() async {
    await ContextQualifier.load();final dir=await Directory.systemTemp.createTemp('movie-cancel-');
    final sources=Sources(),bytes=Bytes();
    final session=MovieSession('old',target,Inspector(),sources,bytes,ResourceDiscoveryStorage(directory:()async=>dir));
    session.start();await Future<void>.delayed(const Duration(milliseconds:20));session.dispose();
    bytes.gate.complete();sources.fourK.complete();
    await Future<void>.delayed(const Duration(milliseconds:30));expect(session.resources,isEmpty);
    sources.close();bytes.close();
  });
}
