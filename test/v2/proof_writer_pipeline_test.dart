import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'v244_manual_rescue_test.dart' show box,moov;

class LoopbackTls extends HttpOverrides {
  final int port;
  LoopbackTls(this.port);
  @override HttpClient createHttpClient(SecurityContext? context)=>
    super.createHttpClient(context)..badCertificateCallback=(_,host,p)=>host=='127.0.0.1' && p==port;
}
class ProofTransport extends JsonTransport {
  final Uri media;
  final int size;
  final paths=<String>[];
  ProofTransport(this.media,this.size);
  @override Future<Map<String,dynamic>> request(Uri uri,{Map<String,dynamic>? body,
      Map<String,String> headers=const {},Cancellation? cancellation,
      void Function(List<String>)? cookies}) async {
    paths.add(uri.path);cancellation?.check();
    if(uri.path.endsWith('/token'))return {'status':200,'code':0,'data':{'stoken':'PC fixture only'}};
    if(uri.path.endsWith('/detail'))return {'status':200,'code':0,'data':{'list':[
      for(var n=1;n<=10;n++){'fid':'fid-$n','file_name':'${n.toString().padLeft(2,'0')}.${n>=5 && n<=8?'mp3':'mkv'}',
        'size':size,'dir':false,'updated_at':1791748305530+n,'share_fid_token':'PC fixture only'}]}};
    if(uri.path.endsWith('/file/download'))return {'status':200,'code':0,'data':[{'download_url':media.toString()}]};
    throw StateError('Unexpected API: ${uri.path}');
  }
}
class ProofPlayback extends PlaybackController {
  final QuarkShareResolver api;
  final ResourceDiscoveryStorage disk;
  int starts=0;
  ProofPlayback(super.preferences,super.watch,this.api,this.disk);
  @override QuarkShareResolver get quark=>api;
  @override ResourceDiscoveryStorage get discoveryStorage=>disk;
  @override Future<void> play(ShareFile file,{dynamic movie,String? profileId,
      ResolvedMedia? preparedMedia,SerialProgressContext? serialProgress}) async {starts++;}
}
void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  test('real resolver, real video track probe, readiness and disk proof roundtrip',()async{
    const legacy=bool.fromEnvironment('LEGACY_PROOF_WRITER');
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('ltv/playback'),(call)async=>call.method=='readQuarkCookies'?['__pus=PCfixture; Domain=.quark.cn; Path=/']:null);
    final fixture=Directory('../proof_compat_8215/fixtures').absolute;
    final diskRoot=Directory('${fixture.path}/${legacy?'historical':'current'}-store-${DateTime.now().microsecondsSinceEpoch}');
    await diskRoot.create(recursive:true);
    final tls=SecurityContext()..useCertificateChain('${fixture.path}/loopback-cert.pem')
      ..usePrivateKey('${fixture.path}/loopback-test-key.pem');
    // The protected IPv4 connection factory creates SecureSocket directly.
    // Trust this loopback fixture only in the test process, not in the OS.
    SecurityContext.defaultContext.setTrustedCertificates('${fixture.path}/loopback-cert.pem');
    final bytes=[...box('ftyp',List.filled(16,0)),...box('moov',moov('vide')),...box('mdat',List.filled(8192,0))];
    final server=await HttpServer.bindSecure(InternetAddress.loopbackIPv4,0,tls);
    var mediaReads=0;
    server.listen((q)async{
      final m=RegExp(r'bytes=(\d+)-(\d+)').firstMatch(q.headers.value('range')!)!;
      final start=int.parse(m[1]!),end=int.parse(m[2]!);mediaReads++;
      q.response.statusCode=206;q.response.headers.set('content-range','bytes $start-$end/${bytes.length}');
      q.response.contentLength=end-start+1;q.response.add(bytes.sublist(start,end+1));await q.response.close();
    });
    final transport=ProofTransport(Uri.parse('https://127.0.0.1:${server.port}/video'),bytes.length);
    final api=QuarkShareResolver(transport:transport),prefs=await SharedPreferences.getInstance();
    final watch=MovieWatchStateStore(prefs),disk=ResourceDiscoveryStorage(directory:()async=>diskRoot);
    final service=ProofPlayback(prefs,watch,api,disk);
    const share=ShareCandidate(shareId:'proofFixture',name:'PC test series');
    try {
      await HttpOverrides.runWithHttpOverrides(()async{
        final listing=await api.listSerialDirectory(share,'directory','/PC test series',Cancellation());
        final snapshot=listing.files;
        for(final f in snapshot.where((f)=>f.name.endsWith('.mp3'))) {
          final fresh=await api.resolveManualFile(f,Cancellation());
          expect(f.modified,isNotNull);expect(fresh.file.modified,isNull,
            reason:'Reproduce the protected resolver metadata omission without changing it');
          await manualVideoPlay(service,f,Cancellation());
          final record=await ResourceDiscoveryStorage(directory:()async=>diskRoot).read(manualVideoKey(f));
          expect(record,isNotNull);expect(record!['container'],'MP4');
          expect(record['modified'],legacy?null:f.modified!.toIso8601String());
          if(!legacy)expect(record['identity'],f.identity.id);
          final restarted=ProofPlayback(prefs,watch,api,ResourceDiscoveryStorage(directory:()async=>diskRoot));
          expect(await manualVideoKnown(restarted,f),!legacy);restarted.dispose();
        }
        expect(service.starts,4);expect(mediaReads,greaterThanOrEqualTo(8));
        if (!legacy) {
          // Real filesystem failure after the real probe/readiness path must
          // escape the awaited proof write and must never start playback.
          final obstruction=File('${diskRoot.path}/not-a-directory');
          await obstruction.writeAsString('PC fixture obstruction');
          final broken=ProofPlayback(prefs,watch,api,
            ResourceDiscoveryStorage(directory:()async=>Directory(obstruction.path)));
          try {
            await expectLater(manualVideoPlay(broken,snapshot[5],Cancellation()),
              throwsA(isA<FileSystemException>()));
            expect(broken.starts,0);
            expect(await manualVideoKnown(broken,snapshot[5]),false);
            // Failure in a separate destination cannot change four durable proofs.
            for (final f in snapshot.where((f)=>f.name.endsWith('.mp3'))) {
              expect(await manualVideoKnown(service,f),true);
            }
          } finally { broken.dispose(); }
        }
        expect(transport.paths.every((p)=>p.endsWith('/token') || p.endsWith('/detail') || p.endsWith('/file/download')),true);
        await File('${diskRoot.path}/snapshot-fixture.json').writeAsString(jsonEncode(snapshot.map(serializeSerialFile).toList()));
        await File('${fixture.path}/${legacy?'historical':'current'}-store-location.json').writeAsString(jsonEncode({'path':diskRoot.path}));
      },LoopbackTls(server.port));
    }finally{
      service.dispose();watch.dispose();await server.close(force:true);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('ltv/playback'),null);
    }
  });
}
