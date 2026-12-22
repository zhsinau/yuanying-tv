import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/resource.dart';
import 'range_lifecycle_phase1_test.dart' show Trace, until;
import '../support/wait.dart' hide until;

// The same workload is run before and after the production limit change.
final expectedLimit = int.parse(Platform.environment['RANGE_CLIENT_LIMIT'] ?? '3');

class RecoveryFixture {
  final trace = Trace();
  final gates = <int, Completer<void>>{};
  final downloads = <int, int>{};
  final clients = <HttpClient>[];
  final calls = <Future<void>>[];
  late HttpServer upstream;
  late Directory directory;
  late LocalRangeProxy proxy;
  late Uri uri;
  final int total;
  RecoveryFixture({this.total = PlaybackSession.chunkSize * 80});
  Completer<void> gate(int offset) => gates.putIfAbsent(offset, () => Completer<void>());
  Uint8List bytes(int start, int length) => Uint8List.fromList(
      List.generate(length, (i) => (start + i) % 251));
  Future<void> setup() async {
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((req) async {
      final range = ByteRange.parse(req.headers.value('range'), total);
      downloads.update(range.start, (n) => n + 1, ifAbsent: () => 1);
      await gate(range.start).future;
      req.response.statusCode = 206;
      req.response.headers.set('Content-Range', 'bytes ${range.start}-${range.end}/$total');
      req.response.contentLength = range.length;
      try {
        req.response.add(bytes(range.start, range.length));
        await req.response.close();
      } catch (_) {}
    });
    directory = await Directory.systemTemp.createTemp('range-recovery-');
    proxy = LocalRangeProxy(directory, log: trace);
    late ResolvedMedia media;
    media = ResolvedMedia(file: ShareFile(
      share: const ShareCandidate(shareId: 'test', name: 'test'), id: 'file',
      parentId: '0', name: 'film', size: total),
      upstream: Uri.parse('http://127.0.0.1:${upstream.port}'), headers: const {},
      refresh: (_) async => media);
    uri = await proxy.open(media, workers: 24, cacheBytes: 512 * 1024 * 1024);
  }
  Future<({int status, String? range, int length, Uint8List data})> request(
      int offset, {int length = 100}) async {
    final client = HttpClient();
    clients.add(client);
    final req = await client.getUrl(uri);
    req.headers.set('Range', 'bytes=$offset-${offset + length - 1}');
    final response = await req.close();
    final result = <int>[];
    await for (final part in response) result.addAll(part);
    return (status: response.statusCode, range: response.headers.value('content-range'),
      length: response.contentLength, data: Uint8List.fromList(result));
  }
  void hold(int offset, {int length = 100}) {
    calls.add(request(offset, length: length).then<void>((_) {}, onError: (Object _) {}));
  }
  void release(int offset) { if (!gate(offset).isCompleted) gate(offset).complete(); }
  Future<void> dispose() async {
    for (final client in clients) client.close(force: true);
    await disposeProxy(proxy);
    // Closing upstream cancels clients, but handlers still waiting on our gates
    // must be unblocked explicitly before deleting the fixture directory.
    for (final item in gates.values) if (!item.isCompleted) item.complete();
    await Future.wait(calls);
    await upstream.close(force: true);
    await trace.close();
    await deleteWhenReleased(directory);
  }
}

