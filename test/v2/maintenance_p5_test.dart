import 'package:flauncher/playback/candidate_display_policy.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/serial_candidate_ranking.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_mp3_eligibility.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'proof_writer_pipeline_test.dart' show ProofTransport,ProofPlayback,LoopbackTls;
import 'v244_manual_rescue_test.dart' show box,moov;
import 'v244_episodic_test.dart' show show;
class ManualSuccessPlayback extends ProofPlayback {
 ConfirmedSerialPlayback? observed;
 bool fail=false,emit=true;
 ManualSuccessPlayback(super.preferences,super.watch,super.api,super.disk);
 @override ConfirmedSerialPlayback? get confirmedSerialPlayback=>observed;
 @override Future<void> play(ShareFile f,{dynamic movie,String? profileId,ResolvedMedia? preparedMedia,SerialProgressContext? serialProgress})async {
  starts++;if(fail)throw const PlaybackFailure('TEMPORARY_NETWORK');
  if(serialProgress!=null && emit)observed=ConfirmedSerialPlayback(serialProgress.key,f.identity.id);
 }
}
ShareFile change(ShareFile f,{String? parent,String? share,bool owned=false,String? name})=>ShareFile(
 share:share==null?f.share:ShareCandidate(shareId:share,name:'other'),id:f.id,parentId:parent??f.parentId,
 name:name??f.name,size:f.size,modified:f.modified,path:f.path,accountOwned:owned);
