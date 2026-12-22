import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/quark_login_flow.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';

class Transport extends JsonTransport {
  int polls = 0, exchanges = 0, reads = 0;
  bool failPoll = true, lost = false, headersLost = false, readFail = false;
  int status = 2000000;
  @override
  Future<Map<String, dynamic>> request(Uri uri,
      {Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      Cancellation? cancellation,
      void Function(List<String>)? cookies}) async {
    cancellation?.check();
    if (uri.path.endsWith('getTokenForQrcodeLogin'))
      return {
        'data': {
          'members': {'token': 'secret-token'}
        }
      };
    if (uri.path.endsWith('getServiceTicketByQrcodeToken')) {
      polls++;
      if (failPoll && polls == 1) throw const PlaybackFailure('NETWORK_FAILED');
      return {
        'status': status,
        'data': {
          'members':
              status == 2000000 ? {'service_ticket': 'secret-ticket'} : {}
        }
      };
    }
    if (uri.queryParameters.containsKey('st')) {
      exchanges++;
      if (!headersLost)
        cookies
            ?.call(['__pus=new-auth; Path=/; Secure', '__kps=session; Path=/']);
      if (lost) throw const PlaybackFailure('NETWORK_FAILED');
      return {'success': true};
    }
    reads++;
    if (readFail) throw const PlaybackFailure('NETWORK_FAILED');
    return {'success': true};
  }
}

class LateTransport extends Transport {
  final started = Completer<void>(), release = Completer<void>();
  @override
  Future<Map<String, dynamic>> request(Uri uri,
      {Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      Cancellation? cancellation,
      void Function(List<String>)? cookies}) async {
    if (uri.path.endsWith('getServiceTicketByQrcodeToken')) {
      started.complete();
      await release.future;
      return {
        'status': 2000000,
        'data': {
          'members': {'service_ticket': 'old-ticket'}
        }
      };
    }
    return super.request(uri,
        body: body,
        headers: headers,
        cancellation: cancellation,
        cookies: cookies);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  List<String> stored = [];
  bool failStore = false;
  setUp(() {
    stored = [];
    failStore = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(QuarkShareResolver.platform, (call) async {
      if (call.method == 'readQuarkCookies') return stored;
      if (call.method == 'writeQuarkCookies') {
        if (failStore) throw PlatformException(code: 'disk');
        stored = List<String>.from(call.arguments);
        return null;
      }
      return null;
    });
  });
  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(QuarkShareResolver.platform, null));
  test(
      'waiting network failure recovers within same QR round and restart restores credentials',
      () async {
    final t = Transport(), q = QuarkShareResolver(transport: Transport());
    final resolver = QuarkShareResolver(transport: t), phases = <String>[];
    await QuarkLoginFlow(resolver, interval: Duration.zero)
        .run((p, _) => phases.add(p));
    expect(t.polls, 2);
    expect(t.exchanges, 1);
    expect(phases, contains('network_retry'));
    expect(phases.last, 'complete');
    expect(await q.loggedIn(), true);
  });
  test(
      'ambiguous ticket response with new cookies verifies read-only, never redeems twice',
      () async {
    final t = Transport()
      ..lost = true
      ..failPoll = false;
    await QuarkLoginFlow(QuarkShareResolver(transport: t),
            interval: Duration.zero)
        .run((_, __) {});
    expect(t.exchanges, 1);
    expect(t.reads, 1);
  });
  test('ambiguous exchange without credentials stops without replay', () async {
    final t = Transport()
      ..lost = true
      ..headersLost = true
      ..failPoll = false;
    await expectLater(
        QuarkLoginFlow(QuarkShareResolver(transport: t),
                interval: Duration.zero)
            .run((_, __) {}),
        throwsA(isA<PlaybackFailure>()
            .having((e) => e.kind, 'kind', 'LOGIN_EXCHANGE_UNKNOWN')));
    expect(t.exchanges, 1);
    expect(stored, isEmpty);
  });
  test('storage failure never publishes success or marks in-memory login valid',
      () async {
    failStore = true;
    final q = QuarkShareResolver(transport: Transport()..failPoll = false),
        phases = <String>[];
    await expectLater(
        QuarkLoginFlow(q, interval: Duration.zero).run((p, _) => phases.add(p)),
        throwsA(isA<PlaybackFailure>()
            .having((e) => e.kind, 'kind', 'LOGIN_STORAGE_FAILED')));
    expect(phases, isNot(contains('complete')));
    expect(await q.loggedIn(), false);
  });
  for (final code in [50004002, 50004003, 50004004])
    test('terminal status $code does not redeem Ticket', () async {
      final t = Transport()
        ..failPoll = false
        ..status = code;
      await expectLater(
          QuarkLoginFlow(QuarkShareResolver(transport: t),
                  interval: Duration.zero)
              .run((_, __) {}),
          throwsA(isA<PlaybackFailure>()));
      expect(t.exchanges, 0);
    });
  test('cancelled round rejects late result and a fresh round can succeed',
      () async {
    final t = Transport(),
        round = QuarkLoginFlow(QuarkShareResolver(transport: t),
            interval: Duration.zero);
    await expectLater(round.run((p, _) {
      if (p == 'waiting') round.cancel();
    }),
        throwsA(
            isA<PlaybackFailure>().having((e) => e.kind, 'kind', 'CANCELLED')));
    expect(t.exchanges, 0);
    await QuarkLoginFlow(
            QuarkShareResolver(transport: Transport()..failPoll = false),
            interval: Duration.zero)
        .run((_, __) {});
    expect(stored, isNotEmpty);
  });
  test('read-only confirmation failure never resumes ticket polling', () async {
    final t = Transport()
      ..lost = true
      ..readFail = true
      ..failPoll = false;
    await expectLater(
        QuarkLoginFlow(QuarkShareResolver(transport: t),
                interval: Duration.zero)
            .run((_, __) {}),
        throwsA(isA<PlaybackFailure>()
            .having((e) => e.kind, 'kind', 'LOGIN_EXCHANGE_UNKNOWN')));
    expect(t.exchanges, 1);
    expect(t.polls, 1);
    expect(t.reads, 1);
  });
  test('old delayed authorization cannot complete after cancellation',
      () async {
    final t = LateTransport(),
        round = QuarkLoginFlow(QuarkShareResolver(transport: t),
            interval: Duration.zero),
        phases = <String>[];
    final future = round.run((p, _) => phases.add(p));
    final assertion = expectLater(
        future,
        throwsA(
            isA<PlaybackFailure>().having((e) => e.kind, 'kind', 'CANCELLED')));
    await t.started.future;
    round.cancel();
    t.release.complete();
    await assertion;
    expect(t.exchanges, 0);
    expect(stored, isEmpty);
    expect(phases, isNot(contains('complete')));
  });
}
