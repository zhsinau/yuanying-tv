import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/pooled_transport.dart';
import 'package:flauncher/playback/pansou.dart';

void main() {
  test(
      'actual loopback HTTP: cancel queued pool lease without affecting three active consumers',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        transport = PooledJsonTransport();
    final arrived = Completer<void>(), requests = <HttpRequest>[];
    server.listen((r) {
      requests.add(r);
      if (requests.length == 3 && !arrived.isCompleted) arrived.complete();
    });
    final uri = Uri.parse('http://127.0.0.1:${server.port}/fixture');
    final tokens = List.generate(3, (_) => Cancellation());
    final futures = [
      for (final t in tokens) transport.text(uri, cancellation: t)
    ];
    final checks = [for (final f in futures) expectLater(f, throwsA(anything))];
    try {
      await arrived.future.timeout(const Duration(seconds: 3));
      final fourth = Cancellation(),
          pending = transport.text(uri, cancellation: fourth);
      final check = expectLater(pending,
          throwsA(predicate((e) => e.toString().contains('CANCELLED'))));
      fourth.cancel();
      await check.timeout(const Duration(seconds: 1));
      expect(requests.length, 3);
      for (final t in tokens) t.cancel();
      await Future.wait(checks);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(requests.length, 3);
    } finally {
      transport.close();
      await server.close(force: true);
    }
  });
  test(
      'actual HTTP: cancel body read then reuse pool for an independent request',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        transport = PooledJsonTransport();
    final bodyStarted = Completer<void>();
    server.listen((r) async {
      if (r.uri.path == '/blocked') {
        r.response.write('partial');
        await r.response.flush();
        bodyStarted.complete();
      } else {
        r.response.write('ok');
        await r.response.close();
      }
    });
    final uri = Uri.parse('http://127.0.0.1:${server.port}'),
        token = Cancellation();
    try {
      final f = transport.text(uri.resolve('/blocked'), cancellation: token),
          check = expectLater(f, throwsA(anything));
      await bodyStarted.future.timeout(const Duration(seconds: 3));
      token.cancel();
      await check.timeout(const Duration(seconds: 2));
      expect(await transport.text(uri.resolve('/other')), 'ok');
    } finally {
      transport.close();
      await server.close(force: true);
    }
  });
}
