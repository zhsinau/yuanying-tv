import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:flauncher/providers/credential_pairing.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/models/discovery_media.dart';
import 'package:flauncher/widgets/discovery_widgets.dart';
import 'discovery_service_test.dart'
    show FakeDiscoveryApi, MemoryDiscoveryStorage;

class _LocalHttp extends HttpOverrides {}

Future<String> pairingFormToken(HttpClient client, Uri uri) async {
  final response = await (await client.getUrl(uri)).close();
  final html = await response.transform(utf8.decoder).join();
  final match = RegExp(r'name="csrf" value="([a-f0-9]+)"').firstMatch(html);
  expect(match, isNotNull);
  return match!.group(1)!;
}

class _FailingStorage extends MemoryDiscoveryStorage {
  @override
  Future<void> writeToken(String? token) async =>
      throw const DiscoveryFailure('storage');
}

void main() {
  for (final kind in ['empty', 'origin', 'expired-link']) {
    test('phone $kind gets a readable error instead of a blank page', () async {
      final pairing = CredentialPairing();
      final client =
          HttpOverrides.runWithHttpOverrides(() => HttpClient(), _LocalHttp());
      var saves = 0;
      try {
        final address = Uri.parse(await pairing.start((_) async {
          saves++;
        }, () {}))
            .replace(host: '127.0.0.1');
        final csrf = await pairingFormToken(client, address);
        final request = kind == 'expired-link'
            ? await client.getUrl(address.replace(path: '/invalid'))
            : await client.postUrl(address);
        if (kind != 'expired-link') {
          request.headers.contentType =
              ContentType('application', 'x-www-form-urlencoded');
          if (kind == 'origin') request.headers.set('origin', 'https://untrusted.invalid');
          request.write(Uri(queryParameters: {'token': '', 'csrf': csrf}).query);
        }
        final response = await request.close();
        final body = await response.transform(utf8.decoder).join();
        expect(response.statusCode, greaterThanOrEqualTo(400));
        expect(body.trim(), isNotEmpty);
        expect(response.headers.contentType?.mimeType, 'text/html');
        expect(saves, 0);
      } finally {
        client.close(force: true);
        await pairing.close();
      }
    });
  }

  for (final fail in [false, true]) {
    test('phone save reports actual persistence; fail=$fail', () async {
      final store = fail ? _FailingStorage() : MemoryDiscoveryStorage();
      final service = DiscoveryService(api: FakeDiscoveryApi(), storage: store);
      final pairing = CredentialPairing();
      final client =
          HttpOverrides.runWithHttpOverrides(() => HttpClient(), _LocalHttp());
      var saved = 0;
      final notified = Completer<void>();
      try {
        final uri = Uri.parse(await pairing.start(service.setCredential, () {
          saved++;
          notified.complete();
        }))
            .replace(host: '127.0.0.1');
        final csrf = await pairingFormToken(client, uri);
        final request = await client.postUrl(uri);
        request.headers.contentType =
            ContentType('application', 'x-www-form-urlencoded');
        request.headers.set('origin', uri.origin);
        request.write(Uri(queryParameters: {'token': 'fixture-read-token', 'csrf': csrf}).query);
        final response = await request.close();
        final body = await response.transform(utf8.decoder).join();
        if (!fail) await notified.future.timeout(const Duration(seconds: 2));
        expect(response.statusCode, fail ? 400 : 200);
        expect(saved, fail ? 0 : 1);
        expect(store.token, fail ? isNull : 'fixture-read-token');
        if (!fail) {
          expect(body, contains('已连接'));
          final restored =
              DiscoveryService(api: FakeDiscoveryApi(), storage: store);
          await restored.initialize();
          expect(restored.hasCredential, isTrue);
          restored.dispose();
        } else {
          expect(body, contains('失败'));
          expect(service.hasCredential, isFalse);
        }
      } finally {
        client.close(force: true);
        await pairing.close();
        service.dispose();
      }
    });
  }

  test('disposed validation cannot report a successful save', () async {
    final api = FakeDiscoveryApi();
    final store = MemoryDiscoveryStorage();
    final pending = Completer<List<ContentItem>>();
    api.pending[DiscoveryCategory.trending] = pending;
    final service = DiscoveryService(api: api, storage: store);
    final save = service.setCredential('fixture-read-token');
    final result = expectLater(save, throwsA(isA<DiscoveryFailure>()));
    service.dispose();
    pending.complete([]);
    await result;
    expect(store.token, isNull);
  });

  testWidgets(
      'phone response completes when saved callback closes the TV dialog',
      (tester) async {
    final store = MemoryDiscoveryStorage();
    final service = DiscoveryService(api: FakeDiscoveryApi(), storage: store);
    addTearDown(service.dispose);
    await tester.pumpWidget(ChangeNotifierProvider.value(
        value: service,
        child: MaterialApp(
            home: Builder(
                builder: (context) => Scaffold(
                    body: TextButton(
                        onPressed: () => showDialog<void>(
                            context: context,
                            builder: (_) => const DiscoveryConfiguration()),
                        child: const Text('open')))))));
    await tester.tap(find.text('open'));
    for (var i = 0;
        i < 50 && find.byType(QrImageView).evaluate().isEmpty;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    final address = tester.widget<Text>(find.textContaining('http://')).data!;
    final uri = Uri.parse(address).replace(host: '127.0.0.1');
    final client =
        HttpOverrides.runWithHttpOverrides(() => HttpClient(), _LocalHttp());
    addTearDown(() => client.close(force: true));
    var finished = false;
    Object? failure;
    StackTrace? failureStack;
    Future<void> submit() async {
      final csrf = await pairingFormToken(client, uri);
      final request = await client.postUrl(uri);
      request.headers.contentType =
          ContentType('application', 'x-www-form-urlencoded');
      request.headers.set('origin', uri.origin);
      request.write(Uri(queryParameters: {'token': 'fixture-read-token', 'csrf': csrf}).query);
      final response = await request.close();
      expect(response.statusCode, 200);
      expect(await response.transform(utf8.decoder).join(), contains('已连接'));
    }

    await tester.runAsync(() async {
      unawaited(submit().then((_) {
        finished = true;
      }, onError: (Object e, StackTrace s) {
        failure = e;
        failureStack = s;
        finished = true;
      }));
    });
    // Drive the widget clock while the real loopback request is in flight.
    for (var i = 0; i < 100 && !finished; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(finished, isTrue);
    if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
    await tester.pumpAndSettle();
    expect(store.token, 'fixture-read-token');
    expect(find.byType(DiscoveryConfiguration), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final direction in ['down', 'back']) {
    testWidgets('TV $direction leaves editor and permits saving',
        (tester) async {
      final store = MemoryDiscoveryStorage();
      final service = DiscoveryService(api: FakeDiscoveryApi(), storage: store);
      addTearDown(service.dispose);
      await tester.pumpWidget(ChangeNotifierProvider.value(
          value: service,
          child: MaterialApp(
              home: Builder(
                  builder: (context) => Scaffold(
                      body: TextButton(
                          onPressed: () => showDialog<void>(
                              context: context,
                              builder: (_) => const DiscoveryConfiguration()),
                          child: const Text('open')))))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'fixture-read-token');
      await tester.pump();
      final editor =
          tester.widget<EditableText>(find.byType(EditableText)).focusNode;
      expect(editor.hasFocus, isTrue);
      if (direction == 'down') {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pump();
      expect(editor.hasFocus, isFalse);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'tmdb-save');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(store.token, 'fixture-read-token');
      expect(find.byType(DiscoveryConfiguration), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
    });
  }
}
