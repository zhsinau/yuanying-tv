import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const skip=bool.fromEnvironment('LTV_NUVIO_TEST')?null:'needs --dart-define=LTV_NUVIO_TEST=true';
  const channel=MethodChannel('ltv/playback');
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  ResolvedMedia media()=>ResolvedMedia(
    file:ShareFile(share:const ShareCandidate(shareId:'test',name:'test'),id:'video',parentId:'p',name:'test.mkv',size:9000000000),
    upstream:Uri.parse('https://example.invalid/media'),headers:{},refresh:(_)=>throw StateError('not used'));
  Map<String,Object?> response(Map args)=>{'requestId':args['requestId'],'identity':args['identity'],'size':args['size'],'prefix':Uint8List(4096)};
  tearDown(()=>messenger.setMockMethodCallHandler(channel,null));
  test('native bridge passes exact identity and returns verified prefix without opening a player',()async {
    final methods=<String>[];
    messenger.setMockMethodCallHandler(channel,(call)async {if(call.method=='readQuarkCookies')return ['__pus=test-account; Path=/'];methods.add(call.method);return response(call.arguments as Map);});
    final verifier=MediaReadiness(),m=media();await verifier.verify(m,Cancellation());
    expect(methods,['verifyMedia']);expect(m.verifiedPrefix!.length,4096);verifier.close();
  },skip:skip);
  test('native bridge rejects mismatched file identity',()async {
    messenger.setMockMethodCallHandler(channel,(call)async=>call.method=='readQuarkCookies'?['__pus=test-account; Path=/']:{...response(call.arguments as Map),'identity':'other'});
    final verifier=MediaReadiness();
    await expectLater(verifier.verify(media(),Cancellation()),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','RANGE_FAILED')));verifier.close();
  },skip:skip);
  test('cancel targets only its own preflight and ignores late successful result',()async {
    final reply=Completer<Object?>();final started=Completer<Map>();String? cancelled;
    messenger.setMockMethodCallHandler(channel,(call)async {
      if(call.method=='readQuarkCookies')return ['__pus=test-account; Path=/'];
      if(call.method=='verifyMedia'){started.complete(call.arguments as Map);return reply.future;}
      if(call.method=='cancelVerifyMedia'){cancelled=(call.arguments as Map)['requestId'] as String;return true;}
      throw StateError('unexpected playback mutation');
    });
    final verifier=MediaReadiness(),token=Cancellation();final m=media();
    final future=verifier.verify(m,token),args=await started.future;token.cancel();
    final failed=expectLater(future,throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','CANCELLED')));
    reply.complete(response(args));await failed;await Future<void>.delayed(Duration.zero);
    expect(cancelled,args['requestId']);expect(m.verifiedPrefix,isNull);verifier.close();
  },skip:skip);
  test('account change while preflight runs rejects otherwise valid response',()async {
    var reads=0;
    messenger.setMockMethodCallHandler(channel,(call)async {
      if(call.method=='readQuarkCookies')return ['__pus=${++reads==1?'first':'second'}; Path=/'];
      if(call.method=='verifyMedia')return response(call.arguments as Map);
      return true;
    });
    final verifier=MediaReadiness(),m=media();
    await expectLater(verifier.verify(m,Cancellation()),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','AUTH_REQUIRED')));
    expect(m.verifiedPrefix,isNull);verifier.close();
  },skip:skip);

}
