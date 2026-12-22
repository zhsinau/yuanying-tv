import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'package:flauncher/playback/playback_diagnostic_export.dart';
import 'package:flauncher/playback/resource.dart';
import '../support/wait.dart' hide until;

class Trace extends PlaybackDiagnostic {
  final rows = <Map<String, dynamic>>[];
  void Function(String, Map<String, dynamic>)? observer;
  Trace() : super(Future.value(Directory.systemTemp));
  @override
  void record(String event, Map<String, dynamic> fields) {
    if (rows.length >= 512) rows.removeAt(0);
    rows.add({'event': event, ...fields});
    observer?.call(event, fields);
  }

  List<Map<String, dynamic>> events(String event) =>
      rows.where((r) => r['event'] == event).toList();
}

Future<void> until(bool Function() condition) async {
  final clock = Stopwatch()..start();
  while (!condition()) {
    if (clock.elapsed > const Duration(seconds: 4))
      throw StateError('condition timeout');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class Fixture {
  final Trace trace = Trace();
  final gate = Completer<void>();
  late HttpServer upstream;
  late Directory dir;
  late LocalRangeProxy proxy;
  late Uri uri;
  final clients = <HttpClient>[];
  final calls = <Future<void>>[];
  int downloads = 0;
  Future<void> setup({bool invalid = false}) async {
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((req) async {
      downloads++;
      await gate.future;
      final range = ByteRange.parse(
          req.headers.value('range'), PlaybackSession.chunkSize * 4);
      req.response.statusCode = invalid ? 500 : 206;
      req.response.headers.set('Content-Range',
          'bytes ${range.start}-${range.end}/${PlaybackSession.chunkSize * 4}');
      req.response.contentLength = range.length;
      req.response.add(Uint8List(range.length));
      try {
        await req.response.close();
      } catch (_) {}
    });
    dir = await Directory.systemTemp.createTemp('phase1-');
    proxy = LocalRangeProxy(dir, log: trace);
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: ShareFile(
            share: const ShareCandidate(shareId: 'test', name: 'test'),
            id: 'file',
            parentId: '0',
            name: 'film',
            size: PlaybackSession.chunkSize * 4),
        upstream: Uri.parse('http://127.0.0.1:${upstream.port}'),
        headers: const {},
        refresh: (_) async => media);
    uri = await proxy.open(media, workers: 8, cacheBytes: 256 * 1024 * 1024);
  }

  void request(int offset, {int length = 100}) {
    final client = HttpClient();
    clients.add(client);
    final call = () async {
      try {
        final req = await client.getUrl(uri);
        req.headers.set('Range', 'bytes=$offset-${offset + length - 1}');
        await (await req.close()).drain<void>();
      } catch (_) {}
    }();
    calls.add(call);
  }

  Future<void> dispose() async {
    if (!gate.isCompleted) gate.complete();
    for (final c in clients) c.close(force: true);
    await disposeProxy(proxy);
    await Future.wait(calls);
    await upstream.close(force: true);
    await trace.close();
    await deleteWhenReleased(dir);
  }
}

void main() {
  test(
      'three active handlers queue fourth without cancelling valid ranges; FIFO and IDs',
      () async {
    final f = Fixture();
    await f.setup();
    try {
      f.request(0, length: PlaybackSession.chunkSize * 2);
      f.request(512, length: PlaybackSession.chunkSize * 2);
      await until(() => f.trace.events('client_response_start').length == 2);
      f.request(1024);
      await until(() => f.trace.events('client_response_start').length == 3);
      f.request(1536);
      await until(() => f.trace.events('client_queued').length == 4);
      expect(f.trace.events('client_response_start').length, 3);
      expect(f.trace.events('client_cancel'), isEmpty);
      f.gate.complete();
      await until(() => f.trace.events('client_slot_released').length == 4);
      expect(f.trace.events('client_granted').map((r) => r['request']),
          [1, 2, 3, 4]);
      for (var id = 1; id <= 4; id++) {
        for (final event in [
          'client_arrival',
          'client_queued',
          'client_granted',
          'client_response_start',
          'client_headers_submit',
          'client_first_data',
          'range_end',
          'client_slot_released'
        ]) {
          expect(
              f.trace.events(event).where((r) => r['request'] == id).length, 1,
              reason: '$event request $id');
        }
      }
    } finally {
      await f.dispose();
    }
  });
  test(
      'session close cancels queued request before processing and releases each grant once',
      () async {
    final f = Fixture();
    await f.setup();
    try {
      f.request(0);
      f.request(512);
      f.request(768);
      await until(() => f.trace.events('client_response_start').length == 3);
      f.request(1024);
      await until(() => f.trace.events('client_arrival').length == 4);
      final before = f.downloads;
      await f.proxy.closePlayback(f.proxy.current!.id);
      expect(f.trace.events('client_response_start').map((r) => r['request']),
          [1, 2, 3]);
      expect(f.downloads, before);
      expect(
          f.trace
              .events('client_cancel')
              .where((r) => r['request'] == 4)
              .single['reason'],
          'SESSION_CANCELLED');
      expect(f.trace.events('client_slot_released').length, 4);
      expect(f.trace.events('client_first_data'), isEmpty);
    } finally {
      await f.dispose();
    }
  });
  test('grant vs session cancellation never duplicates release', () async {
    final f = Fixture();
    await f.setup();
    try {
      f.request(0);
      f.request(512);
      f.request(768);
      await until(() => f.trace.events('client_response_start').length == 3);
      f.request(1024);
      await until(() => f.trace.events('client_arrival').length == 4);
      f.gate.complete();
      await f.proxy.closePlayback(f.proxy.current!.id);
      for (var id = 1; id <= 4; id++)
        expect(
            f.trace
                .events('client_slot_released')
                .where((r) => r['request'] == id)
                .length,
            1);
    } finally {
      await f.dispose();
    }
  });
  test('cancellation exactly at grant skips actual handling and releases once',
      () async {
    final f = Fixture();
    await f.setup();
    try {
      f.request(0);
      f.request(512);
      f.request(768);
      await until(() => f.trace.events('client_response_start').length == 3);
      f.request(1024);
      await until(() => f.trace.events('client_arrival').length == 4);
      f.trace.observer = (event, row) {
        if (event == 'client_granted' && row['request'] == 4)
          f.proxy.current!.lifetime.cancel();
      };
      f.gate.complete();
      await until(() => f.trace.events('client_slot_released').length == 4);
      expect(
          f.trace
              .events('client_response_start')
              .where((r) => r['request'] == 4),
          isEmpty);
      expect(
          f.trace
              .events('client_headers_submit')
              .where((r) => r['request'] == 4),
          isEmpty);
      expect(
          f.trace
              .events('client_cancel')
              .where((r) => r['request'] == 4)
              .length,
          1);
      expect(
          f.trace
              .events('client_slot_released')
              .where((r) => r['request'] == 4)
              .length,
          1);
    } finally {
      await f.dispose();
    }
  });
  test('upstream exception releases handlers and subsequent FIFO waiter',
      () async {
    final f = Fixture();
    await f.setup(invalid: true);
    try {
      f.request(0);
      f.request(512);
      f.request(768);
      await until(() => f.trace.events('client_response_start').length == 3);
      f.request(1024);
      await until(() => f.trace.events('client_arrival').length == 4);
      f.gate.complete();
      await until(() => f.trace.events('client_slot_released').length == 4);
      expect(
          f.trace
              .events('range_end')
              .every((r) => r['reason'] == 'REQUIRED_BLOCK_FAILED'),
          true);
    } finally {
      await f.dispose();
    }
  });
  test('existing explicit seek cancellation releases active handlers',
      () async {
    final f = Fixture();
    await f.setup();
    try {
      f.request(0);
      f.request(512);
      await until(
          () => f.downloads > 0 && f.trace.events('range_begin').length == 2);
      f.proxy.current!.seek(0);
      await until(() => f.trace.events('client_slot_released').length == 2);
      expect(f.trace.events('client_cancel').map((r) => r['reason']),
          ['SEEK_CANCELLED', 'SEEK_CANCELLED']);
    } finally {
      await f.dispose();
    }
  });
  test('waiting diagnostics are periodic, correlated and stop after release',
      () async {
    final f = Fixture();
    await f.setup();
    try {
      f.request(0);
      f.request(512);
      f.request(768);
      await until(() => f.trace.events('range_begin').length == 3);
      f.request(1024);
      await until(() => f.trace.events('client_arrival').length == 4);
      await Future<void>.delayed(const Duration(milliseconds: 5200));
      final samples = f.trace.events('client_wait_sample');
      expect(samples.length, 3);
      for (final sample in samples) {
        expect(sample['phase'], 'UPSTREAM_BLOCK');
        expect(sample['phaseMs'], greaterThan(4000));
        expect(sample['queued'], 1);
        expect(sample['validQueued'], 1);
        expect(sample['responses'], 3);
        expect(sample['validResponses'], 3);
        expect(sample['blockPhase'], 'UPSTREAM_HEADERS');
        expect(sample['upstreamWaiting'], greaterThan(0));
        expect(sample['sent'], 0);
      }
      await f.proxy.closePlayback(f.proxy.current!.id);
      expect(f.trace.events('client_slot_released').length, 4);
    } finally {
      await f.dispose();
    }
  });
  test('diagnostic writer remains bounded and whitelists lifecycle fields',
      () async {
    final dir = await Directory.systemTemp.createTemp('phase1-log-');
    final log =
        PlaybackDiagnostic(Future.value(dir), segmentBytes: 1024, segments: 2);
    try {
      for (var i = 0; i < 1000; i++)
        log.record('client_wait_sample', {
          'request': i,
          'phase': 'UPSTREAM_BLOCK',
          'phaseMs': 5000,
          'lastSentMs': 1,
          'queued': 2,
          'upstreamWaiting': 1,
          'secret': 'forbidden'
        });
      expect(log.dropped, 744);
      await log.close();
      final files =
          await dir.list().where((f) => f is File).cast<File>().toList();
      expect(files.length, lessThanOrEqualTo(2));
      var total = 0;
      for (final file in files) {
        total += await file.length();
        final text = await file.readAsString();
        expect(text, contains('UPSTREAM_BLOCK'));
        expect(text, contains('upstreamWaiting'));
        expect(text, isNot(contains('forbidden')));
      }
      expect(total, lessThanOrEqualTo(2048));
      final exported =
          await PlaybackDiagnosticExport.readSnapshot(Future.value(dir));
      expect(exported.log, contains('UPSTREAM_BLOCK'));
      expect(exported.log, contains('upstreamWaiting'));
    } finally {
      await log.close();
      await deleteWhenReleased(dir);
    }
  });
}

