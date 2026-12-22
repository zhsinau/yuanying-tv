import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_relay.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = 'relay.example.dev';

class MemoryRelayStorage extends QuarkRelayStorage {
  Map<String, dynamic>? value;
  bool fails = false;
  @override
  Future<Map<String, dynamic>?> read() async => value;
  @override
  Future<void> write(Map<String, dynamic> v) async {
    if (fails) throw StateError('disk');
    value = v;
  }
}

class Fake extends JsonTransport {
  final calls = <(Uri, Map<String, String>)>[];
  bool relayFails = false;
  bool shareGone = false;
  bool refused = false;
  @override
  Future<Map<String, dynamic>> request(Uri uri,
      {Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      Cancellation? cancellation,
      void Function(List<String>)? cookies}) async {
    calls.add((uri, headers));
    if (uri.host == _host && relayFails) throw const PlaybackFailure('NETWORK_FAILED');
    if (refused && uri.host == _host) throw const PlaybackFailure('QUARK_REFUSED');
    if (shareGone && uri.path.endsWith('/token')) throw const PlaybackFailure('SHARE_NOT_FOUND');
    if (uri.path.endsWith('/token')) return {'status': 200, 'code': 0, 'data': {'stoken': 'st'}};
    return {'status': 200, 'code': 0, 'data': {'list': [
      {'fid': 'f1', 'file_name': 'S01E01.mkv', 'size': 100, 'dir': false}
    ]}};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('ltv/playback'),
        (call) async => call.method == 'readQuarkCookies'
            ? ['__pus=secret; Domain=.quark.cn; Path=/']
            : null);
  });
  const share = ShareCandidate(shareId: 'abc', name: 'x');

  test('share reads use the relay without the account cookie', () async {
    final t = Fake();
    final r = QuarkShareResolver(transport: t, relay: QuarkRelay(host: _host, token: 'tok'));
    final files = await r.listShare(share);
    expect(files.single.name, 'S01E01.mkv');
    expect(t.calls.every((c) => c.$1.host == _host), true);
    expect(t.calls.every((c) => c.$2['x-relay-token'] == 'tok' && !c.$2.containsKey('Cookie')), true);
  });

  test('relay failure falls back to Quark directly and stays off for a while', () async {
    final t = Fake()..relayFails = true;
    var now = DateTime(2026, 12, 19);
    final relay = QuarkRelay(host: _host, token: 'tok', now: () => now);
    final r = QuarkShareResolver(transport: t, relay: relay);
    await r.listShare(share);
    expect(t.calls.first.$1.host, _host);
    expect(t.calls.skip(1).every((c) => c.$1.host == 'drive-pc.quark.cn'), true);
    expect(relay.available, false);
    now = now.add(QuarkRelay.cooldown);
    expect(relay.available, true);
  });

  test('a dead share is Quark\'s answer, not a relay fault', () async {
    final t = Fake()..shareGone = true;
    final relay = QuarkRelay(host: _host, token: 'tok');
    final r = QuarkShareResolver(transport: t, relay: relay);
    await expectLater(r.listShare(share), throwsA(isA<PlaybackFailure>()
        .having((e) => e.kind, 'kind', 'SHARE_NOT_FOUND')));
    expect(t.calls.length, 1);
    expect(relay.available, true);
  });

  test('without a token everything goes direct', () async {
    final t = Fake();
    final r = QuarkShareResolver(transport: t, relay: QuarkRelay(host: _host, token: ''));
    await r.listShare(share);
    expect(t.calls.every((c) => c.$1.host == 'drive-pc.quark.cn'), true);
  });

  test('a share Quark refuses does not take the relay down', () async {
    final t = Fake()..refused = true;
    final relay = QuarkRelay(host: _host, token: 'tok');
    final r = QuarkShareResolver(transport: t, relay: relay);
    await expectLater(r.listShare(share), throwsA(isA<PlaybackFailure>()));
    expect(t.calls.length, 1);
    expect(relay.available, true);
  });

  test('a pasted Worker address is reduced to its host; anything else is refused', () {
    expect(QuarkRelay.parseHost(' https://my-relay.someone.workers.dev/ '), 'my-relay.someone.workers.dev');
    expect(QuarkRelay.parseHost('relay.example.dev'), 'relay.example.dev');
    for (final bad in ['', 'http://relay.example.dev', 'relay', 'https://a@relay.example.dev',
      'https://relay.example.dev/path', 'https://relay.example.dev?x=1', 'a b.dev', 'relay.example.dev:8080']) {
      expect(QuarkRelay.parseHost(bad), isNull, reason: bad);
    }
  });

  test('values built into an app are saved once and outlive a build without them', () async {
    final disk = MemoryRelayStorage();
    await QuarkRelay(host: _host, token: 'tok', storage: disk).load();
    final later = QuarkRelay(host: '', token: '', storage: disk);
    expect(later.available, false);
    await later.load();
    expect((later.host, later.token, later.available), (_host, 'tok', true));
  });

  test('what the user set wins over built-in values, off and cleared included', () async {
    final disk = MemoryRelayStorage();
    final relay = QuarkRelay(host: _host, token: 'tok', storage: disk);
    await relay.load();
    await relay.setEnabled(false);
    final t = Fake();
    await QuarkShareResolver(transport: t, relay: relay).listShare(share);
    expect(t.calls.every((c) => c.$1.host == 'drive-pc.quark.cn'), true);
    var next = QuarkRelay(host: _host, token: 'tok', storage: disk);
    await next.load();
    expect((next.configured, next.available), (true, false));
    await next.clear();
    next = QuarkRelay(host: _host, token: 'tok', storage: disk);
    await next.load();
    expect(next.configured, false);
  });

  test('a save that fails keeps the old values', () async {
    final disk = MemoryRelayStorage();
    final relay = QuarkRelay(host: _host, token: 'tok', storage: disk);
    disk.fails = true;
    await expectLater(relay.configure('new.example.dev', 'x'), throwsA(anything));
    expect((relay.host, relay.token, relay.enabled), (_host, 'tok', true));
  });

  test('checking a relay accepts Quark answers only and sends no cookie', () async {
    final t = Fake();
    await QuarkRelay.verify(t, _host, 'tok');
    t.shareGone = true;
    await QuarkRelay.verify(t, _host, 'tok');
    t..shareGone = false..relayFails = true;
    await expectLater(QuarkRelay.verify(t, _host, 'tok'), throwsA(isA<PlaybackFailure>()));
    expect(t.calls.every((c) => c.$1.host == _host && !c.$2.containsKey('Cookie')), true);
  });
}
