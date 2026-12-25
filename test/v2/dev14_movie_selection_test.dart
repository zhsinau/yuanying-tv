import 'dart:async';
import 'package:flauncher/playback/playback_priority.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'movie_session_test.dart' as base;
import 'final_resolver_test.dart' as f;
class DynamicSources extends FrozenMovieSources {
 final lateSource=Completer<void>(); Cancellation? lateToken;
 @override Future<List<ShareCandidate>> search(MovieSourceSpec s,dynamic m,Cancellation t,String owner) async {
  if(s.id=='site2'){lateToken=t;await lateSource.future;}
  if(!['site1','site2'].contains(s.id))return [];
  return [ShareCandidate(shareId:s.id,name:'星际穿越 2014',source:s.id)];
 }
}
class DynamicInspector extends base.Inspector {
 @override Future<List<ShareFile>> inspectMovie(ShareCandidate c,Cancellation t,int Function(String) p,{bool Function(List<ShareFile>)? stopWhen}) async=>[
 ShareFile(share:c,id:c.shareId,parentId:'0',name:'Interstellar.2014.2160p.${c.source=='site2'?'DV':'HDR'}.HEVC.mkv',size:c.source=='site2'?17400000000:17300000000,duration:10000)];
}
class Ready extends MediaReadiness { @override Future<void> verify(ResolvedMedia m,Cancellation t)async{t.check();} }
class FailedReady extends Ready { @override Future<void> verify(ResolvedMedia m,Cancellation t)async{throw const PlaybackFailure('NETWORK_TIMEOUT');} }
class FailedInspector extends DynamicInspector {
 @override Future<List<ShareFile>> inspectMovie(ShareCandidate c,Cancellation t,int Function(String) p,{bool Function(List<ShareFile>)? stopWhen})async{throw const PlaybackFailure('NETWORK_TIMEOUT');}
}
class ReversedInspector extends DynamicInspector {
 @override Future<List<ShareFile>> inspectMovie(ShareCandidate c,Cancellation t,int Function(String) p,{bool Function(List<ShareFile>)? stopWhen})async{
 final rows=await super.inspectMovie(c,t,p,stopWhen:stopWhen),old=rows.single;
 return [ShareFile(share:c,id:old.id,parentId:old.parentId,name:old.name.replaceAll('DV','TEMP').replaceAll('HDR','DV').replaceAll('TEMP','HDR'),size:old.size,duration:old.duration)];
 }
}
class PartialFailureInspector extends DynamicInspector {
  @override
  Future<List<ShareFile>> inspectMovie(ShareCandidate candidate, Cancellation token,
      int Function(String) priority, {bool Function(List<ShareFile>)? stopWhen}) async {
    if (candidate.source == 'site2') throw const PlaybackFailure('NETWORK_FAILED');
    return super.inspectMovie(candidate, token, priority, stopWhen: stopWhen);
  }
}

