import 'dart:async';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_relay.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Each request takes the next (seconds, failure or null); one second connection at most.
class Slow extends JsonTransport {
  Slow(this.plan);
  final List<(int, String?)> plan;
  var asked = 0, stopped = 0;
  @override
  Future<Map<String, dynamic>> request(Uri uri,
      {Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      Cancellation? cancellation,
      void Function(List<String>)? cookies}) {
    final (seconds, failure) = plan[asked++];
    final done = Completer<Map<String, dynamic>>();
    final timer = Timer(Duration(seconds: seconds), () => failure != null
        ? done.completeError(PlaybackFailure(failure))
        : done.complete({'status': 200, 'code': 0, 'data': [{'download_url': 'https://dl.drive.quark.cn/$asked'}]}));
    cancellation?.attach(() {
      if (done.isCompleted) return;
      stopped++;
      timer.cancel();
      done.completeError(const PlaybackFailure('CANCELLED'));
    });
    return done.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('ltv/playback'),
      (call) async => call.method == 'readQuarkCookies' ? ['__pus=secret; Domain=.quark.cn; Path=/'] : null));
  const file = ShareFile(share: ShareCandidate(shareId: 'owned', name: 'x'), id: 'f', parentId: 'p',
      name: '1.mkv', size: 100, path: '/x/', accountOwned: true);

  Future<(Object, int)> resolve(WidgetTester tester, Slow net, {Cancellation? cancel, int cancelAt = 0}) async {
    final token = cancel ?? Cancellation(), resolver = QuarkShareResolver(transport: net, relay: QuarkRelay());
    Object? got;
    unawaited(resolver.resolveShare(file, token).then<void>((v) => got = v.upstream.path, onError: (Object e) { got = (e as PlaybackFailure).kind; }));
    var waited = 0;
    while (got == null && waited < 400) {
      if (cancelAt > 0 && waited == cancelAt * 10) token.cancel();
      await tester.pump(const Duration(milliseconds: 100));
      waited++;
    }
    await tester.pump(const Duration(seconds: 30));
    return (got ?? 'nothing', waited ~/ 10);
  }

  testWidgets('a quick answer asks once', (tester) async {
    final net = Slow([(2, null)]);
    expect((await resolve(tester, net)).$1, '/1');
    expect(net.asked, 1);
  });
  testWidgets('silence: the second connection answers, the first is closed', (tester) async {
    final net = Slow([(8, 'TIMEOUT'), (1, null)]);
    final (got, seconds) = await resolve(tester, net);
    expect((got, seconds), ('/2', 4));
    expect(net.stopped, 1);
  });
  testWidgets('the first one times out while the second is still open', (tester) async {
    final net = Slow([(8, 'TIMEOUT'), (7, null)]);
    expect(await resolve(tester, net), ('/2', 10));
  });
  testWidgets('both silent', (tester) async {
    expect(await resolve(tester, Slow([(8, 'TIMEOUT'), (8, 'TIMEOUT')])), ('TIMEOUT', 11));
  });
  testWidgets('an answer of Quark counts at once, and leaving stops both', (tester) async {
    final refused = Slow([(1, 'AUTH_REQUIRED')]);
    expect(await resolve(tester, refused), ('AUTH_REQUIRED', 1));
    expect(refused.asked, 1);
    final left = Slow([(8, 'TIMEOUT'), (8, 'TIMEOUT')]);
    expect(await resolve(tester, left, cancelAt: 5), ('CANCELLED', 5));
    expect(left.stopped, 2);
  });
}