void main() {
  test('third cached response: grant, headers and real bytes while old ranges remain active', () async {
    final f = RecoveryFixture(); await f.setup();
    try {
      const cached = PlaybackSession.chunkSize * 2;
      f.release(cached);
      final prime = await f.request(cached + 17);
      expect(prime.data, f.bytes(cached + 17, 100));
      await until(() => f.trace.events('client_slot_released').length == 1);
      f.hold(0, length: PlaybackSession.chunkSize * 2);
      f.hold(PlaybackSession.chunkSize, length: PlaybackSession.chunkSize * 2);
      await until(() => f.trace.events('client_response_start').length == 3);
      final third = f.request(cached + 17);
      await until(() => f.trace.events('client_queued').length == 4);
      if (expectedLimit == 2) {
        expect(f.trace.events('client_granted').where((e) => e['request'] == 4), isEmpty);
        expect(f.trace.events('client_headers_submit').where((e) => e['request'] == 4), isEmpty);
        f.proxy.current!.seek(0); // Explicit cleanup, not inferred invalidity.
      }
      final result = await third;
      expect(result.status, 206);
      expect(result.range, 'bytes ${cached + 17}-${cached + 116}/${f.total}');
      expect(result.length, 100);
      expect(result.data, f.bytes(cached + 17, 100));
      await until(() => f.trace.events('client_first_data').any((e) => e['request'] == 4));
      for (final event in ['client_granted', 'client_headers_submit', 'client_first_data']) {
        expect(f.trace.events(event).where((e) => e['request'] == 4).length, 1);
      }
      if (expectedLimit == 3) {
        expect(f.trace.events('client_cancel').where((e) => [2, 3].contains(e['request'])), isEmpty);
        expect(f.trace.events('range_end').where((e) => [2, 3].contains(e['request'])), isEmpty);
      }
    } finally { await f.dispose(); }
  });

  test('same Range shares blocked download; FIFO waiter resumes with correct bytes', () async {
    final f = RecoveryFixture(); await f.setup();
    try {
      final results = <Future<({int status, String? range, int length, Uint8List data})>>[];
      for (var i = 0; i < expectedLimit + 2; i++) {
        results.add(f.request(37));
        await until(() => f.trace.events('client_arrival').length == i + 1);
      }
      await until(() => f.downloads.containsKey(0));
      expect(f.trace.events('client_response_start').length, expectedLimit);
      expect(f.trace.events('client_first_data'), isEmpty);
      expect(f.trace.events('client_headers_submit'), isEmpty);
      expect(f.downloads[0], 1);
      expect(f.trace.events('client_cancel'), isEmpty);
      f.release(0);
      for (final call in results) {
        final result = await call;
        expect(result.data, f.bytes(37, 100));
        expect(result.range, 'bytes 37-136/${f.total}');
        expect(result.length, 100);
      }
      await until(() => f.trace.events('client_slot_released').length == results.length);
      expect(f.trace.events('client_granted').map((e) => e['request']),
          List.generate(results.length, (i) => i + 1));
      expect(f.downloads[0], 1);
    } finally { await f.dispose(); }
  });

  test('queue growth audit: physical waiters have no bound; session cancellation balances counts', () async {
    final f = RecoveryFixture(); await f.setup();
    try {
      const count = 20;
      for (var i = 0; i < count; i++) {
        f.hold(0);
        await until(() => f.trace.events('client_queued').length == i + 1);
      }
      expect(f.trace.events('client_response_start').length, expectedLimit);
      expect(f.trace.events('client_queued').last['queued'], count - expectedLimit);
      expect(f.downloads[0], 1);
      await f.proxy.closePlayback(f.proxy.current!.id);
      await until(() => f.trace.events('client_slot_released').length == count);
      expect(f.trace.events('client_response_start').length, expectedLimit);
      for (var id = 1; id <= count; id++) {
        expect(f.trace.events('client_slot_released').where((e) => e['request'] == id).length, 1);
        expect(f.trace.events('client_cancel').where((e) => e['request'] == id).length, 1);
      }
      expect(f.trace.events('client_cancel').where((e) => e['request'] > expectedLimit)
          .every((e) => e['reason'] == 'SESSION_CANCELLED'), true);
    } finally { await f.dispose(); }
  });

  test('finite retry counterexample: immediate 503 exhausts retries before recoverable outage ends', () {
    // A policy model, not evidence of the installed player's configuration.
    // Three retries with 0/1/2 s backoff fail at t=3 s; data recovers at t=20 s.
    const restoreAtMs = 20000;
    var now = 0;
    for (final backoff in [0, 1000, 2000]) now += backoff;
    expect(now, lessThan(restoreAtMs));
    // Waiting for a free bounded admission place cannot guarantee better:
    // all places may remain occupied beyond any finite client read window.
    expect(restoreAtMs, greaterThan(8000));
  });

  test('sequential multi-block workload: bytes, downloads and cache reads match baseline', () async {
    final f = RecoveryFixture(total: PlaybackSession.chunkSize * 4); await f.setup();
    try {
      for (var offset = 0; offset < f.total; offset += PlaybackSession.chunkSize) f.release(offset);
      final stopwatch = Stopwatch()..start();
      for (var i = 0; i < 2; i++) {
        final result = await f.request(17, length: f.total - 34);
        expect(result.status, 206);
        expect(result.length, f.total - 34);
        expect(result.data, f.bytes(17, f.total - 34));
      }
      expect(f.downloads.length, 4);
      expect(f.downloads.values.every((n) => n == 1), true);
      expect(f.proxy.current!.workers, 24);
      expect(f.proxy.current!.cacheBytes, 512 * 1024 * 1024);
      print('BASELINE_METRIC limit=$expectedLimit elapsedMs=${stopwatch.elapsedMilliseconds} uniqueBlocks=${f.downloads.length} downloads=${f.downloads.values.fold<int>(0,(a,b)=>a+b)}');
    } finally { await f.dispose(); }
  });
}