void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 test('real manual video validation -> matching completion -> durable scoped sibling eligibility, never sibling proofs',()async{
  SharedPreferences.setMockInitialValues({});var account='PCfixture';
  const channel=MethodChannel('ltv/playback');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel,
    (call)async=>call.method=='readQuarkCookies'?['__pus=$account; Domain=.quark.cn; Path=/']:null);
  final fixture=Directory('../proof_compat_8215/fixtures').absolute,root=await Directory.systemTemp.createTemp('ltv-p5-fixture-');
  final tls=SecurityContext()..useCertificateChain('${fixture.path}/loopback-cert.pem')..usePrivateKey('${fixture.path}/loopback-test-key.pem');
  SecurityContext.defaultContext.setTrustedCertificates('${fixture.path}/loopback-cert.pem');
  final bytes=[...box('ftyp',List.filled(16,0)),...box('moov',moov('vide')),...box('mdat',List.filled(8192,0))];
  final audio=[...box('ftyp',List.filled(16,0)),...box('moov',moov('soun')),...box('mdat',List.filled(8192,0))];var serveAudio=false;
  final server=await HttpServer.bindSecure(InternetAddress.loopbackIPv4,0,tls);
  server.listen((request)async{
   final m=RegExp(r'bytes=(\d+)-(\d+)').firstMatch(request.headers.value('range')!)!;
   final start=int.parse(m[1]!),end=int.parse(m[2]!);request.response.statusCode=206;
   request.response.headers.set('content-range','bytes $start-$end/${bytes.length}');
   request.response.contentLength=end-start+1;request.response.add((serveAudio?audio:bytes).sublist(start,end+1));await request.response.close();
  });
  final transport=ProofTransport(Uri.parse('https://127.0.0.1:${server.port}/video'),bytes.length),api=QuarkShareResolver(transport:ProofTransport(Uri.parse('https://127.0.0.1:${server.port}/video'),bytes.length));
  final prefs=await SharedPreferences.getInstance(),watch=MovieWatchStateStore(prefs),disk=ResourceDiscoveryStorage(directory:()async=>root);
  final service=ManualSuccessPlayback(prefs,watch,api,disk);
  const share=ShareCandidate(shareId:'proofFixture',name:'PC test series');
  try {await HttpOverrides.runWithHttpOverrides(()async{
   final listing=await api.listSerialDirectory(share,'directory','/PC test series',Cancellation()),files=listing.files;
   final seed=files[4],sibling=files[5];
   Future<Set<String>> eligible({String profile='dad',String? content,Iterable<ShareFile>? input})=>loadDirectoryMp3Candidates(service,input??files,profile:profile,content:content??show.key);
   expect(await eligible(),isEmpty);
   final binding=EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:share,directoryFid:'directory',directoryPath:'/PC test series',confirmed:true,active:true,complete:true,snapshot:[for(final f in files)EpisodeSnapshotFile(f)]);
   final context=SerialProgressContext.forFile(profile:'dad',content:show,file:seed,binding:binding);
   final firstContext=SerialProgressContext.forFile(profile:'dad',content:show,file:files.first,binding:binding);
   final thirdContext=SerialProgressContext.forFile(profile:'dad',content:show,file:files[2],binding:binding);
   await watch.applySerialReceipt(firstContext,completed:true,resourceId:files.first.identity.id);
   await watch.recordSerial(thirdContext,positionMs:893000,durationMs:2700000,resourceId:files[2].identity.id);

   // Real probe/readiness runs; the fake player's only success is a matching completion-only receipt observation.
   service.emit=false;await manualVideoPlay(service,seed,Cancellation(),serialProgress:context);
   expect(await eligible(),isEmpty,reason:'Probe/readiness without successful playback must not grant directory admission');
   service.emit=true;
   await manualVideoPlay(service,seed,Cancellation(),serialProgress:context);
   final scoped=await eligible();expect(scoped.length,4);
   expect(await manualVideoKnown(service,seed),true);expect(await manualVideoKnown(service,sibling),false);
   expect(await disk.read(manualVideoKey(sibling)),isNull,reason:'Directory admission must never create sibling proof');
   final model=SerialContentController(show,EpisodeBindingStore(prefs,profile:'dad'),search:(_,__)async=>[],read:(_,__,___,____)async=>throw StateError('No directory writes'));
   expect(model.projection(binding,verifiedVideos:{seed.identity.id},directoryMp3Candidates:scoped).units.length,10);
   expect(model.projection(binding,verifiedVideos:{seed.identity.id},directoryMp3Candidates:scoped).units.map((u)=>u.resources.first.file.id),files.map((f)=>f.id));
   expect(watch.isSerialWatched(firstContext),true);expect(watch.getSerial(thirdContext)!.positionMs,893000);

   expect(rankSerialCandidate(binding,SerialCandidateEvidence(directoryMp3Candidates:scoped)).coverage,10);
   // Isolate account/profile/work/share/parent. Credentials are not candidate identity aliases.
   expect(await eligible(profile:'mom'),isEmpty);expect(await eligible(content:'other-work'),isEmpty);
   expect(await eligible(input:[change(sibling,parent:'other')]),isEmpty);
   expect(await eligible(input:[change(sibling,share:'other')]),isEmpty);
   expect(await eligible(input:[change(sibling,owned:true)]),isEmpty);
   expect(await eligible(input:[change(sibling,name:'06.zip')]),isEmpty);
   final restart=ManualSuccessPlayback(prefs,watch,QuarkShareResolver(transport:transport),ResourceDiscoveryStorage(directory:()async=>root));
   expect((await loadDirectoryMp3Candidates(restart,files,profile:'dad',content:show.key)).length,4);restart.dispose();
   account='other-account';final other=ManualSuccessPlayback(prefs,watch,QuarkShareResolver(transport:transport),disk);
   expect(await loadDirectoryMp3Candidates(other,files,profile:'dad',content:show.key),isEmpty);other.dispose();account='PCfixture';
   final key=manualFolderPermissionKey(seed,'dad',show.key,await api.workspaceAccount())!;
   final row=(await disk.readCritical(key))!;
   await disk.write(key,{'verifiedPlayback':true,'seedFile':seed.identity.id});expect((await eligible()).length,4);
   await disk.write(key,{...row,'scope':'other-scope'});expect(await eligible(),isEmpty);
   await disk.write(key,row);
   // A genuinely audio-only sibling remains a candidate, but fails the unchanged video-track probe.
   serveAudio=true;final starts=service.starts;
   await expectLater(manualVideoPlay(service,files[6],Cancellation(),serialProgress:SerialProgressContext.forFile(profile:'dad',content:show,file:files[6],binding:binding)),throwsA(isA<PlaybackFailure>()));
   expect(service.starts,starts);expect(await manualVideoKnown(service,files[6]),false);expect((await eligible()).length,4);serveAudio=false;
   // A later failed episode must not revoke the successful directory grant.
   service.fail=true;await expectLater(manualVideoPlay(service,sibling,Cancellation(),serialProgress:SerialProgressContext.forFile(profile:'dad',content:show,file:sibling,binding:binding)),throwsA(isA<PlaybackFailure>()));
   expect((await eligible()).length,4);
   await revokeDirectoryMp3Candidates(service,seed,profile:'dad',content:show.key);expect(await eligible(),isEmpty);
   expect(await manualVideoKnown(service,seed),true);
   model.dispose();
  },LoopbackTls(server.port));}
  finally {service.dispose();watch.dispose();await server.close(force:true);TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel,null);}
 });
 test('candidate IDs cannot elevate ZIP/owned/nonMP3 and ranking comparator stays coverage first',()async{
  const share=ShareCandidate(shareId:'s',name:'fixture');
  EpisodeSourceBinding b(int count,{String ext='mp3',bool owned=false})=>EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:share,directoryFid:'$count-$ext',directoryPath:'/测试剧集/Season 1',complete:true,
   snapshot:[for(var n=1;n<=count;n++)EpisodeSnapshotFile(ShareFile(share:share,id:'$ext-$n',parentId:'parent',name:'S01E$n.$ext',size:1000000000,accountOwned:owned))]);
  final mp3=b(30),mkv=b(15,ext:'mkv'),zip=b(40,ext:'zip');
  final ids={for(final row in [...mp3.snapshot,...zip.snapshot])directoryMp3CandidateKey(row.file)};
  final evidence=SerialCandidateEvidence(directoryMp3Candidates:ids);
  expect(rankSerialCandidate(mp3,const SerialCandidateEvidence()).form,0);
  expect(EpisodeProjection.fromBinding(mp3).units,isEmpty);
  expect(orderSerialCandidates([mkv,zip,mp3],evidence:evidence).first.binding,same(mp3));
  expect(rankSerialCandidate(zip,evidence).form,1);expect(rankSerialCandidate(b(30,owned:true),evidence).form,0);
  expect(EpisodeProjection.fromBinding(zip,directoryMp3Candidates:ids).units,isEmpty);
  final moved=change(mp3.snapshot.first.file,parent:'other');expect(directoryMp3Candidate(moved,ids),false);
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();
  await CandidateDisplayPreferences.save(prefs,'tv',CandidateDisplayPreset.strict);
  final controller=SerialContentController(show,EpisodeBindingStore(prefs,profile:'dad'),search:(_,__)async=>[mkv,mp3],read:(_,__,___,____)async=>throw StateError('No IO'));
  var receivedMp3=false;
  controller.candidateEvidence=(pool)async {receivedMp3=pool.contains(mp3);return evidence;};
  await controller.discover();expect(receivedMp3,true);
  expect(controller.recommendedIdentity,mp3.identity);expect(controller.candidates.length,2);expect(controller.current,isNull);
  controller.dispose();
 });
}
