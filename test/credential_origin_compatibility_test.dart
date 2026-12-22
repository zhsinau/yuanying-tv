import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/providers/credential_pairing.dart';

void main() {
  for (final origin in ['same', 'opaque', 'absent', 'foreign']) {
    test('form session proof with $origin Origin', () async {
      final pairing = CredentialPairing(), client = HttpClient();
      var saves = 0;
      try {
        final uri = Uri.parse(await pairing.start((_) async {
          saves++;
        }, () {}))
            .replace(host: '127.0.0.1');
        final get = await (await client.getUrl(uri)).close();
        final html = await get.transform(utf8.decoder).join();
        final csrf = RegExp(r'name="csrf" value="([a-f0-9]+)"')
                .firstMatch(html)
                ?.group(1) ??
            'not-issued';
        final request = await client.postUrl(uri);
        request.headers.contentType =
            ContentType('application', 'x-www-form-urlencoded');
        if (origin != 'absent')
          request.headers.set(
              'origin',
              origin == 'opaque'
                  ? 'null'
                  : origin == 'foreign'
                      ? 'https://untrusted.invalid'
                      : uri.origin);
        request.write(
            Uri(queryParameters: {'token': 'fixture-token', 'csrf': csrf})
                .query);
        final response = await request.close();
        await response.drain<void>();
        expect(response.statusCode, origin == 'foreign' ? 403 : 200);
        expect(saves, origin == 'foreign' ? 0 : 1);
      } finally {
        client.close(force: true);
        await pairing.close();
      }
    });
  }

  for (final origin in ['same', 'null', 'absent']) {
    test('missing form proof is rejected with $origin Origin', () async {
      final pairing = CredentialPairing(), client = HttpClient();
      var saves = 0;
      try {
        final uri = Uri.parse(await pairing.start((_) async {
          saves++;
        }, () {}))
            .replace(host: '127.0.0.1');
        final request = await client.postUrl(uri);
        if (origin != 'absent')
          request.headers.set('origin', origin == 'same' ? uri.origin : 'null');
        request.write('token=fixture-token');
        final response = await request.close();
        await response.drain<void>();
        expect(response.statusCode, 403);
        expect(saves, 0);
      } finally {
        client.close(force: true);
        await pairing.close();
      }
    });
  }

  test('form proof from another configuration session is rejected', () async {
    final first = CredentialPairing(),
        second = CredentialPairing(),
        client = HttpClient();
    var saves = 0;
    try {
      final a = Uri.parse(await first.start((_) async {}, () {}))
          .replace(host: '127.0.0.1');
      final b = Uri.parse(await second.start((_) async {
        saves++;
      }, () {}))
          .replace(host: '127.0.0.1');
      final form = await (await client.getUrl(a)).close();
      final html = await form.transform(utf8.decoder).join();
      final csrf = RegExp(r'name="csrf" value="([a-f0-9]+)"')
          .firstMatch(html)!
          .group(1)!;
      final request = await client.postUrl(b);
      request.headers.set('origin', 'null');
      request.write(
          Uri(queryParameters: {'token': 'fixture-token', 'csrf': csrf}).query);
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 403);
      expect(saves, 0);
    } finally {
      client.close(force: true);
      await first.close();
      await second.close();
    }
  });

  test('form privacy policy preserves same-origin form submission', () async {
    final pairing = CredentialPairing(), client = HttpClient();
    try {
      final uri = Uri.parse(await pairing.start((_) async {}, () {}))
          .replace(host: '127.0.0.1');
      final response = await (await client.getUrl(uri)).close();
      expect(response.headers.value('referrer-policy'), 'same-origin');
      await response.drain<void>();
    } finally {
      client.close(force: true);
      await pairing.close();
    }
  });
}
