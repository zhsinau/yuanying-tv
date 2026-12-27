import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/providers/bounded_http.dart';

void main() {
  test('a request given up on hands its connection back', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    var slow = true;
    server.listen((r) async {
      if (slow) await Future<void>.delayed(const Duration(milliseconds: 400));
      r.response.write('ok');
      await r.response.close().catchError((Object _) {});
    });
    final client = HttpClient()..maxConnectionsPerHost = 2;
    final uri = Uri.parse('http://127.0.0.1:${server.port}/');
    Future<String> get(Duration limit) async {
      final request = await openWithin(client, uri, limit);
      final response = await answerWithin(request, limit);
      return await response.transform(const SystemEncoding().decoder).join();
    }
    // Four at once: two wait for an answer, two for a connection.
    await Future.wait([for (var i = 0; i < 4; i++)
      expectLater(get(const Duration(milliseconds: 100)), throwsA(isA<TimeoutException>()))]);
    slow = false;
    expect(await get(const Duration(seconds: 3)), 'ok');
    expect(await get(const Duration(seconds: 3)), 'ok');
    client.close(force: true);
    await server.close(force: true);
  });
}