Future<void> untilDiscoverySettles(bool Function() done) async {
  final deadline = Stopwatch()..start();
  while (!done() && deadline.elapsed < const Duration(seconds: 8)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void main(){TestWidgetsFlutterBinding.ensureInitialized();
 test('HDR ready remains playable then later verified DV becomes automatic best before play',()async{
 await ContextQualifier.load();final sources=DynamicSources(),ready=Ready();final s=MovieSession('dynamic',base.target,DynamicInspector(),sources,ready,f.Memory());
 try{s.start();await base.until(()=>s.resources.isNotEmpty);expect(s.defaultResource!.file.size,17300000000);sources.lateSource.complete();await base.until(()=>s.resources.length==2);expect(s.defaultResource!.file.size,17400000000);}finally{s.dispose();sources.close();ready.close();}
 });
 test('a film that does not play gives way to its next copy and does not come back',()async{
 await ContextQualifier.load();final sources=DynamicSources(),ready=Ready();final s=MovieSession('broken',base.target,DynamicInspector(),sources,ready,f.Memory());
 try{s.start();sources.lateSource.complete();await base.until(()=>s.resources.length==2);
 final bad=s.defaultResource!;expect(bad.file.size,17400000000);expect(s.hasOther(bad),isTrue);
 expect(s.moveOnFrom(bad)!.file.size,17300000000);expect(s.resources.length,1);expect(s.hasOther(s.defaultResource!),isFalse);
 expect(s.moveOnFrom(s.defaultResource!),isNull);expect(s.defaultResource,isNull);}finally{s.dispose();sources.close();ready.close();}
 });
 test('a later directory failure cannot override an already verified resource', () async {
   await ContextQualifier.load();
   final sources = DynamicSources(), ready = Ready();
   final session = MovieSession('partial', base.target, PartialFailureInspector(), sources, ready, f.Memory());
   try {
     session.start();
     await base.until(() => session.resources.isNotEmpty);
     sources.lateSource.complete();
     await untilDiscoverySettles(() => !session.discovering);
     expect(session.defaultResource!.file.size, 17300000000);
     expect(session.error, isNull);
   } finally {
     session.dispose();
     sources.close();
     ready.close();
   }
 });
 test('play freezes chosen movie and cancels remaining discovery immediately',()async{
 await ContextQualifier.load();final sources=DynamicSources(),ready=Ready();final s=MovieSession('freeze',base.target,DynamicInspector(),sources,ready,f.Memory());
 try{s.start();await base.until(()=>s.resources.isNotEmpty&&sources.lateToken!=null);final manual=Cancellation(),play=Cancellation();s.attachDiscovery(manual);s.lifetime.attach(play.cancel);s.setPlaying(true);expect(sources.lateToken!.cancelled,true);expect(manual.cancelled,true);expect(play.cancelled,false);sources.lateSource.complete();await Future<void>.delayed(const Duration(milliseconds:30));expect(s.resources.length,1);expect(s.defaultResource!.file.size,17300000000);}finally{s.dispose();sources.close();ready.close();}
 });

 test('DV first is not downgraded by later HDR',()async{
 await ContextQualifier.load();final sources=DynamicSources(),ready=Ready();final s=MovieSession('reverse',base.target,ReversedInspector(),sources,ready,f.Memory());
 try{s.start();await base.until(()=>s.resources.isNotEmpty);sources.lateSource.complete();await base.until(()=>s.resources.length==2);expect(s.defaultResource!.file.size,17300000000);}finally{s.dispose();sources.close();ready.close();}
 });
 test('explicit manual HDR remains selected after better DV arrives',()async{
 await ContextQualifier.load();final sources=DynamicSources(),ready=Ready();final s=MovieSession('manual',base.target,DynamicInspector(),sources,ready,f.Memory());
 try{s.start();await base.until(()=>s.resources.isNotEmpty);s.select(s.defaultResource!);sources.lateSource.complete();await base.until(()=>s.resources.length==2);expect(s.defaultResource!.file.size,17300000000);}finally{s.dispose();sources.close();ready.close();}
 });
 test('NETWORK_TIMEOUT reports transport failure and never publishes an invalid movie',()async{
 await ContextQualifier.load();final sources=DynamicSources(),ready=FailedReady();final s=MovieSession('timeout',base.target,DynamicInspector(),sources,ready,f.Memory());
 try{sources.lateSource.complete();s.start();await untilDiscoverySettles(()=>s.error!=null);expect(s.error,contains('连接'));expect(s.resources,isEmpty);}finally{s.dispose();if(!sources.lateSource.isCompleted)sources.lateSource.complete();sources.close();ready.close();}
 });
 test('movie A disposal cancels queued background VERIFY; movie B can proceed independently',()async{
 await ContextQualifier.load();final gate=PlaybackPriority.shared,release=PlaybackPriority.shared.begin(),aSources=DynamicSources(),bSources=DynamicSources(),ready=Ready();
 final a=MovieSession('A',base.target,DynamicInspector(),aSources,ready,f.Memory()),b=MovieSession('B',base.target,DynamicInspector(),bSources,ready,f.Memory());
 try{a.start();await base.until(()=>aSources.lateToken!=null);await Future<void>.delayed(const Duration(milliseconds:20));expect(a.resources,isEmpty);a.dispose();expect(aSources.lateToken!.cancelled,true);b.start();release();await base.until(()=>b.resources.isNotEmpty);aSources.lateSource.complete();await Future<void>.delayed(const Duration(milliseconds:20));expect(a.resources,isEmpty);expect(gate.activeBackground,0);}finally{release();b.dispose();bSources.lateSource.complete();aSources.close();bSources.close();ready.close();}
 });

 test('directory NETWORK_TIMEOUT is temporary network failure, never an identity rejection',()async{
 await ContextQualifier.load();final sources=DynamicSources(),ready=Ready(),s=MovieSession('directory-timeout',base.target,FailedInspector(),sources,ready,f.Memory());
 try{sources.lateSource.complete();s.start();await untilDiscoverySettles(()=>s.error!=null);expect(s.error,contains('连接'));expect(s.resources,isEmpty);}finally{s.dispose();sources.close();ready.close();}
 });
}
